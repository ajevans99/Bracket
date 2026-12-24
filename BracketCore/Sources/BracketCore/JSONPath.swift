import Foundation

/// Where a value is in a document: the keys and indexes that lead to it from the top.
public struct JSONPath: Hashable, Sendable {
    public enum Component: Hashable, Sendable {
        case key(String)
        case index(Int)

        /// The component as a JSON Pointer token, before escaping.
        public var token: String {
            switch self {
            case .key(let key): key
            case .index(let index): String(index)
            }
        }
    }

    public var components: [Component]

    public init(_ components: [Component] = []) {
        self.components = components
    }

    public static let root = JSONPath()

    public var isRoot: Bool { components.isEmpty }
    public var parent: JSONPath { JSONPath(Array(components.dropLast())) }

    public func appending(_ component: Component) -> JSONPath { JSONPath(components + [component]) }

    /// The path as a JSON Pointer (RFC 6901), such as `/orders/0/total`. Empty for the top.
    public var pointer: String {
        components.map { "/" + Self.escape($0.token) }.joined()
    }

    static func escape(_ token: String) -> String {
        token.contains(where: { $0 == "~" || $0 == "/" })
            ? token.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1") : token
    }

    /// The tokens of a JSON Pointer, unescaped.
    public static func tokens(ofPointer pointer: some StringProtocol) -> [String] {
        guard pointer.hasPrefix("/") else { return [] }
        return pointer.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map {
            $0.contains("~") ? $0.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~") : String($0)
        }
    }

    /// The path as it's written in code, such as `orders[0].total`. Keys that aren't identifiers are
    /// quoted: `["first name"]`. Empty for the top.
    public var expression: String {
        var result = ""
        for component in components {
            switch component {
            case .index(let index): result += "[\(index)]"
            case .key(let key) where Self.isIdentifier(key): result += result.isEmpty ? key : "." + key
            case .key(let key): result += "[\(JSONText.quoted(key))]"
            }
        }
        return result
    }

    private static func isIdentifier(_ key: String) -> Bool {
        guard let first = key.unicodeScalars.first, first.properties.isAlphabetic || first == "_" || first == "$" else { return false }
        return key.unicodeScalars.allSatisfy { $0.properties.isAlphabetic || $0.properties.numericType != nil || $0 == "_" || $0 == "$" }
    }

    /// Reads what someone typed as a path: a JSON Pointer (`/orders/0/total`), or keys and indexes
    /// (`orders[0].total`, `orders.0.total`, `$.orders[0]["first name"]`). The tokens don't say
    /// which are indexes, because only the document can tell.
    public static func typedTokens(_ text: String) -> [String]? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("/") || text.hasPrefix("#/") {
            return tokens(ofPointer: text.hasPrefix("#") ? text.dropFirst() : text[...])
        }
        var tokens: [String] = []
        var current = ""
        var rest = text[...]
        if rest.hasPrefix("$.") { rest = rest.dropFirst(2) } else if rest.hasPrefix("$[") { rest = rest.dropFirst() }
        func finish() {
            if !current.isEmpty { tokens.append(current) }
            current = ""
        }
        while let character = rest.first {
            switch character {
            case ".":
                finish()
                rest = rest.dropFirst()
            case "[":
                finish()
                guard let close = rest.firstIndex(of: "]") else { return nil }
                let inside = rest[rest.index(after: rest.startIndex)..<close]
                tokens.append(inside.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")))
                rest = rest[rest.index(after: close)...]
            default:
                current.append(character)
                rest = rest.dropFirst()
            }
        }
        finish()
        return tokens.isEmpty ? nil : tokens
    }
}
