import Foundation

/// Why text isn't JSON, and where.
public struct JSONSyntaxError: Error, Sendable, Hashable, LocalizedError {
    public var message: String
    /// The bytes to point at. Empty at the end of the text.
    public var range: Range<Int>
    public var line: Int
    public var column: Int
    /// What would put it right, when there's one obvious way.
    public var fix: Fix?

    public var errorDescription: String? { message }
}

extension JSONTree {
    /// The deepest nesting Bracket reads. Validation recurses, so there has to be a limit.
    public static let depthLimit = 512
    /// Offsets and node numbers are 32 bits.
    public static let sizeLimit = Int(Int32.max)

    /// Reads `source`, following RFC 8259. Checks for cancellation as it goes.
    ///
    /// - Throws: ``JSONSyntaxError`` or `CancellationError`.
    public static func parse(_ source: SourceText) throws -> JSONTree {
        guard source.count < sizeLimit else {
            throw JSONSyntaxError(message: CoreStrings.text("Bracket can’t open files of 2 GB or more."), range: 0..<0, line: 1, column: 1)
        }
        do {
            return try source.bytes.withUnsafeBufferPointer { bytes in
                var parser = JSONParser(bytes: bytes)
                try parser.parse()
                return JSONTree(source: source, records: parser.records, duplicateKeys: parser.duplicates, depth: parser.depth)
            }
        } catch let failure as JSONParser.Failure {
            let position = source.position(ofByte: failure.range.lowerBound)
            throw JSONSyntaxError(message: failure.message, range: failure.range, line: position.line, column: position.column, fix: failure.fix)
        }
    }

    public static func parse(_ string: String) throws -> JSONTree { try parse(SourceText(string)) }
}

/// A single pass over the bytes with an explicit stack, so nesting can't overflow the call stack.
private struct JSONParser {
    struct Failure: Error {
        var message: String
        var range: Range<Int>
        var fix: Fix?

        /// - Parameter fix: What to call the fix, and what to replace the range with.
        init(message: String, range: Range<Int>, fix: (title: String, text: String)? = nil) {
            self.message = message
            self.range = range
            self.fix = fix.map { Fix(title: $0.title, edit: TextEdit(range: range, replacement: $0.text)) }
        }
    }

    typealias Record = JSONTree.Record

    let bytes: UnsafeBufferPointer<UInt8>
    var index = 0
    var records: [Record] = []
    var duplicates: [Int] = []
    var depth = 0

    /// Containers being read, outermost first.
    private var stack: [Int] = []
    /// The hash and node of each key of the objects being read, and where each object's begin.
    private var keys: [(hash: UInt64, node: UInt32)] = []
    private var keyBases: [Int] = []

    init(bytes: UnsafeBufferPointer<UInt8>) {
        self.bytes = bytes
        records.reserveCapacity(min(bytes.count / 16 + 8, 1 << 22))
    }

    mutating func parse() throws {
        skipWhitespace()
        guard index < bytes.count else { throw Failure(message: CoreStrings.text("The document is empty."), range: 0..<0) }
        try parseValue(keyStart: Record.none, keyHasEscapes: false)

        while let container = stack.last {
            skipWhitespace()
            let isObject = records[container].kind == .object
            guard index < bytes.count else {
                let opening = Int(records[container].start)
                throw Failure(
                    message: isObject ? CoreStrings.text("This object has no closing brace.") : CoreStrings.text("This array has no closing bracket."),
                    range: opening..<opening + 1)
            }
            let close = isObject ? JSONByte.closeBrace : JSONByte.closeBracket
            let byte = bytes[index]
            if byte == close {
                index += 1
                closeContainer(container)
                continue
            }
            if records[container].childCount > 0 {
                guard byte == JSONByte.comma else { throw missingComma(isObject: isObject) }
                let comma = index
                index += 1
                skipWhitespace()
                if index < bytes.count, bytes[index] == close {
                    throw Failure(
                        message: isObject
                            ? CoreStrings.text("Remove the comma after the last key.") : CoreStrings.text("Remove the comma after the last item."),
                        range: comma..<comma + 1, fix: Self.removeComma)
                }
                guard index < bytes.count else { continue }
            }
            if records.count & 0xFFFF == 0 { try Task.checkCancellation() }
            if isObject { try parseMember() } else { try parseValue(keyStart: Record.none, keyHasEscapes: false) }
        }

        skipWhitespace()
        if index < bytes.count {
            throw Failure(message: CoreStrings.text("There’s more text after the end of the JSON."), range: index..<tokenEnd())
        }
    }

