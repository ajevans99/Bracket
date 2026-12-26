import Foundation
import JSONSchema

/// Draft 2020-12's own schemas, which describe schemas. swift-json-schema includes them.
///
/// There are eight, in files that refer to each other. ``document`` is all of them as one: the first, with
/// the rest among its `$defs`. Each keeps its `$id`, so their references still lead to each other.
public enum StandardSchema {
    /// The schema for schemas.
    public static let document: SchemaDocument? = {
        guard let main = trees["schema"] else { return nil }
        let others = trees.filter { $0.key != "schema" }.sorted { $0.key < $1.key }
        let definitions = others.map { "\(JSONText.quoted($0.key)): \($0.value.source.string)" }.joined(separator: ",\n")
        let edit = main.appending("{\(definitions)}", key: "$defs", to: JSONTree.root)
        return (try? JSONTree.parse(main.source.replacing(edit.range, with: edit.replacement))).map(SchemaDocument.init)
    }()

    /// The file a rule is in.
    static func tree(for location: URL?) -> JSONTree? { location.flatMap { trees[$0.lastPathComponent] } }

    private static let trees: [String: JSONTree] = {
        let urls = Bundle.jsonSchemaResources.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? []
        return Dictionary(
            urls.compactMap { url in
                (try? Data(contentsOf: url)).flatMap { try? JSONTree.parse(SourceText(utf8: [UInt8]($0))) }
                    .map { (url.deletingPathExtension().lastPathComponent, $0) }
            }, uniquingKeysWith: { first, _ in first })
    }()
}
