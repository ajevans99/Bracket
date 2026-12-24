import Foundation

/// The rows of a collapsible tree: the values whose containers are all open, in document order.
///
/// Only node numbers are kept, so opening an array of a million items costs a few megabytes, and
/// finding a value's row is a binary search. Rows' contents are read when they're drawn.
public struct TreeRows: Sendable {
    public let tree: JSONTree
    public private(set) var rows: [Int32]
    private var expanded: Set<Int32>
    /// While searching, the values that match and the containers that lead to them.
    private var filter: [Int32]?
    /// What was open before searching.
    private var unfilteredExpanded: Set<Int32>?

    /// Shows the top of the tree, opening containers level by level while there's room for them.
    public init(tree: JSONTree, showing rowGoal: Int = 60) {
        self.tree = tree
        rows = [0]
        expanded = []
        guard tree.kind(JSONTree.root).isContainer, tree.childCount(JSONTree.root) > 0 else { return }
        expanded = [0]
        var count = 1 + tree.childCount(JSONTree.root)
        var level = Array(tree.children(JSONTree.root).prefix(rowGoal))
        while count < rowGoal, !level.isEmpty {
            var next: [Int] = []
            for node in level where tree.kind(node).isContainer && tree.childCount(node) > 0 {
                guard count + tree.childCount(node) <= rowGoal else { continue }
                expanded.insert(Int32(node))
                count += tree.childCount(node)
                next.append(contentsOf: tree.children(node))
            }
            level = next
        }
        rows = [0] + visible(in: 0)
    }

    public var count: Int { rows.count }
    public subscript(row: Int) -> JSONTree.Node { Int(rows[row]) }
    public var isFiltered: Bool { filter != nil }

    public func isExpandable(_ node: JSONTree.Node) -> Bool { tree.kind(node).isContainer && tree.childCount(node) > 0 }
    public func isExpanded(_ node: JSONTree.Node) -> Bool { expanded.contains(Int32(node)) }

    /// The row showing `node`, or `nil` if it's inside a closed container.
    public func row(of node: JSONTree.Node) -> Int? {
        let row = rows.partitioningIndex { $0 >= Int32(node) }
        return row < rows.count && rows[row] == Int32(node) ? row : nil
    }

    /// Opens or closes the container at `row`, and returns the rows that appeared or went away.
    @discardableResult
    public mutating func toggle(row: Int) -> Range<Int> {
        let node = self[row]
        guard isExpandable(node) else { return row + 1..<row + 1 }
        if expanded.contains(Int32(node)) {
            expanded.remove(Int32(node))
            let end = rows.partitioningIndex { $0 >= Int32(tree.end(node)) }
            rows.removeSubrange(row + 1..<end)
            return row + 1..<end
        }
        expanded.insert(Int32(node))
        let inserted = visible(in: node)
        rows.insert(contentsOf: inserted, at: row + 1)
        return row + 1..<row + 1 + inserted.count
    }

    /// Opens `node` and everything in it.
    public mutating func expandAll(_ node: JSONTree.Node = JSONTree.root) {
        for inner in node..<tree.end(node) where isExpandable(inner) { expanded.insert(Int32(inner)) }
        rebuild()
    }

    /// Closes everything in `node`, and `node` too unless it's the root.
    public mutating func collapseAll(_ node: JSONTree.Node = JSONTree.root) {
        expanded = expanded.filter { !(node..<tree.end(node)).contains(Int($0)) }
        if node == JSONTree.root, isExpandable(node) { expanded.insert(0) }
        rebuild()
    }

    /// Opens every container around `node`, and returns its row.
    @discardableResult
    public mutating func reveal(_ node: JSONTree.Node) -> Int {
        if let row = row(of: node) { return row }
        var current = node
        while let parent = tree.parent(current) {
            expanded.insert(Int32(parent))
            current = parent
        }
        rebuild()
        if row(of: node) == nil {
            // The search hid it.
            let opened = expanded
            setFilter(nil)
            expanded.formUnion(opened)
            rebuild()
        }
        return row(of: node) ?? 0
    }