    // MARK: Structure

    private mutating func parseMember() throws {
        guard bytes[index] == JSONByte.quote else {
            if bytes[index] == UInt8(ascii: "'") {
                throw Failure(message: CoreStrings.text("Use double quotes around keys."), range: singleQuoted, fix: requoted)
            }
            if bytes[index] == JSONByte.comma {
                throw Failure(message: CoreStrings.text("Remove the extra comma."), range: index..<index + 1, fix: Self.removeComma)
            }
            throw comment ?? Failure(message: CoreStrings.text("Put double quotes around this key."), range: index..<tokenEnd(), fix: quotedToken)
        }
        let keyStart = index
        let hasEscapes = try skipString()
        let hash = keyHash(keyStart + 1..<index - 1, hasEscapes: hasEscapes)
        skipWhitespace()
        guard index < bytes.count, bytes[index] == JSONByte.colon else {
            throw Failure(message: CoreStrings.text("Add a colon and a value after this key."), range: keyStart..<keyEnd(from: keyStart))
        }
        index += 1
        skipWhitespace()
        guard index < bytes.count, bytes[index] != JSONByte.comma, bytes[index] != JSONByte.closeBrace else {
            throw Failure(message: CoreStrings.text("This key has no value."), range: keyStart..<keyEnd(from: keyStart))
        }
        keys.append((hash, UInt32(records.count)))
        try parseValue(keyStart: UInt32(keyStart), keyHasEscapes: hasEscapes)
    }

    private mutating func parseValue(keyStart: UInt32, keyHasEscapes: Bool) throws {
        let start = index
        let byte = bytes[index]
        var hasEscapes = false
        let kind: JSONKind
        switch byte {
        case JSONByte.openBrace, JSONByte.openBracket:
            kind = byte == JSONByte.openBrace ? .object : .array
            index += 1
        case JSONByte.quote:
            kind = .string
            hasEscapes = try skipString()
        case UInt8(ascii: "-"), 0x30...0x39:
            kind = .number
            try skipNumber()
        case UInt8(ascii: "t"):
            kind = .boolean
            try skipLiteral("true")
        case UInt8(ascii: "f"):
            kind = .boolean
            try skipLiteral("false")
        case UInt8(ascii: "n"):
            kind = .null
            try skipLiteral("null")
        default:
            throw unexpectedValue()
        }

        let node = records.count
        var parent = UInt32(0)
        var ordinal = UInt32(0)
        if let container = stack.last {
            parent = UInt32(container)
            ordinal = records[container].childCount
            records[container].childCount += 1
        }
        records.append(
            Record(
                start: UInt32(start), end: UInt32(index), keyStart: keyStart, next: UInt32(node + 1), parent: parent, childCount: 0, ordinal: ordinal,
                kind: kind, hasEscapes: hasEscapes, keyHasEscapes: keyHasEscapes))
        guard kind.isContainer else { return }
        stack.append(node)
        depth = max(depth, stack.count)
        guard stack.count <= JSONTree.depthLimit else {
            throw Failure(
                message: CoreStrings.text("This is nested more than %@ levels deep, which is more than Bracket can read.", String(JSONTree.depthLimit)),
                range: start..<start + 1)
        }
        if kind == .object { keyBases.append(keys.count) }
    }

    private mutating func closeContainer(_ container: Int) {
        records[container].end = UInt32(index)
        records[container].next = UInt32(records.count)
        stack.removeLast()
        if records[container].kind == .object {
            let base = keyBases.removeLast()
            findDuplicates(from: base)
            keys.removeSubrange(base...)
        }
    }

