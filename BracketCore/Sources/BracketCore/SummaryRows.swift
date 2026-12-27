import Foundation

/// The rows of a summary that opens and closes, the way ``TreeRows`` are a tree's.
///
/// An array and its items share a row, so that opening `orders` shows the keys of an order.
public struct SummaryRows: Sendable {
    public struct Row: Sendable, Hashable {
        public var place: Int
        /// The place for its items or entries, when that has no row of its own.
        public var members: Int?
        public var depth: Int
    }

    public let summary: DocumentSummary
    public private(set) var rows: [Row] = []
    private var expanded: Set<Int> = [0]

    /// Shows the top, opening places level by level while there's room for them on one screen, because a
    /// summary is for seeing at once.
    public init(_ summary: DocumentSummary, showing rowGoal: Int = 40) {
        self.summary = summary
        guard !summary.places.isEmpty else { return }
        rows = [row(0, depth: 0)]
        var level = inside(rows[0])
        var count = 1 + level.count
        while count < rowGoal, !level.isEmpty {
            var next: [Row] = []
            for row in level {
                let more = inside(row)
                guard !more.isEmpty, count + more.count <= rowGoal else { continue }
                expanded.insert(row.place)
                count += more.count
                next += more
            }
            level = next
        }
        rebuild()
    }

    public var count: Int { rows.count }
    public subscript(index: Int) -> Row { rows[index] }

    public func isExpandable(_ row: Row) -> Bool { !inside(row).isEmpty }
    public func isExpanded(_ row: Row) -> Bool { expanded.contains(row.place) && isExpandable(row) }

    /// The row that shows a place, or `nil` if it's inside one that's closed.
    public func index(of place: Int) -> Int? { rows.firstIndex { $0.place == place || $0.members == place } }

    /// Opens or closes the row at `index`, and returns the rows that appeared or went away.
    @discardableResult
    public mutating func toggle(_ index: Int) -> Range<Int> {
        let row = rows[index]
        guard isExpandable(row) else { return index + 1..<index + 1 }
        let count = rows.count
        if expanded.remove(row.place) == nil { expanded.insert(row.place) }
        rebuild()
        return index + 1..<index + 1 + abs(rows.count - count)
    }

    public mutating func expandAll() {
        expanded = Set(summary.places.indices)
        rebuild()
    }

    public mutating func collapseAll() {
        expanded = [0]
        rebuild()
    }

    /// Opens everything around `place`, and returns its row.
    @discardableResult
    public mutating func reveal(_ place: Int) -> Int {
        if let index = index(of: place) { return index }
        var current = summary.places[place].parent
        while let place = current {
            expanded.insert(place)
            current = summary.places[place].parent
        }
        rebuild()
        return index(of: place) ?? 0
    }

    /// The same places open in the summary of a newer version of the document.
    public func carried(to new: DocumentSummary) -> SummaryRows {
        var result = SummaryRows(new, showing: 0)
        let open = Set(expanded.map(summary.steps))
        for place in new.places.indices where open.contains(new.steps(to: place)) { result.expanded.insert(place) }
        result.rebuild()
        return result
    }

    private mutating func rebuild() {
        guard !summary.places.isEmpty else { return }
        var result: [Row] = []
        var pending = [row(0, depth: 0)]
        while let row = pending.popLast() {
            result.append(row)
            if expanded.contains(row.place) { pending += inside(row).reversed() }
        }
        rows = result
    }

    private func row(_ place: Int, depth: Int) -> Row {
        let members = summary.children(of: place).filter { summary.places[$0].isMembers }
        // Items that are themselves arrays have a row, to say how long those are.
        let isShared = members.count == 1 && summary.places[members[0]].lengths == nil
        return Row(place: place, members: isShared ? members[0] : nil, depth: depth)
    }

    private func inside(_ row: Row) -> [Row] {
        summary.children(of: row.place).flatMap { $0 == row.members ? summary.children(of: $0) : [$0] }.map { self.row($0, depth: row.depth + 1) }
    }
}
