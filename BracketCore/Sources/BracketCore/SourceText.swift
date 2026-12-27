import Foundation

/// The text of a document as UTF-8, with what's needed to convert between its byte offsets and the
/// UTF-16 offsets text views use.
///
/// The bytes are shared, never copied, so passing one between tasks costs nothing.
public struct SourceText: Sendable {
    public let bytes: [UInt8]
    /// Whether every byte is ASCII, so byte and UTF-16 offsets are the same.
    public let isASCII: Bool
    /// The UTF-16 offset at every multiple of ``checkpointStride`` bytes. Empty for ASCII text.
    private let checkpoints: [Int]
    private static let checkpointStride = 1_024

    /// - Parameter bytes: Valid UTF-8.
    public init(utf8 bytes: [UInt8]) {
        self.bytes = bytes
        isASCII = Self.isASCII(bytes)
        checkpoints = isASCII ? [] : Self.makeCheckpoints(bytes)
    }

    public init(_ string: String) {
        self.init(utf8: Array(string.utf8))
    }

    public static let empty = SourceText(utf8: [])

    public var count: Int { bytes.count }
    public var isEmpty: Bool { bytes.isEmpty }
    public var string: String { String(decoding: bytes, as: UTF8.self) }

    /// Whether there's nothing but whitespace.
    public var isBlank: Bool { bytes.allSatisfy(JSONByte.isWhitespace) }

    /// Whether it begins the way an object or an array does. If it isn't valid JSON, it was probably meant to be.
    public var beginsLikeJSON: Bool { bytes.first { !JSONByte.isWhitespace($0) }.map { $0 == UInt8(ascii: "{") || $0 == UInt8(ascii: "[") } ?? false }

    public func string(in range: Range<Int>) -> String {
        String(decoding: bytes[range.clamped(to: 0..<bytes.count)], as: UTF8.self)
    }

    /// The text in `range`, cut to at most `limit` bytes without splitting a character.
    public func prefix(of range: Range<Int>, limit: Int) -> (text: String, isTruncated: Bool) {
        guard range.count > limit else { return (string(in: range), false) }
        var end = range.lowerBound + limit
        while end > range.lowerBound, bytes[end] & 0xC0 == 0x80 { end -= 1 }
        return (string(in: range.lowerBound..<end), true)
    }

    // MARK: UTF-16 offsets

    public func utf16Offset(ofByte offset: Int) -> Int {
        let offset = min(max(offset, 0), bytes.count)
        guard !isASCII else { return offset }
        let block = offset / Self.checkpointStride
        var utf16 = checkpoints[block]
        for index in (block * Self.checkpointStride)..<offset { utf16 += Self.utf16Width(bytes[index]) }
        return utf16
    }

    public func byteOffset(ofUTF16 offset: Int) -> Int {
        guard !isASCII else { return min(max(offset, 0), bytes.count) }
        // The last checkpoint at or before the offset.
        var low = 0
        var high = checkpoints.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if checkpoints[middle] <= offset { low = middle } else { high = middle - 1 }
        }
        var utf16 = checkpoints[low]
        var index = low * Self.checkpointStride
        while index < bytes.count {
            let width = Self.utf16Width(bytes[index])
            // Continuation bytes have no width, so this stops only at the start of a character.
            if width > 0, utf16 >= offset { break }
            utf16 += width
            index += 1
        }
        return index
    }

    public func utf16Range(of range: Range<Int>) -> NSRange {
        let start = utf16Offset(ofByte: range.lowerBound)
        return NSRange(location: start, length: utf16Offset(ofByte: range.upperBound) - start)
    }

    public func byteRange(ofUTF16 range: NSRange) -> Range<Int> {
        let start = byteOffset(ofUTF16: range.location)
        return start..<max(start, byteOffset(ofUTF16: NSMaxRange(range)))
    }

    // MARK: Lines

    /// The line and column of a byte offset, both from 1. Columns count characters.
    public func position(ofByte offset: Int) -> (line: Int, column: Int) {
        let offset = min(max(offset, 0), bytes.count)
        var line = 1
        var lineStart = 0
        bytes.withUnsafeBufferPointer { bytes in
            for index in 0..<offset where bytes[index] == JSONByte.newline {
                line += 1
                lineStart = index + 1
            }
        }
        return (line, string(in: lineStart..<offset).count + 1)
    }

    /// How the lines end: `\r\n` if the first line does.
    public var lineEnding: String {
        guard let newline = bytes.firstIndex(of: JSONByte.newline) else { return "\n" }
        return newline > 0 && bytes[newline - 1] == JSONByte.carriageReturn ? "\r\n" : "\n"
    }

    /// The length in bytes of the longest line.
    public var longestLine: Int {
        bytes.withUnsafeBufferPointer { bytes in
            var longest = 0
            var start = 0
            for index in bytes.indices where bytes[index] == JSONByte.newline {
                longest = max(longest, index - start)
                start = index + 1
            }
            return max(longest, bytes.count - start)
        }
    }

    public func replacing(_ range: Range<Int>, with replacement: String) -> SourceText {
        var bytes = bytes
        bytes.replaceSubrange(range, with: replacement.utf8)
        return SourceText(utf8: bytes)
    }

    // MARK: Building

    private static func isASCII(_ bytes: [UInt8]) -> Bool {
        bytes.withUnsafeBufferPointer { bytes in
            var start = 0
            while start < bytes.count {
                let end = min(start + 4_096, bytes.count)
                var combined: UInt8 = 0
                for index in start..<end { combined |= bytes[index] }
                if combined >= 0x80 { return false }
                start = end
            }
            return true
        }
    }

    private static func makeCheckpoints(_ bytes: [UInt8]) -> [Int] {
        bytes.withUnsafeBufferPointer { bytes in
            var checkpoints: [Int] = []
            checkpoints.reserveCapacity(bytes.count / checkpointStride + 1)
            var utf16 = 0
            for index in bytes.indices {
                if index % checkpointStride == 0 { checkpoints.append(utf16) }
                utf16 += utf16Width(bytes[index])
            }
            if bytes.count % checkpointStride == 0 { checkpoints.append(utf16) }
            return checkpoints
        }
    }

    /// The UTF-16 units of the character a byte starts: none for a continuation byte.
    @inline(__always)
    private static func utf16Width(_ byte: UInt8) -> Int {
        byte & 0xC0 == 0x80 ? 0 : byte >= 0xF0 ? 2 : 1
    }
}

extension SourceText: Equatable {
    public static func == (lhs: SourceText, rhs: SourceText) -> Bool { lhs.bytes == rhs.bytes }
}

/// The ASCII characters JSON's grammar uses.
enum JSONByte {
    static let tab: UInt8 = 0x09
    static let newline: UInt8 = 0x0A
    static let carriageReturn: UInt8 = 0x0D
    static let space: UInt8 = 0x20
    static let quote: UInt8 = 0x22
    static let comma: UInt8 = 0x2C
    static let colon: UInt8 = 0x3A
    static let slash: UInt8 = 0x2F
    static let openBracket: UInt8 = 0x5B
    static let backslash: UInt8 = 0x5C
    static let closeBracket: UInt8 = 0x5D
    static let openBrace: UInt8 = 0x7B
    static let closeBrace: UInt8 = 0x7D

    @inline(__always)
    static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == space || byte == newline || byte == tab || byte == carriageReturn
    }

    @inline(__always)
    static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }

    static func isWordCharacter(_ byte: UInt8) -> Bool {
        isDigit(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || byte == 0x5F || byte == 0x24 || byte >= 0x80
    }
}