    /// Records keys that repeat within the object whose keys start at `base`. Two keys with the same
    /// 64-bit hash are taken to be the same key.
    private mutating func findDuplicates(from base: Int) {
        let count = keys.count - base
        guard count > 1, duplicates.count < JSONTree.duplicateLimit else { return }
        if count <= 12 {
            for index in base + 1..<keys.count where keys[base..<index].contains(where: { $0.hash == keys[index].hash }) {
                duplicates.append(Int(keys[index].node))
            }
        } else {
            keys[base...].sort { ($0.hash, $0.node) < ($1.hash, $1.node) }
            for index in base + 1..<keys.count where keys[index].hash == keys[index - 1].hash {
                duplicates.append(Int(keys[index].node))
            }
        }
    }

    private func keyHash(_ range: Range<Int>, hasEscapes: Bool) -> UInt64 {
        if hasEscapes {
            return FNV.hash(JSONText.unescaped(Array(bytes[range])[...]).utf8)
        }
        return FNV.hash(bytes[range])
    }

    // MARK: Tokens

    @inline(__always)
    private mutating func skipWhitespace() {
        while index < bytes.count, JSONByte.isWhitespace(bytes[index]) { index += 1 }
    }

    /// Moves past a string, and says whether it had escapes.
    private mutating func skipString() throws -> Bool {
        let start = index
        var hasEscapes = false
        index += 1
        while index < bytes.count {
            let byte = bytes[index]
            if byte == JSONByte.quote {
                index += 1
                return hasEscapes
            }
            if byte == JSONByte.backslash {
                hasEscapes = true
                try skipEscape()
            } else if byte < 0x20 {
                if byte == JSONByte.newline || byte == JSONByte.carriageReturn {
                    throw Failure(message: CoreStrings.text("This string has no closing quotation mark."), range: start..<index)
                }
                throw Failure(
                    message: byte == JSONByte.tab
                        ? CoreStrings.text("Write a tab in a string as \\t.") : CoreStrings.text("Escape control characters in strings."),
                    range: index..<index + 1)
            } else {
                index += 1
            }
        }
        throw Failure(message: CoreStrings.text("This string has no closing quotation mark."), range: start..<bytes.count)
    }

    private mutating func skipEscape() throws {
        let start = index
        guard index + 1 < bytes.count else {
            throw Failure(message: CoreStrings.text("This string has no closing quotation mark."), range: start..<bytes.count)
        }
        switch bytes[index + 1] {
        case JSONByte.quote, JSONByte.backslash, JSONByte.slash, UInt8(ascii: "b"), UInt8(ascii: "f"), UInt8(ascii: "n"), UInt8(ascii: "r"),
            UInt8(ascii: "t"):
            index += 2
        case UInt8(ascii: "u"):
            let high = try hex4(at: index + 2, escape: start)
            index += 6
            func unpaired() -> Failure { Failure(message: CoreStrings.text("This escape is half of a surrogate pair."), range: start..<start + 6) }
            if (0xD800..<0xDC00).contains(high) {
                guard index + 1 < bytes.count, bytes[index] == JSONByte.backslash, bytes[index + 1] == UInt8(ascii: "u"),
                    (0xDC00..<0xE000).contains(try hex4(at: index + 2, escape: index))
                else { throw unpaired() }
                index += 6
            } else if (0xDC00..<0xE000).contains(high) {
                throw unpaired()
            }
        default:
            var end = index + 2
            while end < bytes.count, bytes[end] & 0xC0 == 0x80 { end += 1 }
            throw Failure(message: CoreStrings.text("JSON has no such escape. To write a backslash, use \\\\."), range: start..<end)
        }
    }

    private func hex4(at offset: Int, escape: Int) throws -> UInt32 {
        var value: UInt32 = 0
        for position in offset..<offset + 4 {
            var digit: UInt8?
            if position < bytes.count {
                switch bytes[position] {
                case 0x30...0x39: digit = bytes[position] - 0x30
                case 0x41...0x46: digit = bytes[position] - 0x41 + 10
                case 0x61...0x66: digit = bytes[position] - 0x61 + 10
                default: break
                }
            }
            guard let digit else {
                throw Failure(
                    message: CoreStrings.text("A \\u escape needs four hexadecimal digits."), range: escape..<min(max(position, escape + 2), bytes.count))
            }
            value = value << 4 | UInt32(digit)
        }
        return value
    }

