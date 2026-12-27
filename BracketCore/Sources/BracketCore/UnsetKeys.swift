import Foundation

/// A key that an object could have, and doesn't.
public struct UnsetKey: Sendable, Hashable {
    public var name: String
    /// The schema for its value. `nil` when all that's known is that it's required.
    public var schema: SchemaDocument.Node?
    public var isRequired: Bool
}

/// The keys that a schema has for a document's objects, and that they don't have.
public struct UnsetKeys: Sendable {
    struct List: Sendable {
        /// In the schema's order.
        var all: [UnsetKey]
        /// The first ``XRayRows/limit``, and any others that are required.
        var short: [UnsetKey]

        init(_ all: [UnsetKey]) {
            self.all = all
            var room = XRayRows.limit
            short = all.filter { key in
                if !key.isRequired { room -= 1 }
                return key.isRequired || room >= 0
            }
        }
    }

    /// The objects that lack any, in document order.
    private(set) var objects: [Int32] = []
    /// Most objects lack the same keys as others, so each list is kept once.
    private var lists: [List] = []
    /// Which of the lists each object has.
    private var places: [Int32] = []

    /// How many objects lack any.
    public var count: Int { objects.count }

    /// Those of an object, in the schema's order.
    public subscript(object: JSONTree.Node) -> [UnsetKey] {
        let index = objects.partitioningIndex { $0 >= Int32(object) }
        return index < objects.count && objects[index] == Int32(object) ? list(at: index).all : []
    }

    /// What the object at `index` in ``objects`` lacks.
    func list(at index: Int) -> List { lists[Int(places[index])] }

    /// - Parameter choices: What validating `tree` found out about which choices fit.
    /// - Throws: Only `CancellationError`.
    public init(_ tree: JSONTree, schema: SchemaDocument, choices: AppliedChoices? = nil) throws {
        var walker = SchemaNotes.Walker(schema: schema)
        var known: [[SchemaDocument.Node]: [UnsetKey]] = [:]
        var listed: [[UnsetKey]: Int32] = [:]
        var stack: [(end: JSONTree.Node, scope: ApplyingSchemas)] = []
        var node = 0
        var steps = 0
        while node < tree.count {
            steps += 1
            if steps & 0xFFF == 0 { try Task.checkCancellation() }
            while let last = stack.last, node >= last.end { stack.removeLast() }
            // What's in a value without a schema has none either.
            guard tree.kind(node).isContainer else {
                node += 1
                continue
            }
            let scope: ApplyingSchemas
            if let parent = stack.last?.scope {
                let component: JSONPath.Component = tree.key(node).map { .key($0) } ?? .index(tree.ordinal(node))
                scope = walker.step(component, from: parent, choices: choices?[node] ?? [])
            } else {
                scope = schema.expand([JSONTree.root], choices: choices?[node] ?? [])
            }
            guard !scope.possible.isEmpty else {
                node = tree.end(node)
                continue
            }
            if tree.kind(node) == .object {
                let all = known[scope.certain] ?? schema.keys(in: scope.certain)
                known[scope.certain] = all
                if !all.isEmpty {
                    let present = Set(tree.children(node).compactMap(tree.key))
                    let unset = all.filter { !present.contains($0.name) }
                    if !unset.isEmpty {
                        let place = listed[unset] ?? Int32(lists.count)
                        if place == lists.count {
                            listed[unset] = place
                            lists.append(List(unset))
                        }
                        objects.append(Int32(node))
                        places.append(place)
                    }
                }
            }
            stack.append((tree.end(node), scope))
            node += 1
        }
    }
}

extension SchemaDocument {
    /// The keys that `schemas`, which all apply to the same object, have for it. Not those it says to stop
    /// using, or doesn't allow.
    fileprivate func keys(in schemas: [Node]) -> [UnsetKey] {
        var required = Set<String>()
        for schema in schemas {
            guard let list = keyword("required", in: schema), tree.kind(list) == .array else { continue }
            required.formUnion(tree.children(list).compactMap(tree.string))
        }
        var result: [UnsetKey] = []
        var names = Set<String>()
        for schema in schemas {
            guard let properties = keyword("properties", in: schema), tree.kind(properties) == .object else { continue }
            for property in tree.children(properties) {
                guard let name = tree.key(property), !names.contains(name) else { continue }
                let isRequired = required.contains(name)
                guard isRequired || (tree.boolean(property) != false && facet("deprecated", of: property).flatMap(tree.boolean) != true) else { continue }
                names.insert(name)
                result.append(UnsetKey(name: name, schema: property, isRequired: isRequired))
            }
        }
        return result + required.subtracting(names).sorted().map { UnsetKey(name: $0, schema: nil, isRequired: true) }
    }
}

