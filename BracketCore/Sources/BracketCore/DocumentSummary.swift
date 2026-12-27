import Foundation

/// A document with the items of each array laid on top of each other, like a long exposure: what the
/// values in the same place have in common, and how they differ.
///
/// `orders[].total` is one place, however many orders there are, so even a big document has few. They're
/// in document order, and a place is followed by everything in it, the way values are in a ``JSONTree``.
public struct DocumentSummary: Sendable {
    public typealias Node = JSONTree.Node

    /// How to get from a container to the values in a place.
    public enum Step: Sendable, Hashable {
        case key(String)
        /// Every item of an array.
        case item
        /// Every value of an object that's a lookup table, whose keys are data, such as IDs.
        case entry
    }

    public struct Place: Sendable {
        /// `nil` for the top level.
        public internal(set) var step: Step?
        public internal(set) var parent: Int?
        /// The place after everything in this one.
        public internal(set) var end: Int
        /// The first value here.
        public internal(set) var first: Node
        public internal(set) var count: Int
        /// For a key, how many objects could have it, and how many do.
        public internal(set) var holders: Int
        public internal(set) var present: Int
        /// The kinds of value here, most common first.
        public internal(set) var kinds: [KindCount]
        /// The fewest and most items in the arrays here, or entries in the lookup tables.
        public internal(set) var lengths: ClosedRange<Int>?
        /// Whether the objects here are lookup tables.
        public internal(set) var isTable: Bool
        /// What there is to say about the plain values here, if there are any.
        public internal(set) var values: Values?

        public var isAlwaysPresent: Bool { present == holders }
        /// Its key, unless it's for items or entries.
        public var name: String? { if case .key(let name)? = step { name } else { nil } }
        /// Whether it's for the items of an array, or the entries of a lookup table.
        public var isMembers: Bool { step == .item || step == .entry }

        public func count(_ kind: JSONKind) -> Int { kinds.first { $0.kind == kind }?.count ?? 0 }
    }

    public struct KindCount: Sendable, Hashable {
        public var kind: JSONKind
        public var count: Int
        public var first: Node
    }

    /// Text, numbers, and other values that aren't containers.
    public struct Values: Sendable {
        public internal(set) var count: Int
        /// How many are different. No more than ``distinctLimit`` are counted.
        public internal(set) var distinct: Int
        /// The most common, at most ``commonLimit``.
        public internal(set) var common: [Common]
        /// A few from all over the document, to draw on top of each other.
        public internal(set) var samples: [Node]
        /// How they're spread out, when most are numbers or all are dates.
        public internal(set) var spread: Spread?

        /// Whether there are too many different ones to have counted them all.
        public var isDistinctCapped: Bool { distinct >= distinctLimit }
        public var isConstant: Bool { distinct == 1 }
    }

    public struct Common: Sendable, Hashable {
        public var node: Node
        public var count: Int
    }

    public struct Spread: Sendable, Hashable {
        /// Whether ``low`` and ``high`` are seconds since 1970.
        public var isDate: Bool
        public var low: Double
        public var high: Double
        public var lowNode: Node
        public var highNode: Node
        /// Half are lower than this. An estimate when there are thousands.
        public var median: Double
        /// How many values are in each of a number of equal steps, compared to the fullest: 0 to 1.
        public var bars: [Double]
    }

    public static let distinctLimit = 10_000
    public static let commonLimit = 12
    static let sampleLimit = 12

    public let tree: JSONTree
    public let places: [Place]
    /// Values that aren't like nearly all the others in the same place, the rarest first.
    public let oddities: [Oddity]
    /// Whether every value is in a place. A document with more places than the limit has some left out.
    public let isComplete: Bool

    /// - Throws: Only `CancellationError`.
    public init(_ tree: JSONTree, limit: Int = 5_000) throws {
        // Which objects are lookup tables shows only once they've been looked at. Finding one can reveal
        // more inside, so it's done again until there are no new ones.
        var tables = Set<[Step]>()
        var survey = DocumentSurvey(tree, tables: tables, limit: limit)
        try survey.run()
        for _ in 0..<4 {
            let found = survey.tables
            guard !found.isSubset(of: tables) else { break }
            tables.formUnion(found)
            survey = DocumentSurvey(tree, tables: tables, limit: limit)
            try survey.run()
        }
        self.tree = tree
        isComplete = survey.isComplete
        (places, oddities) = survey.finish()
    }

