import Foundation

/// A color, written as `#RRGGBB`.
public struct ThemeColor: Hashable, Sendable, Codable, CustomStringConvertible {
    /// From 0 to 1, in sRGB.
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public init(_ hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    public init?(_ text: String) {
        guard text.utf8.count == 7, text.hasPrefix("#"), text.dropFirst().allSatisfy(\.isHexDigit), let hex = UInt32(text.dropFirst(), radix: 16) else {
            return nil
        }
        self.init(hex)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let color = ThemeColor(text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "“\(text)” isn’t a color such as #1A7F37.")
        }
        self = color
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }

    public var description: String {
        let parts = [red, green, blue].map { Int((min(max($0, 0), 1) * 255).rounded()) }
        return "#" + parts.map { ($0 < 16 ? "0" : "") + String($0, radix: 16, uppercase: true) }.joined()
    }

    /// Relative luminance, as WCAG defines it.
    var luminance: Double {
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// The WCAG contrast ratio, from 1 to 21.
    public func contrast(with other: ThemeColor) -> Double {
        let (light, dark) = (max(luminance, other.luminance), min(luminance, other.luminance))
        return (light + 0.05) / (dark + 0.05)
    }

    public func mixed(with other: ThemeColor, by amount: Double) -> ThemeColor {
        func mix(_ from: Double, _ to: Double) -> Double { from + (to - from) * amount }
        return ThemeColor(red: mix(red, other.red), green: mix(green, other.green), blue: mix(blue, other.blue))
    }

    /// The nearest color, toward black or white, that has at least `ratio` contrast with `background`.
    public func strengthened(against background: ThemeColor, to ratio: Double) -> ThemeColor {
        guard contrast(with: background) < ratio else { return self }
        let end = background.luminance > 0.18 ? ThemeColor(0x000000) : ThemeColor(0xFFFFFF)
        var (low, high) = (0.0, 1.0)
        for _ in 0..<16 {
            let middle = (low + high) / 2
            if mixed(with: end, by: middle).contrast(with: background) >= ratio { high = middle } else { low = middle }
        }
        return mixed(with: end, by: high)
    }
}

/// How the parts of JSON look. A theme is saved as JSON, and ``schemaText`` describes it.
public struct ColorTheme: Hashable, Sendable, Codable, Identifiable {
    public enum Part: String, Sendable, Hashable, CaseIterable, Codable, CodingKeyRepresentable {
        case key, string, escape, number, boolean, null, punctuation
    }

    public struct Style: Hashable, Sendable, Codable {
        /// On a light background.
        public var light: ThemeColor
        /// On a dark background.
        public var dark: ThemeColor
        public var bold: Bool
        public var italic: Bool

        public init(light: ThemeColor, dark: ThemeColor, bold: Bool = false, italic: Bool = false) {
            self.light = light
            self.dark = dark
            self.bold = bold
            self.italic = italic
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            light = try container.decode(ThemeColor.self, forKey: .light)
            dark = try container.decode(ThemeColor.self, forKey: .dark)
            bold = try container.decodeIfPresent(Bool.self, forKey: .bold) ?? false
            italic = try container.decodeIfPresent(Bool.self, forKey: .italic) ?? false
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(light, forKey: .light)
            try container.encode(dark, forKey: .dark)
            if bold { try container.encode(true, forKey: .bold) }
            if italic { try container.encode(true, forKey: .italic) }
        }

        private enum CodingKeys: CodingKey { case light, dark, bold, italic }
    }

    public var name: String
    private var parts: [Part: Style]

    public var id: String { name }

    public init(name: String, parts: [Part: Style]) {
        self.name = name
        self.parts = parts
    }

    /// Parts a theme leaves out look as they do in Bracket's own.
    public subscript(part: Part) -> Style {
        get { parts[part] ?? Self.bracket.parts[part]! }
        set { parts[part] = newValue }
    }