    private mutating func skipNumber() throws {
        let start = index
        func digit(_ offset: Int) -> Bool { offset < bytes.count && JSONByte.isDigit(bytes[offset]) }
        if bytes[index] == UInt8(ascii: "-") { index += 1 }
        guard digit(index) else {
            throw Failure(message: CoreStrings.text("This isn’t a number JSON allows."), range: start..<max(tokenEnd(from: start), start + 1))
        }
        if bytes[index] == UInt8(ascii: "0") {
            index += 1
            if digit(index) {
                throw Failure(message: CoreStrings.text("Numbers can’t start with a zero."), range: start..<tokenEnd(from: start), fix: withoutZeros(start))
            }
        } else {
            while digit(index) { index += 1 }
        }
        if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
            index += 1
            guard digit(index) else { throw Failure(message: CoreStrings.text("Add a digit after the decimal point."), range: start..<index) }
            while digit(index) { index += 1 }
        }
        if index < bytes.count, bytes[index] | 0x20 == UInt8(ascii: "e") {
            index += 1
            if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") { index += 1 }
            guard digit(index) else { throw Failure(message: CoreStrings.text("This number’s exponent has no digits."), range: start..<index) }
            while digit(index) { index += 1 }
        }
        if index < bytes.count, JSONByte.isWordCharacter(bytes[index]) || bytes[index] == UInt8(ascii: ".") {
            throw Failure(message: CoreStrings.text("This isn’t a number JSON allows."), range: start..<tokenEnd(from: start))
        }
    }

    private mutating func skipLiteral(_ literal: StaticString) throws {
        let end = tokenEnd()
        let matches = end - index == literal.utf8CodeUnitCount && (0..<end - index).allSatisfy { bytes[index + $0] == literal.utf8Start[$0] }
        guard matches else { throw unexpectedValue() }
        index = end
    }

    // MARK: Errors

    /// The end of the word at `start`, or one character past it.
    private func tokenEnd(from start: Int? = nil) -> Int {
        let start = start ?? index
        var end = start
        while end < bytes.count, JSONByte.isWordCharacter(bytes[end]) || bytes[end] == UInt8(ascii: ".") || bytes[end] == UInt8(ascii: "-") { end += 1 }
        return max(end, min(start + 1, bytes.count))
    }

    private func keyEnd(from start: Int) -> Int {
        var end = start + 1
        while end < bytes.count, bytes[end] != JSONByte.quote { end += bytes[end] == JSONByte.backslash ? 2 : 1 }
        return min(end + 1, bytes.count)
    }

    private var comment: Failure? {
        guard bytes[index] == JSONByte.slash || bytes[index] == UInt8(ascii: "#") else { return nil }
        var end = index
        while end < bytes.count, bytes[end] != JSONByte.newline { end += 1 }
        return Failure(message: CoreStrings.text("JSON doesn’t allow comments."), range: index..<end, fix: (CoreStrings.text("Remove Comment"), ""))
    }

    private static var removeComma: (title: String, text: String) { (CoreStrings.text("Remove Comma"), "") }

    /// The text between single quotation marks at ``index``, with them. Only up to the end of the line.
    private var singleQuoted: Range<Int> {
        var end = index + 1
        while end < bytes.count, bytes[end] != UInt8(ascii: "'"), bytes[end] != JSONByte.newline, bytes[end] != JSONByte.carriageReturn { end += 1 }
        return end < bytes.count && bytes[end] == UInt8(ascii: "'") ? index..<end + 1 : index..<tokenEnd()
    }

    private var requoted: (title: String, text: String)? {
        let range = singleQuoted
        guard range.count > 1, bytes[range.upperBound - 1] == UInt8(ascii: "'") else { return nil }
        return (CoreStrings.text("Use Double Quotes"), JSONText.quoted(String(decoding: bytes[range.lowerBound + 1..<range.upperBound - 1], as: UTF8.self)))
    }

    private var quotedToken: (title: String, text: String)? {
        let range = index..<tokenEnd()
        guard range.allSatisfy({ JSONByte.isWordCharacter(bytes[$0]) || bytes[$0] == UInt8(ascii: "-") }) else { return nil }
        return (CoreStrings.text("Add Quotes"), JSONText.quoted(String(decoding: bytes[range], as: UTF8.self)))
    }

    private func withoutZeros(_ start: Int) -> (title: String, text: String)? {
        let text = String(decoding: bytes[start..<tokenEnd(from: start)], as: UTF8.self)
        let digits = text.drop { $0 == "-" }.drop { $0 == "0" }
        let number = (text.hasPrefix("-") ? "-" : "") + (digits.first?.isNumber == true ? "" : "0") + digits
        return (CoreStrings.text("Change to %@", number), number)
    }

    private func missingComma(isObject: Bool) -> Failure {
        if let comment { return comment }
        let byte = bytes[index]
        if byte == (isObject ? JSONByte.closeBracket : JSONByte.closeBrace) {
            return Failure(
                message: isObject ? CoreStrings.text("Close this object with a brace.") : CoreStrings.text("Close this array with a bracket."),
                range: index..<index + 1)
        }
        var failure = Failure(
            message: isObject ? CoreStrings.text("Add a comma before this key.") : CoreStrings.text("Add a comma before this item."),
            range: index..<(byte == JSONByte.quote ? keyEnd(from: index) : tokenEnd()))
        var end = index
        while end > 0, JSONByte.isWhitespace(bytes[end - 1]) { end -= 1 }
        failure.fix = Fix(title: CoreStrings.text("Add Comma"), edit: TextEdit(range: end..<end, replacement: ","))
        return failure
    }

    private func unexpectedValue() -> Failure {
        if let comment { return comment }
        let end = tokenEnd()
        let range = index..<end
        switch bytes[index] {
        case JSONByte.comma: return Failure(message: CoreStrings.text("Remove the extra comma."), range: range, fix: Self.removeComma)
        case UInt8(ascii: "'"): return Failure(message: CoreStrings.text("Use double quotes around strings."), range: singleQuoted, fix: requoted)
        case JSONByte.closeBrace, JSONByte.closeBracket: return Failure(message: CoreStrings.text("This closes something that isn’t open."), range: range)
        case UInt8(ascii: "+"), UInt8(ascii: "."): return Failure(message: CoreStrings.text("This isn’t a number JSON allows."), range: range)
        default: break
        }
        switch String(decoding: bytes[range], as: UTF8.self) {
        case "True", "TRUE":
            return Failure(message: CoreStrings.text("Write true in lowercase."), range: range, fix: (CoreStrings.text("Change to true"), "true"))
        case "False", "FALSE":
            return Failure(message: CoreStrings.text("Write false in lowercase."), range: range, fix: (CoreStrings.text("Change to false"), "false"))
        case "None", "nil", "NULL", "Null", "undefined":
            return Failure(message: CoreStrings.text("Use null for no value."), range: range, fix: (CoreStrings.text("Change to null"), "null"))
        case "NaN", "Infinity": return Failure(message: CoreStrings.text("JSON has no NaN or infinity."), range: range)
        default: return Failure(message: CoreStrings.text("Put double quotes around text."), range: range, fix: quotedToken)
        }
    }
}

/// A small, fast hash for keys and values. It isn't seeded, so equal content hashes the same in
/// two documents.
enum FNV {
    static let seed: UInt64 = 0xcbf2_9ce4_8422_2325

    @inline(__always)
    static func hash(_ bytes: some Sequence<UInt8>, seed: UInt64 = seed) -> UInt64 {
        var hash = seed
        for byte in bytes { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return mix(hash)
    }

    /// Spreads a hash's bits, so combining hashes by adding them doesn't cancel out.
    static func mix(_ value: UInt64) -> UInt64 {
        var value = (value ^ (value >> 30)) &* 0xbf58_476d_1ce4_e5b9
        value = (value ^ (value >> 27)) &* 0x94d0_49bb_1331_11eb
        return value ^ (value >> 31)
    }
}