    // MARK: Moving around

    public func children(of place: Int) -> [Int] {
        var result: [Int] = []
        var current = place + 1
        while current < places[place].end {
            result.append(current)
            current = places[current].end
        }
        return result
    }

    public func steps(to place: Int) -> [Step] {
        var steps: [Step] = []
        var current: Int? = place
        while let place = current {
            if let step = places[place].step { steps.append(step) }
            current = places[place].parent
        }
        return steps.reversed()
    }

    /// Such as `orders[].total`, or `packages.*.version` when the keys are data. Empty for the top.
    public func path(_ place: Int) -> String {
        steps(to: place).reduce(into: "") { path, step in
            switch step {
            case .item: path += "[]"
            case .entry: path += path.isEmpty ? "*" : ".*"
            case .key(let key):
                let expression = JSONPath([.key(key)]).expression
                path += (path.isEmpty || expression.hasPrefix("[") ? "" : ".") + expression
            }
        }
    }

    /// The place a value is in, or the nearest one around it.
    public func place(of node: Node) -> Int {
        var ancestors = [node]
        while let parent = tree.parent(ancestors[ancestors.count - 1]) { ancestors.append(parent) }
        var place = 0
        for node in ancestors.reversed().dropFirst() {
            let key = tree.key(node)
            let next = children(of: place).first { child in
                switch places[child].step {
                case .item?: key == nil
                case .entry?: key != nil
                case .key(let name)?: name == key
                case nil: false
                }
            }
            guard let next else { return place }
            place = next
        }
        return place
    }

    // MARK: Finding values

    /// What to look for in a document. It goes by where values are and what they are, so it can be used
    /// again after the document changes.
    public struct Filter: Sendable, Hashable {
        enum Condition: Sendable, Hashable {
            case any, absent
            case kind(JSONKind)
            case content(UInt64)
        }

        var steps: [Step]
        var condition: Condition
    }

    /// Everything in a place.
    public func filter(_ place: Int) -> Filter { Filter(steps: steps(to: place), condition: .any) }
    public func filter(_ place: Int, kind: JSONKind) -> Filter { Filter(steps: steps(to: place), condition: .kind(kind)) }
    /// Values the same as `node`, however they're written.
    public func filter(_ place: Int, like node: Node) -> Filter { Filter(steps: steps(to: place), condition: .content(tree.plainValue(node).hash)) }
    /// Objects without the key.
    public func filter(lacking place: Int) -> Filter { Filter(steps: steps(to: place), condition: .absent) }
}

extension JSONTree {
    /// The items that have what `filter` looks for in them, in document order. Where there aren't any
    /// items, the values themselves.
    ///
    /// - Throws: Only `CancellationError`.
    public func items(matching filter: DocumentSummary.Filter) throws -> [Node] {
        var steps = filter.steps
        var key: String?
        if filter.condition == .absent {
            guard case .key(let name)? = steps.popLast() else { return [] }
            key = name
        }
        var nodes = [Self.root]
        for step in steps {
            try Task.checkCancellation()
            nodes =
                switch step {
                case .key(let name): members(of: nodes, named: Array(name.utf8))
                case .item: nodes.filter { kind($0) == .array }.flatMap { Array(children($0)) }
                case .entry: nodes.filter { kind($0) == .object }.flatMap { Array(children($0)) }
                }
        }
        try Task.checkCancellation()
        nodes = nodes.filter { node in
            switch filter.condition {
            case .any: true
            case .absent: kind(node) == .object && key.map { child(node, key: $0) == nil } == true
            case .kind(let wanted): kind(node) == wanted
            case .content(let hash): !kind(node).isContainer && plainValue(node).hash == hash
            }
        }
        // An item with the same key twice is still one.
        return nodes.reduce(into: []) { items, node in
            let item = item(around: node, steps: steps)
            if items.last != item { items.append(item) }
        }
    }