    /// Shows only `matches` and the containers that lead to them, all open. `nil` shows everything.
    public mutating func setFilter(_ matches: [JSONTree.Node]?) {
        guard let matches else {
            filter = nil
            if let unfilteredExpanded { expanded = unfilteredExpanded }
            unfilteredExpanded = nil
            rebuild()
            return
        }
        if unfilteredExpanded == nil { unfilteredExpanded = expanded }
        expanded = []
        var shown = Set<Int32>(minimumCapacity: matches.count * 2)
        for match in matches {
            shown.insert(Int32(match))
            var current = match
            while let parent = tree.parent(current), shown.insert(Int32(parent)).inserted || !expanded.contains(Int32(parent)) {
                expanded.insert(Int32(parent))
                current = parent
            }
        }
        filter = shown.sorted()
        rebuild()
    }

    /// The same containers open in a newer version of the document, found by key or index.
    public func carried(to newTree: JSONTree) -> TreeRows {
        var result = TreeRows(tree: newTree, showing: 0)
        let expanded = unfilteredExpanded ?? expanded
        result.expanded = []
        var stack: [(old: Int, new: Int)] = [(0, 0)]
        while let (old, new) = stack.popLast() {
            guard expanded.contains(Int32(old)), result.isExpandable(new) else { continue }
            result.expanded.insert(Int32(new))
            let inner = tree.children(old).filter { expanded.contains(Int32($0)) }
            guard !inner.isEmpty else { continue }
            if newTree.kind(new) == .array {
                let ordinals = Dictionary(uniqueKeysWithValues: inner.map { (tree.ordinal($0), $0) })
                for child in newTree.children(new) {
                    if let match = ordinals[newTree.ordinal(child)] { stack.append((match, child)) }
                }
            } else {
                let keys = Dictionary(inner.map { (tree.key($0) ?? "", $0) }, uniquingKeysWith: { _, last in last })
                for child in newTree.children(new) where newTree.kind(child).isContainer {
                    if let match = keys[newTree.key(child) ?? ""] { stack.append((match, child)) }
                }
            }
        }
        if result.isExpandable(0), expanded.isEmpty { result.expanded = [0] }
        result.rebuild()
        return result
    }

    private mutating func rebuild() {
        rows = [0]
        if expanded.contains(0) { rows += visible(in: 0) }
    }

    /// The rows inside an open container.
    private func visible(in node: JSONTree.Node) -> [Int32] {
        var result: [Int32] = []
        let end = tree.end(node)
        if let filter {
            var index = filter.partitioningIndex { $0 > Int32(node) }
            // A match with nothing matching inside it shows everything in it when it's opened.
            if index < filter.count, filter[index] < Int32(end) {
                while index < filter.count, filter[index] < Int32(end) {
                    let current = Int(filter[index])
                    result.append(Int32(current))
                    if isExpandable(current), !expanded.contains(Int32(current)) {
                        let past = Int32(tree.end(current))
                        index = filter.partitioningIndex { $0 >= past }
                    } else if isExpandable(current), !(index + 1 < filter.count && filter[index + 1] < Int32(tree.end(current))) {
                        result.append(contentsOf: unfiltered(in: current))
                        index += 1
                    } else {
                        index += 1
                    }
                }
                return result
            }
        }
        return unfiltered(in: node)
    }

    private func unfiltered(in node: JSONTree.Node) -> [Int32] {
        var result: [Int32] = []
        result.reserveCapacity(tree.childCount(node))
        var current = node + 1
        let end = tree.end(node)
        while current < end {
            result.append(Int32(current))
            current = tree.kind(current).isContainer && !expanded.contains(Int32(current)) ? tree.end(current) : current + 1
        }
        return result
    }
}

extension RandomAccessCollection where Index == Int {
    /// The first index whose element satisfies `predicate`, in a collection where every element
    /// after it does too.
    func partitioningIndex(where predicate: (Element) -> Bool) -> Int {
        var low = startIndex
        var high = endIndex
        while low < high {
            let middle = low + (high - low) / 2
            if predicate(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
