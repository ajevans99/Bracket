/// What's being typed, and where it is in the document.
///
/// It comes from reading the text up to the insertion point, not from a ``JSONTree``. Text that's being
/// typed usually isn't valid JSON, and this only needs what comes before to make sense.
public struct TypingContext: Sendable, Hashable {
    public enum Role: Sendable, Hashable {
        /// A key of the object at ``path``.
        case key
        /// The value at ``path``.
        case value
    }

    /// A key that's already in the object, and its value if that's text, a number or the like.
    public struct Sibling: Sendable, Hashable {
        public var key: String
        /// The value as it's written.
        public var literal: String?
    }

    public var role: Role
    public var path: JSONPath
    /// The bytes of what's been typed of the key or value, with its quotation marks. Empty if nothing has.
    public var token: Range<Int>
    /// What's been typed up to the insertion point, without the quotation mark.
    public var typed: String
    public var isInQuotes: Bool
    /// The object's other keys, before and after.
    public var siblings: [Sibling] = []
    /// Whether a colon already follows the key.
    public var hasColon = false
    /// Where the value before this one ends, if a comma has to follow it.
    public var missingCommaBefore: Int?
    /// Whether another key or value follows without a comma between.
    public var needsCommaAfter = false

    /// How far past the insertion point to look for the object's other keys.
    static let lookahead = 200_000

    /// `nil` where neither a key nor a value goes, such as after a key and before its colon.
    public init?(in source: SourceText, at offset: Int) {
        var scanner = ContextScanner(bytes: source.bytes, caret: offset)
        guard let context = scanner.scan() else { return nil }
        self = context
    }

    fileprivate init(role: Role, path: JSONPath, token: Range<Int>, typed: String, isInQuotes: Bool) {
        self.role = role
        self.path = path
        self.token = token
        self.typed = typed
        self.isInQuotes = isInQuotes
    }
}

private struct ContextScanner {
    private struct Frame {
        enum Expecting { case key, colon, value, comma }
        var isObject: Bool
        var expecting: Expecting
        /// The key whose value comes next, or an array's position.
        var key = ""
        var index = 0
        var siblings: [TypingContext.Sibling] = []
        /// Where the last value ends.
        var end = 0
    }

    let bytes: [UInt8]
    let caret: Int
    private var stack: [Frame] = []
    private var index = 0

    init(bytes: [UInt8], caret: Int) {
        self.bytes = bytes
        self.caret = min(caret, bytes.count)
    }

    mutating func scan() -> TypingContext? {
        while index < caret {
            let byte = bytes[index]
            switch byte {
            case JSONByte.quote:
                let start = index
                let end = stringEnd(from: start)
                // Inside the string, or against its end with the closing mark still to come.
                if end.next > caret || (end.next == caret && !end.isClosed) { return context(token: start..<end.next, isInQuotes: true) }
                index = end.next
                finish(start..<index, isString: true)
            case JSONByte.openBrace, JSONByte.openBracket:
                stack.append(Frame(isObject: byte == JSONByte.openBrace, expecting: byte == JSONByte.openBrace ? .key : .value))
                index += 1
            case JSONByte.closeBrace, JSONByte.closeBracket:
                if !stack.isEmpty { stack.removeLast() }
                index += 1
                finish(nil, isString: false)
            case JSONByte.colon:
                if stack.last?.isObject == true { stack[stack.count - 1].expecting = .value }
                index += 1
            case JSONByte.comma:
                if let last = stack.last {
                    stack[stack.count - 1].expecting = last.isObject ? .key : .value
                    if !last.isObject { stack[stack.count - 1].index += 1 }
                }
                index += 1
            case _ where JSONByte.isWhitespace(byte): index += 1
            default:
                let start = index
                while index < bytes.count, Self.isScalar(bytes[index]) { index += 1 }
                if index == start { index += 1 }
                if index >= caret { return context(token: start..<index, isInQuotes: false) }
                finish(start..<index, isString: false)
            }
        }
        return context(token: caret..<caret, isInQuotes: false)
    }

