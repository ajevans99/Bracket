import Foundation

/// Reading and writing JSON string literals.
public enum JSONText {
    /// `string` as a JSON string literal, in quotes. Only what must be escaped is.
    public static func quoted(_ string: String) -> String {
        var result = "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            case "\u{08}": result += "\\b"
            case "\u{0C}": result += "\\f"
            case _ where scalar.value < 0x20:
                let hex = String(scalar.value, radix: 16)
                result += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }

    /// The text a string literal stands for, given with its quotes.
    public static func contents(ofLiteral literal: some StringProtocol) -> String {
        unescaped(ArraySlice(literal.dropFirst().dropLast(literal.count > 1 && literal.hasSuffix("\"") ? 1 : 0).utf8))
    }

    /// The text of a string literal's contents, between its quotes, with escapes resolved. A lone
    /// surrogate, which has no character, becomes `�`.
    static func unescaped(_ bytes: ArraySlice<UInt8>) -> String {
        guard bytes.contains(JSONByte.backslash) else { return String(decoding: bytes, as: UTF8.self) }
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = bytes.startIndex
        func hex4(at start: Int) -> UInt32? {
            guard start + 4 <= bytes.endIndex else { return nil }
            return UInt32(String(decoding: bytes[start..<start + 4], as: UTF8.self), radix: 16)
        }
        while index < bytes.endIndex {
            let byte = bytes[index]
            guard byte == JSONByte.backslash, index + 1 < bytes.endIndex else {
                output.append(byte)
                index += 1
                continue
            }
            let escape = bytes[index + 1]
            index += 2
            switch escape {
            case UInt8(ascii: "n"): output.append(0x0A)
            case UInt8(ascii: "t"): output.append(0x09)
            case UInt8(ascii: "r"): output.append(0x0D)
            case UInt8(ascii: "b"): output.append(0x08)
            case UInt8(ascii: "f"): output.append(0x0C)
            case UInt8(ascii: "u"):
                guard var code = hex4(at: index) else { continue }
                index += 4
                if (0xD800..<0xDC00).contains(code), index + 1 < bytes.endIndex, bytes[index] == JSONByte.backslash,
                    bytes[index + 1] == UInt8(ascii: "u"), let low = hex4(at: index + 2), (0xDC00..<0xE000).contains(low)
                {
                    index += 6
                    code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                }
                output.append(contentsOf: String(Unicode.Scalar(code) ?? "\u{FFFD}").utf8)
            default: output.append(escape)
            }
        }
        return String(decoding: output, as: UTF8.self)
    }
}
