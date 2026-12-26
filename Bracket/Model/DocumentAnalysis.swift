import BracketCore
import Foundation

/// Everything learned from a document's text, worked out off the main actor.
nonisolated struct DocumentAnalysis: Sendable {
    var source: SourceText
    /// `nil` when the text isn't JSON.
    var tree: JSONTree?
    var error: JSONSyntaxError?
    /// The tree's rows, with the containers that were open before still open.
    var rows: TreeRows?
    /// The document as a schema, if it's one.
    var schema: SchemaDocument?
    /// Where the value that was selected is now.
    var selection: JSONTree.Node?
    var longestLine = 0
    var isBlank = false

    /// What a new analysis carries over from the one before.
    struct Previous: Sendable {
        var rows: TreeRows?
        var selection: JSONTree.Node?
    }

    @concurrent
    static func make(
        _ source: SourceText, fileName: String?, treatsAsSchema: Bool? = nil, previous: Previous = Previous()
    ) async throws -> DocumentAnalysis {
        var analysis = DocumentAnalysis(source: source)
        analysis.longestLine = source.longestLine
        do {
            let tree = try JSONTree.parse(source)
            analysis.tree = tree
            analysis.rows = previous.rows.map { $0.carried(to: tree) } ?? TreeRows(tree: tree)
            if let selection = previous.selection, let old = previous.rows?.tree, selection < old.count {
                analysis.selection = tree.nearestNode(atTokens: old.path(selection).components.map(\.token))
            }
            if treatsAsSchema ?? SchemaDocument.looksLikeSchema(tree, fileName: fileName) {
                analysis.schema = SchemaDocument(tree: tree)
            }
        } catch let error as JSONSyntaxError {
            // An empty document isn't a mistake.
            analysis.isBlank = source.isBlank
            analysis.error = analysis.isBlank ? nil : error
        }
        try Task.checkCancellation()
        return analysis
    }

    @concurrent
    static func make(
        _ text: String, fileName: String?, treatsAsSchema: Bool?, previous: Previous
    ) async throws -> DocumentAnalysis {
        try await make(SourceText(text), fileName: fileName, treatsAsSchema: treatsAsSchema, previous: previous)
    }
}

/// Something to fix: text that isn't JSON, a repeated key, or a value a schema doesn't allow.
nonisolated struct Issue: Identifiable, Hashable, Sendable {
    enum Severity: Sendable { case error, warning }

    var id: Int
    var severity: Severity
    var message: String
    /// Where it is, such as `items[1].quantity` or “Line 4”.
    var place: String
    /// The bytes to mark in the text.
    var range: Range<Int>
    var node: JSONTree.Node?
    var problem: Problem?
    /// How to fix a mistake in the JSON itself.
    var fix: Fix?
}
