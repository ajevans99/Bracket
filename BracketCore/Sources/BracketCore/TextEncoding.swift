import Foundation

/// How a file's text is encoded, kept so saving doesn't change it.
public enum FileEncoding: Sendable, Hashable {
    case utf8
    case utf8WithBOM
    case utf16LittleEndian
    case utf16BigEndian

    public var name: String {
        switch self {
        case .utf8: "UTF-8"
        case .utf8WithBOM: "UTF-8 with BOM"
        case .utf16LittleEndian: "UTF-16 LE"
        case .utf16BigEndian: "UTF-16 BE"
        }
    }

    private static let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// The text of a file, or `nil` if it isn't text in one of these encodings.
    public static func decode(_ data: Data) -> (text: SourceText, encoding: FileEncoding)? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            let isLittle = data.first == 0xFF
            guard let string = String(data: data.dropFirst(2), encoding: isLittle ? .utf16LittleEndian : .utf16BigEndian) else { return nil }
            return (SourceText(string), isLittle ? .utf16LittleEndian : .utf16BigEndian)
        }
        let hasBOM = data.starts(with: utf8BOM)
        let bytes = [UInt8](hasBOM ? data.dropFirst(3) : data)
        let text = SourceText(utf8: bytes)
        guard text.isASCII || String(validating: bytes, as: UTF8.self) != nil else { return nil }
        return (text, hasBOM ? .utf8WithBOM : .utf8)
    }

    public func encode(_ text: SourceText) -> Data {
        switch self {
        case .utf8: Data(text.bytes)
        case .utf8WithBOM: Data(Self.utf8BOM + text.bytes)
        case .utf16LittleEndian: Data([0xFF, 0xFE]) + (text.string.data(using: .utf16LittleEndian) ?? Data())
        case .utf16BigEndian: Data([0xFE, 0xFF]) + (text.string.data(using: .utf16BigEndian) ?? Data())
        }
    }
}