    /// The values with a key in `objects`, all of them where it's repeated.
    private func members(of objects: [Node], named name: [UInt8]) -> [Node] {
        var found: [Node] = []
        for object in objects where kind(object) == .object {
            for child in children(object) where hasKey(child, name) { found.append(child) }
        }
        return found
    }

    /// The innermost item or entry that a value is in, given how to get to the value from the top.
    func item(around node: Node, steps: [DocumentSummary.Step]) -> Node {
        guard let last = steps.lastIndex(where: { $0 == .item || $0 == .entry }) else { return node }
        return steps[(last + 1)...].reduce(node) { node, _ in parent(node) ?? node }
    }

    /// The content of a value that isn't a container: a hash that's equal for values that mean the same,
    /// and what a number is.
    func plainValue(_ node: Node) -> (hash: UInt64, number: Double?) {
        source.bytes.withUnsafeBufferPointer { plainValue(node, in: $0) }
    }

    func plainValue(_ node: Node, in bytes: UnsafeBufferPointer<UInt8>) -> (hash: UInt64, number: Double?) {
        let record = records[node]
        let range = Int(record.start)..<Int(record.end)
        switch record.kind {
        case .number:
            if let decimal = JSONDecimal(bytes, range) { return (FNV.mix(decimal.hash &+ 1), decimal.value) }
            return (Self.numberHash(source.bytes[range], seed: FNV.seed), Double(source.string(in: range)))
        case .string where record.hasEscapes: return (FNV.hash((string(node) ?? "").utf8), nil)
        case .string: return (FNV.hash(UnsafeBufferPointer(rebasing: bytes[range.lowerBound + 1..<range.upperBound - 1])), nil)
        // Only `true`, `false` and `null` start with these.
        default: return (UInt64(bytes[range.lowerBound]), nil)
        }
    }
}

/// A number read from its digits, without making text of it first.
struct JSONDecimal {
    /// The same for numbers that are equal, however they're written.
    var hash: UInt64
    var value: Double

    private static let powers: [Double] = (0...22).map { pow(10, Double($0)) }

    /// `nil` if there are too many digits to hold.
    init?(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) {
        var mantissa: UInt64 = 0
        var digits = 0
        // Zeros that count only if another digit follows.
        var zeros = 0
        var exponent = 0
        var isFraction = false
        var index = range.lowerBound
        let isNegative = bytes[index] == UInt8(ascii: "-")
        if isNegative { index += 1 }
        while index < range.upperBound {
            let byte = bytes[index]
            index += 1
            if JSONByte.isDigit(byte) {
                if isFraction { exponent -= 1 }
                if byte == UInt8(ascii: "0") {
                    if digits > 0 { zeros += 1 }
                    continue
                }
                digits += zeros + 1
                guard digits <= 19 else { return nil }
                while zeros > 0 {
                    mantissa *= 10
                    zeros -= 1
                }
                mantissa = mantissa * 10 + UInt64(byte - UInt8(ascii: "0"))
            } else if byte == UInt8(ascii: ".") {
                isFraction = true
            } else {
                guard let written = Int(String(decoding: bytes[index..<range.upperBound], as: UTF8.self)), written.magnitude < 10_000 else { return nil }
                exponent += written
                break
            }
        }
        exponent += zeros
        guard mantissa > 0 else {
            (hash, value) = (0, 0)
            return
        }
        hash = FNV.mix(mantissa) &+ UInt64(bitPattern: Int64(exponent)) &* 0x9e37_79b9 &+ (isNegative ? 1 : 0)
        // Exact when both parts are.
        if mantissa < 1 << 53, abs(exponent) <= 22 {
            value = exponent < 0 ? Double(mantissa) / Self.powers[-exponent] : Double(mantissa) * Self.powers[exponent]
            if isNegative { value.negate() }
        } else {
            value = Double(String(decoding: bytes[range], as: UTF8.self)) ?? 0
        }
    }
}