    /// A key or a value has ended at ``index``.
    private mutating func finish(_ range: Range<Int>?, isString: Bool) {
        guard var frame = stack.popLast() else { return }
        if frame.isObject, frame.expecting == .key || frame.expecting == .comma {
            guard let range, isString else { return stack.append(frame) }
            frame.key = JSONText.unescaped(bytes[range.lowerBound + 1..<max(range.upperBound - 1, range.lowerBound + 1)])
            frame.expecting = .colon
        } else {
            if frame.isObject { frame.siblings.append(.init(key: frame.key, literal: range.map { String(decoding: bytes[$0], as: UTF8.self) })) }
            frame.expecting = .comma
            frame.end = index
        }
        stack.append(frame)
    }

    /// Where a string that starts at `start` ends: at its closing mark, or at the end of the line.
    private func stringEnd(from start: Int) -> (next: Int, isClosed: Bool) {
        var end = start + 1
        while end < bytes.count {
            switch bytes[end] {
            case JSONByte.quote: return (end + 1, true)
            case JSONByte.backslash: end += 2
            case JSONByte.newline, 0x0D: return (end, false)
            default: end += 1
            }
        }
        return (min(end, bytes.count), false)
    }

    private func context(token: Range<Int>, isInQuotes: Bool) -> TypingContext? {
        var components: [JSONPath.Component] = stack.dropLast().map { $0.isObject ? .key($0.key) : .index($0.index) }
        let typedStart = token.lowerBound + (isInQuotes ? 1 : 0)
        let typed = JSONText.unescaped(bytes[min(typedStart, caret)..<caret])
        guard let frame = stack.last else {
            // The whole document, before there's anything in it.
            guard bytes[..<token.lowerBound].allSatisfy(JSONByte.isWhitespace) else { return nil }
            return TypingContext(role: .value, path: .root, token: token, typed: typed, isInQuotes: isInQuotes)
        }
        // After a value with space between, something new has begun.
        let isNew = frame.expecting == .comma && token.lowerBound > frame.end
        let role: TypingContext.Role
        switch frame.expecting {
        case .key: role = .key
        case .value: role = .value
        case .comma where isNew: role = frame.isObject ? .key : .value
        case .colon, .comma: return nil
        }
        if role == .value { components.append(frame.isObject ? .key(frame.key) : .index(frame.index + (isNew ? 1 : 0))) }
        // A key is always in quotation marks, once it has any.
        var context = TypingContext(role: role, path: JSONPath(components), token: token, typed: typed, isInQuotes: isInQuotes)
        if isNew { context.missingCommaBefore = frame.end }
        context.siblings = frame.siblings
        look(ahead: &context, isObject: frame.isObject)
        return context
    }

    /// Finds what follows in the same object or array.
    private func look(ahead context: inout TypingContext, isObject: Bool) {
        let limit = min(bytes.count, caret + TypingContext.lookahead)
        var position = context.token.upperBound
        func skipSpace() { while position < limit, JSONByte.isWhitespace(bytes[position]) { position += 1 } }
        skipSpace()
        guard position < limit else { return }
        let next = bytes[position]
        if context.role == .key, next == JSONByte.colon { context.hasColon = true }
        context.needsCommaAfter = next == JSONByte.quote || next == JSONByte.openBrace || next == JSONByte.openBracket || Self.isScalar(next)
        guard isObject else { return }
        var depth = 0
        var last: String?
        while position < limit {
            let byte = bytes[position]
            switch byte {
            case JSONByte.quote:
                let end = stringEnd(from: position)
                if depth == 0, end.isClosed { last = JSONText.unescaped(bytes[position + 1..<end.next - 1]) }
                position = max(end.next, position + 1)
                continue
            case JSONByte.openBrace, JSONByte.openBracket: depth += 1
            case JSONByte.closeBrace, JSONByte.closeBracket:
                depth -= 1
                if depth < 0 { return }
            case JSONByte.colon where depth == 0:
                if let key = last { context.siblings.append(.init(key: key)) }
                last = nil
            case JSONByte.comma where depth == 0: last = nil
            default: break
            }
            position += 1
        }
    }

    private static func isScalar(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte) || (0x61...0x7A).contains(byte) || (0x41...0x5A).contains(byte) || [0x2B, 0x2D, 0x2E, 0x5F].contains(byte)
    }
}
