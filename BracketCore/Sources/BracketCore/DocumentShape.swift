import Foundation

/// The places in a document, with the items of each array taken together: `orders[].total` stands
/// for the total of every order. There are few of them however big the document is, which makes
/// them good things to jump to.
public struct DocumentPlace: Sendable, Hashable, Identifiable {
    /// Such as `orders[].total`.
    public var path: String
    /// The key, or `[]` for the items of an array.
    public var name: String
    /// The first value there.
    public var node: JSONTree.Node
    public var kind: JSONKind
    public var count: Int

    public var id: String { path }
}

extension JSONTree {
    /// The document's places in the order they first appear, at most `limit`.
    public func places(limit: Int = 5_000) throws -> [DocumentPlace] {
        var places: [DocumentPlace] = []
        var known: [Int: [String: Int]] = [:]
        /// The place of each open container, outermost first.
        var stack: [(end: Int, place: Int)] = []
        for node in records.indices {
            if node & 0xFFFF == 0 { try Task.checkCancellation() }
            while let last = stack.last, last.end <= node { stack.removeLast() }
            let parent = stack.last?.place ?? -1
            let kind = kind(node)
            guard node > 0 else {
                if kind.isContainer { stack.append((end(node), -1)) }
                continue
            }
            // Inside a place that was left out, so everything here is too.
            if parent == Int.min {
                if kind.isContainer { stack.append((end(node), Int.min)) }
                continue
            }
            let key = key(node)
            let name = key ?? "[]"
            let place: Int
            if let existing = known[parent]?[name] {
                place = existing
                places[place].count += 1
            } else if places.count < limit {
                place = places.count
                known[parent, default: [:]][name] = place
                let base = parent >= 0 ? places[parent].path : ""
                let expression = key.map { JSONPath([.key($0)]).expression } ?? "[]"
                let path = base.isEmpty ? expression : base + (expression.hasPrefix("[") ? "" : ".") + expression
                places.append(DocumentPlace(path: path, name: name, node: node, kind: kind, count: 1))
            } else {
                place = Int.min
            }
            if kind.isContainer { stack.append((end(node), place)) }
        }
        return places
    }
}
