import Foundation
import JSONSchema
import OrderedCollections
import OrderedJSON

/// Drafts a schema that describes a sample document.
///
/// A sample can't say what's allowed, only what it has. So a draft lists types, keys and formats,
/// and requires only keys that every object in the same place has. Limits and allowed values are
/// left for a person to add.
public struct SchemaDraft: Sendable, Hashable {
    public var title: String?
    /// Whether keys that are always there are listed in `required`.
    public var requiresKeys = true
    /// Whether text that always looks like a date, an email address and so on gets a `format`.
    public var detectsFormats = true

    public init(title: String? = nil) { self.title = title }

    public func make(from tree: JSONTree, indent: JSONFormatter.Indent = .twoSpaces) throws -> String {
        var shape = Shape()
        try Self.add(JSONTree.root, of: tree, to: &shape)
        var schema: OrderedDictionary<String, JSONValue> = ["$schema": .string(SchemaDocument.metaschemaURI)]
        if let title, !title.isEmpty { schema["title"] = .string(title) }
        schema.merge(describe(shape)) { first, _ in first }
        // Laid out the way Bracket formats everything else.
        let text = try JSONValue.object(schema).serialized()
        return try JSONFormatter(style: .pretty(indent)).format(JSONTree.parse(text)).string + "\n"
    }

    /// What's been seen in one place: every item of an array adds to the same shape.
    private struct Shape {
        var counts: [JSONKind: Int] = [:]
        var hasFractions = false
        /// The formats every string so far has had.
        var formats: Set<String>?
        var properties: OrderedDictionary<String, Shape> = [:]
        var timesPresent = 0
        /// The shape of an array's items. Boxed, because a struct can't contain itself.
        var items: [Shape] = []
    }

    private static func add(_ node: JSONTree.Node, of tree: JSONTree, to shape: inout Shape) throws {
        if node & 0xFFFF == 0 { try Task.checkCancellation() }
        let kind = tree.kind(node)
        shape.counts[kind, default: 0] += 1
        switch kind {
        case .string:
            // Once nothing fits, there's no need to look again.
            if shape.formats != [] {
                let text = tree.string(node) ?? ""
                let candidates = shape.formats ?? Set(formatValidators.map(\.formatName))
                shape.formats = Set(
                    formatValidators.filter { candidates.contains($0.formatName) && isPlausible(text, $0.formatName) && $0.validate(text) }.map(\.formatName))
            }
        case .number:
            let text = tree.source.bytes[tree.range(node)]
            if !shape.hasFractions, text.contains(where: { $0 == UInt8(ascii: ".") || $0 | 0x20 == UInt8(ascii: "e") }) { shape.hasFractions = true }
        case .array:
            if shape.items.isEmpty { shape.items = [Shape()] }
            for child in tree.children(node) { try add(child, of: tree, to: &shape.items[0]) }
        case .object:
            var seen = Set<String>()
            for child in tree.children(node) {
                let key = tree.key(child) ?? ""
                if seen.insert(key).inserted { shape.properties[key, default: Shape()].timesPresent += 1 }
                try add(child, of: tree, to: &shape.properties[key, default: Shape()])
            }
        case .boolean, .null: break
        }
    }

    /// The formats worth suggesting, most specific first.
    private static let formatValidators: [any FormatValidator] = ["date-time", "date", "email", "uuid", "ipv4", "uri"].compactMap { name in
        DefaultFormatValidators.all.first { $0.formatName == name }
    }

    /// Some formats accept almost anything, so they need a closer look.
    private static func isPlausible(_ text: String, _ format: String) -> Bool {
        format == "uri" ? text.contains("://") : !text.isEmpty
    }

    private func describe(_ shape: Shape) -> OrderedDictionary<String, JSONValue> {
        var schema: OrderedDictionary<String, JSONValue> = [:]
        var types: [String] = []
        for kind in JSONKind.allCases where shape.counts[kind] != nil {
            types.append(kind == .number ? (shape.hasFractions ? "number" : "integer") : String(describing: kind))
        }
        if types.count == 1 { schema["type"] = .string(types[0]) }
        if types.count > 1 { schema["type"] = .array(types.map(JSONValue.string)) }
        if detectsFormats, let format = Self.formatValidators.map(\.formatName).first(where: { shape.formats?.contains($0) == true }) {
            schema["format"] = .string(format)
        }
        if let objects = shape.counts[.object] {
            if let values = Self.mapValues(shape) {
                schema["additionalProperties"] = .object(describe(values))
            } else {
                schema["properties"] = .object(OrderedDictionary(uniqueKeysWithValues: shape.properties.map { ($0.key, .object(describe($0.value))) }))
                let required = shape.properties.filter { $0.value.timesPresent == objects }.map { JSONValue.string($0.key) }
                if requiresKeys, !required.isEmpty { schema["required"] = .array(required) }
            }
        }
        if let items = shape.items.first, !items.counts.isEmpty { schema["items"] = .object(describe(items)) }
        return schema
    }

    /// The shape shared by the values of an object used as a lookup table, whose keys are data, such
    /// as IDs. `nil` for an ordinary object.
    private static func mapValues(_ shape: Shape) -> Shape? {
        guard shape.properties.count >= 8, shape.properties.keys.allSatisfy(isIdentifier) else { return nil }
        var merged = Shape()
        for value in shape.properties.values { merge(value, into: &merged) }
        return merged
    }

    private static func isIdentifier(_ key: String) -> Bool {
        Int(key) != nil || UUID(uuidString: key) != nil || (key.count >= 16 && key.contains(where: \.isNumber) && key.allSatisfy { $0.isHexDigit })
    }

    private static func merge(_ other: Shape, into shape: inout Shape) {
        shape.counts.merge(other.counts, uniquingKeysWith: +)
        shape.hasFractions = shape.hasFractions || other.hasFractions
        if let formats = other.formats { shape.formats = shape.formats.map { $0.intersection(formats) } ?? formats }
        for (key, value) in other.properties {
            merge(value, into: &shape.properties[key, default: Shape()])
            shape.properties[key]?.timesPresent += value.timesPresent
        }
        if let items = other.items.first {
            if shape.items.isEmpty { shape.items = [Shape()] }
            merge(items, into: &shape.items[0])
        }
    }
}
