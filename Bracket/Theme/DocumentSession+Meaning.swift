import BracketCore
import Foundation

/// What the schema says about a document's values that isn't a mistake, and which rules highlight them.
extension DocumentSession {
    /// Identifies the attached schema, for the rules that go with it: the ID it gives itself, or else
    /// its file.
    var schemaKey: String? {
        guard let attached else { return nil }
        if let tree = attached.document?.tree, let id = tree.child(JSONTree.root, key: "$id").flatMap(tree.string), !id.isEmpty { return id }
        return (attached.url ?? fileURL)?.stableFilePath
    }

    /// What a list of rules for the schema is called.
    var schemaTitle: String? { attached.map { $0.document?.title ?? $0.name } }

    /// The schema's own rules come first, because they're more particular.
    var highlightRules: [HighlightRule] {
        let rules = Appearance.shared.rules
        return (schemaKey.flatMap { rules.schemas[$0]?.rules } ?? []) + rules.everywhere
    }

    @concurrent
    nonisolated static func notes(_ tree: JSONTree, _ schema: SchemaDocument, _ choices: AppliedChoices?) async -> (SchemaNotes, [EditorNote])? {
        guard let notes = try? SchemaNotes(tree, schema: schema, choices: choices) else { return nil }
        let places = notes.nodes.map { node, notes in
            EditorNote(location: tree.source.utf16Offset(ofByte: tree.memberRange(node).lowerBound), notes: notes)
        }
        return Task.isCancelled ? nil : (notes, places)
    }

    /// Takes on the document, which is a theme's file, as the theme.
    func useAsTheme() {
        do {
            let theme = try ColorTheme(json: fileContents().text.string)
            Appearance.shared.install(theme)
            notify(String(localized: "Now using “\(Appearance.shared.theme.name)”."))
        } catch {
            notify(error.localizedDescription)
        }
    }

    var isTheme: Bool { tree.map(ColorTheme.isTheme) ?? false }
}
