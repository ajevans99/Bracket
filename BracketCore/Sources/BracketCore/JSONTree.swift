import Foundation

public enum JSONKind: UInt8, Sendable, Hashable, CaseIterable {
    case object, array, string, number, boolean, null

    public var isContainer: Bool { self == .object || self == .array }
}

/// Every value of a JSON document and where it is in the text.
///
/// Values are records in one flat array in document order, so a tree of millions is a single
/// allocation and finding the value at an offset is a binary search. A value is known by its
/// position in that array: the root is 0, and a container is followed by everything in it.
public struct JSONTree: Sendable {
    public typealias Node = Int
    public static let root: Node = 0

    struct Record: Sendable {
        /// The value's first byte, and the byte after its last.
        var start: UInt32
        var end: UInt32
        /// The opening quote of the value's key, or ``none``.
        var keyStart: UInt32
        /// The node after everything in this one.
        var next: UInt32
        var parent: UInt32
        var childCount: UInt32
        /// The value's place among its siblings.
        var ordinal: UInt32
        var kind: JSONKind
        /// Whether the string, or the key, contains escapes.
        var hasEscapes: Bool
        var keyHasEscapes: Bool

        static let none = UInt32.max
    }

    public let source: SourceText
    let records: [Record]
    /// Values whose key appeared earlier in the same object, at most ``duplicateLimit``.
    public let duplicateKeys: [Node]
    /// How deeply the document nests. A lone scalar has a depth of 0.
    public let depth: Int

    static let duplicateLimit = 1_000

    init(source: SourceText, records: [Record], duplicateKeys: [Node], depth: Int) {
        self.source = source
        self.records = records
        self.duplicateKeys = duplicateKeys
        self.depth = depth
    }

    /// The number of values, containers included.
    public var count: Int { records.count }

    public func kind(_ node: Node) -> JSONKind { records[node].kind }
    public func childCount(_ node: Node) -> Int { Int(records[node].childCount) }
    /// The node after `node` and everything in it.
    public func end(_ node: Node) -> Node { Int(records[node].next) }
    public func parent(_ node: Node) -> Node? { node == Self.root || records[node].parent == Record.none ? nil : Int(records[node].parent) }
    public func ordinal(_ node: Node) -> Int { Int(records[node].ordinal) }

    public func depth(_ node: Node) -> Int {
        var depth = 0
        var current = node
        while let parent = parent(current) {
            depth += 1
            current = parent
        }
        return depth
    }

    /// The bytes of a value.
    public func range(_ node: Node) -> Range<Int> { Int(records[node].start)..<Int(records[node].end) }

    /// The bytes of a value's key with its quotes, or `nil` for the root and array items.
    public func keyRange(_ node: Node) -> Range<Int>? {
        let start = records[node].keyStart
        guard start != Record.none else { return nil }
        var index = Int(start) + 1
        while source.bytes[index] != JSONByte.quote { index += source.bytes[index] == JSONByte.backslash ? 2 : 1 }
        return Int(start)..<index + 1
    }

    /// The bytes of a value with its key, if it has one.
    public func memberRange(_ node: Node) -> Range<Int> {
        let record = records[node]
        return Int(record.keyStart == Record.none ? record.start : record.keyStart)..<Int(record.end)
    }

    public func key(_ node: Node) -> String? {
        guard let range = keyRange(node) else { return nil }
        let contents = range.lowerBound + 1..<range.upperBound - 1
        return records[node].keyHasEscapes ? JSONText.unescaped(source.bytes[contents]) : source.string(in: contents)
    }

    /// The text of a string value, with escapes resolved.
    public func string(_ node: Node) -> String? {
        guard records[node].kind == .string else { return nil }
        let range = self.range(node)
        let contents = range.lowerBound + 1..<range.upperBound - 1
        return records[node].hasEscapes ? JSONText.unescaped(source.bytes[contents]) : source.string(in: contents)
    }

    /// The value as it's written in the document.
    public func text(_ node: Node) -> String { source.string(in: range(node)) }

    /// The value of a boolean.
    public func boolean(_ node: Node) -> Bool? {
        records[node].kind == .boolean ? source.bytes[range(node).lowerBound] == UInt8(ascii: "t") : nil
    }

    /// The integer a number is, if it's written as one and fits.
    public func integer(_ node: Node) -> Int? { records[node].kind == .number ? Int(text(node)) : nil }

    // MARK: Moving around

    public struct Children: Sequence, IteratorProtocol {
        let records: [Record]
        var current: Int
        let end: Int

        public mutating func next() -> Node? {
            guard current < end else { return nil }
            defer { current = Int(records[current].next) }
            return current
        }
    }

    public func children(_ node: Node) -> Children { Children(records: records, current: node + 1, end: end(node)) }

