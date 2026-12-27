import BracketCore
import Foundation
import Observation

/// A schema's outline as shown: the lines that are open, and the one that's selected.
@Observable
final class SchemaOutlineModel {
    struct Line: Identifiable {
        var item: SchemaOutlineItem
        var summary: SchemaSummary
        var depth: Int
        var isExpandable: Bool
        var id: String { item.id }
    }

    /// Where a line is in the text's structure.
    private struct Place: Hashable {
        var file: URL
        var path: JSONPath

        init(_ node: JSONTree.Node, in schema: SchemaDocument) {
            file = schema.parts[schema.place(of: node).part].address
            path = schema.tree.path(node)
        }
    }

    private(set) var schema: SchemaDocument
    private(set) var lines: [Line] = []
    private(set) var expanded: Set<String> = [""]
    var selection: String?
    /// Bumped to scroll to the selection.
    private(set) var scrollRequests = 0

    init(_ schema: SchemaDocument) {
        self.schema = schema
        rebuild()
    }

    var selectedLine: Line? { selection.flatMap { id in lines.first { $0.id == id } } }

    /// The schema was edited or changed on disk. Lines are known by where they are in the text's
    /// structure, so most stay open.
    func update(_ schema: SchemaDocument) {
        let selected = selectedLine.map { Place($0.item.node, in: self.schema) }
        let openPlaces = Set(lines.filter { expanded.contains($0.id) }.map { Place($0.item.node, in: self.schema) })
        self.schema = schema
        expanded = [""]
        rebuild()
        // Opens level by level, because lines appear as their containers open.
        for _ in 0..<16 {
            let more = lines.filter { $0.isExpandable && !expanded.contains($0.id) && openPlaces.contains(Place($0.item.node, in: schema)) }
            guard !more.isEmpty else { break }
            expanded.formUnion(more.map(\.id))
            rebuild()
        }
        selection = selected.flatMap { selected in lines.first { Place($0.item.node, in: schema) == selected }?.id }
    }

    func toggle(_ id: String) {
        if expanded.remove(id) == nil { expanded.insert(id) }
        rebuild()
    }

    func setExpanded(_ id: String, _ isExpanded: Bool) {
        guard expanded.contains(id) != isExpanded else { return }
        toggle(id)
    }

    /// Opens every line once. A schema inside itself stays closed.
    func expandAll() {
        for _ in 0..<12 {
            let shown = Set(lines.filter { expanded.contains($0.id) }.map(\.item.node))
            let more = lines.filter { $0.isExpandable && !expanded.contains($0.id) && !shown.contains($0.item.node) && lines.count < 5_000 }
            guard !more.isEmpty else { return }
            expanded.formUnion(more.map(\.id))
            rebuild()
        }
    }

    func collapseAll() {
        expanded = [""]
        rebuild()
    }

    /// Shows and selects the line for a place in the schema.
    func reveal(_ node: JSONTree.Node) {
        let path = schema.outlinePath(to: node)
        expanded.formUnion(path.dropLast().map(\.id))
        rebuild()
        selection = path.last?.id
        scrollRequests += 1
    }

    private func rebuild() {
        var result: [Line] = []
        func add(_ item: SchemaOutlineItem, depth: Int) {
            let children = schema.outlineChildren(of: item)
            let summary = item.role == .definitionGroup ? .empty : schema.summary(of: item.node)
            result.append(Line(item: item, summary: summary, depth: depth, isExpandable: !children.isEmpty))
            guard expanded.contains(item.id), depth < 64 else { return }
            for child in children { add(child, depth: depth + 1) }
        }
        add(schema.outlineRoot, depth: 0)
        lines = result
    }
}
