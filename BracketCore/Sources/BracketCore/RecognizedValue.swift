import Foundation

/// What a value means to a person, when its text says so.
public enum RecognizedValue: Hashable, Sendable {
    case color(ThemeColor, opacity: Double)
    case date(Date, hasTime: Bool)
    case link(URL)

    /// - Parameter text: A string's text, without quotes or escapes.
    public init?(string text: String) {
        guard let first = text.utf8.first, text.utf8.count <= 2_048 else { return nil }
        switch first {
        case UInt8(ascii: "#"): self.init(hexColor: text.dropFirst())
        case UInt8(ascii: "0")...UInt8(ascii: "9"): self.init(isoDate: text)
        case UInt8(ascii: "h"), UInt8(ascii: "m"): self.init(link: text)
        default: return nil
        }
    }

    /// A number is a date only if its key says so, because any number could be one.
    public init?(number text: String, key: String?) {
        guard let key, Self.namesTime(key), let value = Double(text), value == value.rounded() else { return nil }
        // From 2001 to 2100, in seconds or milliseconds.
        switch value {
        case 1_000_000_000..<4_102_444_800: self = .date(Date(timeIntervalSince1970: value), hasTime: true)
        case 1_000_000_000_000..<4_102_444_800_000: self = .date(Date(timeIntervalSince1970: value / 1_000), hasTime: true)
        default: return nil
        }
    }

    private init?(hexColor digits: Substring) {
        guard [3, 4, 6, 8].contains(digits.utf8.count), digits.allSatisfy(\.isHexDigit) else { return nil }
        let full = digits.utf8.count < 6 ? digits.map { "\($0)\($0)" }.joined() : String(digits)
        guard let value = UInt32(full, radix: 16) else { return nil }
        self = full.utf8.count == 8 ? .color(ThemeColor(value >> 8), opacity: Double(value & 0xFF) / 255) : .color(ThemeColor(value), opacity: 1)
    }

    private init?(isoDate text: String) {
        let bytes = Array(text.utf8)
        func isDigit(_ index: Int) -> Bool { (0x30...0x39).contains(bytes[index]) }
        guard (10...35).contains(bytes.count), [0, 1, 2, 3, 5, 6, 8, 9].allSatisfy(isDigit), bytes[4] == 0x2D, bytes[7] == 0x2D else { return nil }
        func number(_ range: Range<Int>) -> Int { bytes[range].reduce(0) { $0 * 10 + Int($1) - 0x30 } }
        let (year, month, day) = (number(0..<4), number(5..<7), number(8..<10))
        // Foundation takes February 31 to be in March.
        let isLeap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let days = [31, isLeap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard (1...12).contains(month), (1...days[month - 1]).contains(day) else { return nil }
        if bytes.count == 10 {
            guard let date = try? Date(text, strategy: Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()) else { return nil }
            self = .date(date, hasTime: false)
            return
        }
        // Without a time zone there's no telling when it was.
        guard bytes[10] | 0x20 == 0x74, let last = bytes.last, last | 0x20 == 0x7A || text.dropFirst(11).contains(where: { $0 == "+" || $0 == "-" }) else {
            return nil
        }
        let upper = text.uppercased()
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: upper.contains("."))
        guard let date = try? Date(upper, strategy: style) else { return nil }
        self = .date(date, hasTime: true)
    }

    /// Only links that lead to a web page or a new message. Others could open anything.
    private init?(link text: String) {
        guard text.hasPrefix("https://") || text.hasPrefix("http://") || text.hasPrefix("mailto:"), !text.contains(where: \.isWhitespace),
            let url = URL(string: text), url.scheme == "mailto" ? text.contains("@") : url.host()?.isEmpty == false
        else { return nil }
        self = .link(url)
    }

    private static let timeNames: Set = [
        "at", "on", "time", "date", "timestamp", "ts", "created", "updated", "modified", "expires", "expiry", "exp", "iat", "nbf",
    ]

    /// Whether the last word of a key, such as `created_at` or `expiresAt`, is about time.
    private static func namesTime(_ key: String) -> Bool {
        var word = ""
        for character in key.reversed() {
            guard character.isLetter else {
                if word.isEmpty { continue }
                break
            }
            word.append(character)
            if character.isUppercase, word.count > 1, word.contains(where: \.isLowercase) { break }
        }
        return timeNames.contains(String(word.reversed()).lowercased())
    }
}

extension JSONTree {
    /// What a value means, if it's a color, a date, or a link.
    public func recognized(_ node: Node) -> RecognizedValue? {
        guard range(node).count <= 2_048 else { return nil }
        switch kind(node) {
        case .string: return string(node).flatMap(RecognizedValue.init(string:))
        case .number: return RecognizedValue(number: text(node), key: key(node))
        default: return nil
        }
    }
}
