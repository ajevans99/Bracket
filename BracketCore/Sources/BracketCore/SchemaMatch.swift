import Foundation

/// How likely it is that a schema is the one for some JSON that didn't come with a schema.
public struct SchemaMatch: Sendable, Hashable, Comparable {
    /// Whether the JSON names the schema in `$schema`. Anything less is a guess.
    public var isNamed: Bool
    /// How much of the JSON's keys and the schema's are the same: from 0, for none, to 1.
    public var sharedKeys: Double

    public init(_ schema: SchemaDocument, for tree: JSONTree) {
        isNamed = Self.isNamed(schema.parts[0], by: tree)
        sharedKeys = Self.sharedKeys(schema, tree)
    }

    public static func < (one: SchemaMatch, other: SchemaMatch) -> Bool {
        one.isNamed != other.isNamed ? other.isNamed : one.sharedKeys < other.sharedKeys
    }

    private static func isNamed(_ schema: SchemaPart, by tree: JSONTree) -> Bool {
        guard let name = tree.child(JSONTree.root, key: "$schema").flatMap(tree.string) else { return false }
        if let address = URL(string: name), address.scheme != nil,
            [schema.id, schema.address].contains(where: { $0.map(SchemaLocator.key) == SchemaLocator.key(address) })
        {
            return true
        }
        // There's no folder to look in, so for a path the file's name has to do.
        let file = SchemaFinder.candidates(for: URL(filePath: "/shared"), naming: name).first(where: \.isNamed)
        return file.map { $0.id == nil && $0.url.lastPathComponent == schema.name } ?? false
    }

    private static func sharedKeys(_ schema: SchemaDocument, _ tree: JSONTree) -> Double {
        // The items of a list are alike, so the first stands for all of them.
        let isList = tree.kind(JSONTree.root) == .array
        guard let node = isList ? tree.child(JSONTree.root, at: 0) : JSONTree.root else { return 0 }
        let keys = Set(tree.children(node).compactMap(tree.key))
        guard !keys.isEmpty else { return 0 }
        let shares = schema.schemas(describing: JSONPath(isList ? [.index(0)] : [])).map { candidate in
            let properties = schema.facets(of: candidate).compactMap { schema.keyword("properties", in: $0) }
            let listed = Set(properties.flatMap { schema.tree.children($0).compactMap(schema.tree.key) })
            return Double(keys.intersection(listed).count) / Double(keys.union(listed).count)
        }
        return shares.max() ?? 0
    }
}

/// What to call JSON that didn't come from a file.
public enum SharedName {
    /// A file name for the JSON on a web page, from the page's address: `https://example.com/orders?page=2` is
    /// `orders.json`.
    public static func fileName(forPage address: String) -> String? {
        guard let url = URL(string: address) else { return nil }
        let last = url.lastPathComponent
        let name = last.isEmpty || last == "/" ? url.host(percentEncoded: false) ?? "" : last
        // The rest could mean something else in a file's name.
        let safe = String(name.map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 }.prefix(100).drop { $0 == "." })
        guard !safe.isEmpty else { return nil }
        switch (safe as NSString).pathExtension.lowercased() {
        case "json", "jsonschema", "geojson": return safe
        case "html", "htm": return (safe as NSString).deletingPathExtension + ".json"
        default: return safe + ".json"
        }
    }
}