    private enum CodingKeys: String, CodingKey {
        case schema = "$schema"
        case name, parts
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw DecodingError.dataCorruptedError(forKey: .name, in: container, debugDescription: "The theme needs a name.") }
        parts = try container.decode([Part: Style].self, forKey: .parts)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.schemaURI, forKey: .schema)
        try container.encode(name, forKey: .name)
        try container.encode(parts, forKey: .parts)
    }

    // MARK: As a file

    public struct ReadError: LocalizedError {
        var message: String
        public var errorDescription: String? { message }
    }

    /// Reads a theme, or says what's wrong with it in a sentence.
    public init(json: String) throws {
        do {
            self = try JSONDecoder().decode(ColorTheme.self, from: Data(json.utf8))
        } catch DecodingError.dataCorrupted(let context) where context.codingPath.isEmpty {
            throw ReadError(message: "This file isn’t valid JSON.")
        } catch DecodingError.keyNotFound(let key, _) {
            throw ReadError(message: "This theme is missing “\(key.stringValue)”.")
        } catch DecodingError.dataCorrupted(let context) {
            throw ReadError(message: context.debugDescription)
        } catch {
            throw ReadError(message: "This file isn’t a Bracket theme.")
        }
    }

    /// The theme's file, with its parts in the order they're listed in Bracket.
    public func json(indent: JSONFormatter.Indent = .twoSpaces) -> String {
        func literal(_ style: Style) -> String {
            var fields = ["\"light\": \"\(style.light)\"", "\"dark\": \"\(style.dark)\""]
            if style.bold { fields.append("\"bold\": true") }
            if style.italic { fields.append("\"italic\": true") }
            return "{ " + fields.joined(separator: ", ") + " }"
        }
        let lines = Part.allCases.map { "\(indent.text)\(indent.text)\"\($0.rawValue)\": \(literal(self[$0]))" }
        return """
            {
            \(indent.text)"$schema": \(JSONText.quoted(Self.schemaURI)),
            \(indent.text)"name": \(JSONText.quoted(name)),
            \(indent.text)"parts": {
            \(lines.joined(separator: ",\n"))
            \(indent.text)}
            }

            """
    }

    /// Whether a document is a theme.
    public static func isTheme(_ tree: JSONTree) -> Bool {
        tree.kind(JSONTree.root) == .object && tree.child(JSONTree.root, key: "$schema").flatMap(tree.string) == schemaURI
    }

    // MARK: Built in

    public static let builtIn = [bracket, highContrast, colorblindSafe, monochrome, warm]

    private static func style(_ light: UInt32, _ dark: UInt32, bold: Bool = false, italic: Bool = false) -> Style {
        Style(light: ThemeColor(light), dark: ThemeColor(dark), bold: bold, italic: italic)
    }

    /// Keys stand out most, because they're what people look for. Red and orange are left for
    /// problems.
    public static let bracket = ColorTheme(
        name: "Bracket",
        parts: [
            .key: style(0x00758C, 0x4FC3DA, bold: true),
            .string: style(0x2C7A3F, 0x8CCB83),
            .escape: style(0x746400, 0xDDD07A),
            .number: style(0x2A5FC4, 0x86B4FF),
            .boolean: style(0x8A3FB8, 0xD0A4F6),
            .null: style(0x6B7075, 0x9A9FA6, italic: true),
            .punctuation: style(0x85898E, 0x7E848B),
        ])

    public static let highContrast = ColorTheme(
        name: "High Contrast",
        parts: [
            .key: style(0x003E4D, 0x8FE9FF, bold: true),
            .string: style(0x0B4A1C, 0xB4F5AB),
            .escape: style(0x4A3F00, 0xFFF1A0),
            .number: style(0x0B3A8F, 0xC2D9FF),
            .boolean: style(0x5A1A80, 0xEBD0FF, bold: true),
            .null: style(0x3F4347, 0xD0D4D9, italic: true),
            .punctuation: style(0x3F4347, 0xD0D4D9),
        ])

    /// Told apart by lightness and weight as well as hue, with blue against yellow, which most
    /// people who are colorblind can tell apart.
    public static let colorblindSafe = ColorTheme(
        name: "Colorblind Safe",
        parts: [
            .key: style(0x00508F, 0x6CB6FF, bold: true),
            .string: style(0x806000, 0xF0D060),
            .escape: style(0x4D3A00, 0xFFF3C4, bold: true),
            .number: style(0x202428, 0xFFFFFF),
            .boolean: style(0x7E17E6, 0xD96CAC, bold: true),
            .null: style(0x6B7075, 0x9A9FA6, italic: true),
            .punctuation: style(0x85898E, 0x7E848B),
        ])

    public static let monochrome = ColorTheme(
        name: "Monochrome",
        parts: [
            .key: style(0x101214, 0xF5F6F7, bold: true),
            .string: style(0x4A4F54, 0xBFC4C9),
            .escape: style(0x101214, 0xF5F6F7),
            .number: style(0x2B2F33, 0xDDE0E3),
            .boolean: style(0x2B2F33, 0xDDE0E3, bold: true),
            .null: style(0x6B7075, 0x9A9FA6, italic: true),
            .punctuation: style(0x85898E, 0x7E848B),
        ])

    public static let warm = ColorTheme(
        name: "Warm",
        parts: [
            .key: style(0x8A4B14, 0xE8B07A, bold: true),
            .string: style(0x5F6B12, 0xBFC878),
            .escape: style(0x2E7466, 0x8FD0BF),
            .number: style(0x2E6F80, 0x8CC7D6),
            .boolean: style(0x8F3F71, 0xE0A3C4),
            .null: style(0x776A5E, 0xA89B8C, italic: true),
            .punctuation: style(0x8F8375, 0x8C8073),
        ])

    /// Colors for what's nested, outermost first, to use in turn.
    public static let depthColors: [Style] = [
        style(0x00758C, 0x4FC3DA), style(0x8A3FB8, 0xD0A4F6), style(0x2C7A3F, 0x8CCB83), style(0x2A5FC4, 0x86B4FF), style(0x746400, 0xDDD07A),
        style(0xA0407C, 0xF0A6CF),
    ]

    // MARK: Its schema

    public static let schemaURI = "https://ajevans.dev/bracket/theme.schema.json"

    public static let schemaText = """
        {
          "$schema": "https://json-schema.org/draft/2020-12/schema",
          "$id": "https://ajevans.dev/bracket/theme.schema.json",
          "title": "Bracket Theme",
          "description": "Colors for JSON in Bracket. Parts you leave out look as they do in the Bracket theme.",
          "type": "object",
          "required": ["name", "parts"],
          "additionalProperties": false,
          "properties": {
            "$schema": { "type": "string" },
            "name": {
              "description": "What the theme is called in Settings.",
              "type": "string",
              "minLength": 1
            },
            "parts": {
              "description": "How each part of JSON looks.",
              "type": "object",
              "additionalProperties": false,
              "properties": {
                "key": { "description": "The names of values in an object.", "$ref": "#/$defs/style" },
                "string": { "description": "Text.", "$ref": "#/$defs/style" },
                "escape": { "description": "Escaped characters in text, such as \\\\n.", "$ref": "#/$defs/style" },
                "number": { "description": "Numbers.", "$ref": "#/$defs/style" },
                "boolean": { "description": "true and false.", "$ref": "#/$defs/style" },
                "null": { "description": "null.", "$ref": "#/$defs/style" },
                "punctuation": { "description": "Brackets, colons, and commas.", "$ref": "#/$defs/style" }
              }
            }
          },
          "$defs": {
            "style": {
              "type": "object",
              "required": ["light", "dark"],
              "additionalProperties": false,
              "properties": {
                "light": { "description": "The color on a light background.", "$ref": "#/$defs/color" },
                "dark": { "description": "The color on a dark background.", "$ref": "#/$defs/color" },
                "bold": { "type": "boolean", "default": false },
                "italic": { "type": "boolean", "default": false }
              }
            },
            "color": {
              "description": "Red, green, and blue in hexadecimal, such as #1A7F37.",
              "type": "string",
              "pattern": "^#[0-9A-Fa-f]{6}$"
            }
          }
        }

        """
}
