import BracketCore
import Foundation
import Observation

/// A document's summary as shown: the places that are open, and the one that's selected.
@Observable
final class SummaryModel {
    private(set) var rows: SummaryRows
    private(set) var change: RowChange?
    /// A place with a row of its own.
    private(set) var selection: Int?
    /// Bumped to scroll to the selection.
    private(set) var scrollRequests = 0
    /// Bumped with each version of the document.
    private(set) var version = 0
    /// What's unusual in each place, first the most.
    private var oddities: [Int: DocumentSummary.Oddity] = [:]
    /// Places with something unusual inside them.
    private var oddAncestors: Set<Int> = []

    init(_ summary: DocumentSummary) {
        rows = SummaryRows(summary)
        findOddities()
    }

    var summary: DocumentSummary { rows.summary }
    var selectedRow: SummaryRows.Row? { selection.flatMap(rows.index).map { rows[$0] } }

    func update(_ summary: DocumentSummary) {
        let steps = selection.map(self.summary.steps)
        rows = rows.carried(to: summary)
        change = nil
        version += 1
        selection = steps.flatMap { steps in summary.places.indices.first { summary.steps(to: $0) == steps } }
        findOddities()
    }

    private func findOddities() {
        oddities = Dictionary(summary.oddities.map { ($0.place, $0) }, uniquingKeysWith: { first, _ in first })
        oddAncestors = []
        for place in oddities.keys {
            var parent = summary.places[place].parent
            while let place = parent, oddAncestors.insert(place).inserted { parent = summary.places[place].parent }
        }
    }

    /// What's unusual about the values in a row.
    func oddity(in row: SummaryRows.Row) -> DocumentSummary.Oddity? { oddities[row.place] ?? row.members.flatMap { oddities[$0] } }

    /// Whether a row is closed with something unusual inside.
    func hidesOddity(in row: SummaryRows.Row) -> Bool { oddAncestors.contains(row.place) && !rows.isExpanded(row) }

    // MARK: Rows

    func toggle(_ index: Int) {
        guard index < rows.count else { return }
        let row = rows[index]
        let changed = rows.toggle(index)
        change = RowChange(rows: IndexSet(integersIn: changed), isInsertion: rows.isExpanded(row))
        // The selection moves out of a place that closes.
        if let selection, rows.index(of: selection) == nil { self.selection = row.place }
    }

    /// Opens or closes what's selected, or what it's in. Returns whether there was anything to.
    func setExpanded(_ isExpanded: Bool) -> Bool {
        guard var index = selection.flatMap(rows.index) else { return false }
        if !isExpanded, !rows.isExpanded(rows[index]), let parent = rows.rows[..<index].lastIndex(where: { $0.depth < rows[index].depth }) { index = parent }
        guard rows.isExpandable(rows[index]), rows.isExpanded(rows[index]) != isExpanded else { return false }
        toggle(index)
        return true
    }

    func expandAll() {
        rows.expandAll()
        change = nil
    }

    func collapseAll() {
        rows.collapseAll()
        change = nil
        if let selection, rows.index(of: selection) == nil { self.selection = 0 }
    }

    // MARK: Selection

    func select(_ place: Int) { selection = place }

    /// Shows and selects the place a value is in.
    func reveal(_ node: JSONTree.Node) {
        guard node < summary.tree.count else { return }
        rows.reveal(summary.place(of: node))
        change = nil
        selection = rows.index(of: summary.place(of: node)).map { rows[$0].place }
        scrollRequests += 1
    }

    /// Whether a value is in the place that's selected.
    func isSelected(_ node: JSONTree.Node) -> Bool {
        guard let row = selectedRow, node < summary.tree.count else { return false }
        let place = summary.place(of: node)
        return place == row.place || place == row.members
    }

    // MARK: Words

    /// What the values that are like an oddity have in common, to say that only they're showing.
    func title(of oddity: DocumentSummary.Oddity) -> String {
        switch oddity.reason {
        case .missing: String(localized: "No \(name(of: oddity.place))")
        case .extra: String(localized: "Has \(name(of: oddity.place))")
        case .kind(let kind, _): title(of: oddity.place, kind)
        case .value, .lookalike: title(of: oddity.place, like: oddity.node)
        }
    }

    func title(of place: Int, _ kind: JSONKind) -> String { String(localized: "\(name(of: place)) is \(kind.noun)") }

    func title(of place: Int, like node: JSONTree.Node) -> String {
        let (text, isTruncated) = summary.tree.source.prefix(of: summary.tree.range(node), limit: 60)
        let value = summary.tree.kind(node) == .string && !isTruncated ? "“\(summary.tree.string(node) ?? "")”" : text + (isTruncated ? "…" : "")
        return String(localized: "\(name(of: place)) is \(value)")
    }

    private func name(of place: Int) -> String { "“\(summary.places[place].name ?? summary.path(place))”" }
}

extension DocumentSummary.Oddity {
    /// It's never red or orange, which are for problems.
    static let symbolName = "questionmark.diamond"
}

extension JSONKind {
    /// Such as “a string”, for sentences.
    var noun: String {
        switch self {
        case .object: String(localized: "an object")
        case .array: String(localized: "an array")
        case .string: String(localized: "a string")
        case .number: String(localized: "a number")
        case .boolean: String(localized: "true or false")
        case .null: String(localized: "null")
        }
    }
}