    /// The last member with `key`, which is the one that counts when a key repeats.
    public func child(_ node: Node, key: String) -> Node? {
        guard kind(node) == .object else { return nil }
        let wanted = Array(key.utf8)
        var found: Node?
        for child in children(node) where hasKey(child, wanted, key) { found = child }
        return found
    }

    private func hasKey(_ node: Node, _ utf8: [UInt8], _ key: String) -> Bool {
        let record = records[node]
        if record.keyHasEscapes { return self.key(node).map { $0.utf8.elementsEqual(utf8) } ?? false }
        let start = Int(record.keyStart) + 1
        guard start + utf8.count < source.count, source.bytes[start + utf8.count] == JSONByte.quote else { return false }
        for index in utf8.indices where source.bytes[start + index] != utf8[index] { return false }
        return true
    }

    public func child(_ node: Node, at index: Int) -> Node? {
        guard kind(node) == .array, index >= 0, index < childCount(node) else { return nil }
        return children(node).dropFirst(index).first { _ in true }
    }

    public func child(_ node: Node, token: String) -> Node? {
        switch kind(node) {
        case .object: child(node, key: token)
        case .array: Int(token).flatMap { String($0) == token ? child(node, at: $0) : nil }
        default: nil
        }
    }

    public func path(_ node: Node) -> JSONPath {
        var components: [JSONPath.Component] = []
        var current = node
        while let parent = parent(current) {
            components.append(key(current).map { .key($0) } ?? .index(ordinal(current)))
            current = parent
        }
        return JSONPath(components.reversed())
    }

    public func node(at path: JSONPath) -> Node? { node(atTokens: path.components.map(\.token)) }

    public func node(atPointer pointer: some StringProtocol) -> Node? { node(atTokens: JSONPath.tokens(ofPointer: pointer)) }

    public func node(atTokens tokens: [String]) -> Node? {
        var node = Self.root
        guard count > 0 else { return nil }
        for token in tokens {
            guard let child = child(node, token: token) else { return nil }
            node = child
        }
        return node
    }

    /// The nearest value on the way to `tokens` that exists, for a path that may have changed.
    public func nearestNode(atTokens tokens: [String]) -> Node {
        var node = Self.root
        for token in tokens {
            guard let child = child(node, token: token) else { break }
            node = child
        }
        return node
    }

    /// The innermost value whose text or key contains `offset`.
    public func node(containing offset: Int) -> Node {
        // Members start in document order, so the last one starting at or before the offset is the
        // value or follows it, and one of its ancestors contains the offset.
        var low = 0
        var high = count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if memberRange(middle).lowerBound <= offset { low = middle } else { high = middle - 1 }
        }
        var node = low
        while memberRange(node).upperBound < offset, let parent = parent(node) { node = parent }
        return node
    }

    /// What to point at to say which schema this is: its key, or its title if it has none, as when it's a whole
    /// file.
    public func nameRange(_ node: Node) -> Range<Int> {
        keyRange(node) ?? child(node, key: "title").map(range) ?? markedRange(node)
    }

    /// The part of a value to point at when something is wrong with it: a scalar itself, but for a
    /// container only its key or opening bracket, rather than everything in it.
    public func markedRange(_ node: Node) -> Range<Int> {
        guard kind(node).isContainer else { return range(node) }
        return keyRange(node) ?? range(node).lowerBound..<range(node).lowerBound + 1
    }
}

extension JSONTree {
    /// This document followed by others, as one tree with several roots.
    ///
    /// Values and places in this one stay what they were. The others come after it, each value `offset` later
    /// than in its own tree.
    func joined(with others: [JSONTree]) -> (tree: JSONTree, offsets: [Node]) {
        guard !others.isEmpty else { return (self, []) }
        var bytes = source.bytes
        var records = records
        bytes.reserveCapacity(others.reduce(bytes.count) { $0 + $1.source.count + 1 })
        records.reserveCapacity(others.reduce(records.count) { $0 + $1.count })
        var offsets: [Node] = []
        for other in others {
            bytes.append(0x0A)
            let (start, first) = (UInt32(bytes.count), UInt32(records.count))
            offsets.append(records.count)
            bytes.append(contentsOf: other.source.bytes)
            for (node, record) in other.records.enumerated() {
                var record = record
                record.start += start
                record.end += start
                if record.keyStart != Record.none { record.keyStart += start }
                record.next += first
                record.parent = node == Self.root ? Record.none : record.parent + first
                records.append(record)
            }
        }
        let depth = others.reduce(depth) { max($0, $1.depth) }
        return (JSONTree(source: SourceText(utf8: bytes), records: records, duplicateKeys: duplicateKeys, depth: depth), offsets)
    }
}