/// A tree's rows, with one more for each key that the open objects could have and don't. Those come after
/// an object's own, which is where a new key goes.
public struct XRayRows: Sendable {
    public enum Row: Sendable, Hashable {
        case value(JSONTree.Node)
        case unset(UnsetKey, in: JSONTree.Node)
        /// How many there are besides those listed.
        case more(Int, in: JSONTree.Node)
    }

    /// The most keys listed for an object, apart from required ones.
    public static let limit = 12

    /// The rows for the keys that one object lacks.
    private struct Group: Sendable, Hashable {
        var object: JSONTree.Node
        var keys: [UnsetKey]
        /// How many keys aren't listed.
        var others: Int
        /// Where these start among all the rows, and how many of those before them aren't the tree's.
        var start: Int
        var before: Int

        var count: Int { keys.count + (others > 0 ? 1 : 0) }
        var end: Int { start + count }
        /// How many rows up to the end of these aren't the tree's.
        var added: Int { before + count }
    }

    public let rows: TreeRows
    private var groups: [Group] = []

    /// - Parameters:
    ///   - unset: `nil` for the tree's rows alone.
    ///   - full: Objects to list every key for.
    public init(_ rows: TreeRows, _ unset: UnsetKeys? = nil, full: Set<JSONTree.Node> = []) {
        self.rows = rows
        // A search shows only what matches.
        guard let unset, !rows.isFiltered else { return }
        var end = 0
        func close(_ index: Int) {
            let object = Int(unset.objects[index])
            let list = unset.list(at: index)
            let keys = full.contains(object) ? list.all : list.short
            end = rows.rows.firstIndex(from: end, atLeast: Int32(rows.tree.end(object)))
            let before = groups.last?.added ?? 0
            groups.append(Group(object: object, keys: keys, others: list.all.count - keys.count, start: end + before, before: before))
        }
        // Objects that are open and lack keys, innermost last. Each comes to its end before the ones it's in.
        var open: [Int] = []
        // Both lists are in document order, and either can be most of a big document or very little of it.
        var (row, index) = (0, 0)
        while row < rows.count, index < unset.count {
            let (node, object) = (rows.rows[row], unset.objects[index])
            if node < object {
                row = rows.rows.firstIndex(from: row, atLeast: object)
            } else if node > object {
                index = unset.objects.firstIndex(from: index, atLeast: node)
            } else {
                while let last = open.last, rows.tree.end(Int(unset.objects[last])) <= Int(object) { close(open.removeLast()) }
                if rows.isExpanded(Int(object)) || !rows.isExpandable(Int(object)) { open.append(index) }
                (row, index) = (row + 1, index + 1)
            }
        }
        while let last = open.popLast() { close(last) }
    }

    public var count: Int { rows.count + (groups.last?.added ?? 0) }

    public subscript(index: Int) -> Row {
        guard let group = group(at: index), index < group.end else { return .value(rows[treeRow(at: index) ?? 0]) }
        let place = index - group.start
        return place < group.keys.count ? .unset(group.keys[place], in: group.object) : .more(group.others, in: group.object)
    }

    /// The tree's row at `index`, or `nil` if it's not one of the tree's.
    public func treeRow(at index: Int) -> Int? {
        guard let group = group(at: index) else { return index }
        return index < group.end ? nil : index - group.added
    }

    /// Where one of the tree's rows is among these.
    public func index(ofRow row: Int) -> Int {
        let next = groups.partitioningIndex { $0.start - $0.before > row }
        return next > 0 ? row + groups[next - 1].added : row
    }

    /// The last group that starts at `index` or before it.
    private func group(at index: Int) -> Group? {
        let next = groups.partitioningIndex { $0.start > index }
        return next > 0 ? groups[next - 1] : nil
    }

    /// Where the rows that aren't the tree's are.
    public var addedIndexes: IndexSet { groups.reduce(into: IndexSet()) { $0.insert(integersIn: $1.start..<$1.end) } }
}

extension [Int32] {
    /// The first place from `start` on with `value` or more, in a list that's sorted. Quickest when that's near.
    fileprivate func firstIndex(from start: Int, atLeast value: Int32) -> Int {
        var low = start
        var step = 1
        while low + step < count, self[low + step] < value {
            low += step
            step *= 2
        }
        return self[low..<Swift.min(low + step, count)].partitioningIndex { $0 >= value }
    }
}
