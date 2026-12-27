import Foundation

/// Walks a document once, adding each value to the tally for its place.
struct DocumentSurvey {
    typealias Node = JSONTree.Node
    typealias Step = DocumentSummary.Step

    /// What's been seen in one place.
    final class Tally {
        let step: Step?
        let steps: [Step]
        let parent: Int
        /// The key's bytes, to compare without making text of each one.
        let key: [UInt8]
        let first: Node
        var count = 0
        var kinds = [Int](repeating: 0, count: JSONKind.allCases.count)
        var firstOfKind = [Node](repeating: 0, count: JSONKind.allCases.count)

        // As a key: how many objects have it, the last that did, and one that doesn't.
        var present = 0
        var lastHolder = 0
        var gap: Node?

        // As a container. Objects are numbered from 1.
        var objects = 0
        var entries = 0
        var object: Node = 0
        var previousObject: Node = 0
        var fewest = Int.max
        var most = 0
        var isTable: Bool
        /// Whether an object too big to list was looked at, to say if it's a lookup table.
        var isJudged = false
        var keys: [String: Int] = [:]
        /// The keys' places, each after the key that came before it.
        var order: [Int] = []
        var items: Int?
        var entry: Int?

        // As plain values. There's nothing to say about nulls but how many there are.
        var plain = 0
        var values: [UInt64: DocumentSummary.Common] = [:]
        var isFull = false
        var samples: [Int32] = []
        var stride = 1
        var numbers = 0
        var low = Double.infinity
        var high = -Double.infinity
        var lowNode: Node = 0
        var highNode: Node = 0
        /// Whether all the text so far looks like a date. Those sort as text.
        var areDates = true
        var earliest: Node = 0
        var latest: Node = 0

        init(_ step: Step?, steps: [Step], parent: Int, first: Node, isTable: Bool) {
            self.step = step
            self.steps = steps
            self.parent = parent
            self.first = first
            self.isTable = isTable
            key = if case .key(let name)? = step { Array(name.utf8) } else { [] }
        }

        func count(_ kind: JSONKind) -> Int { kinds[Int(kind.rawValue)] }
    }

    private struct Frame {
        var end: Node
        var place: Int
        var isArray: Bool
        /// Which of its container's objects this is.
        var number = 0
        /// Where in the container's order the next key probably is.
        var cursor = 0
        /// The place of the last key.
        var last: Int?
    }

    /// The most values to keep from a place, to work out how they're spread.
    private static let sampleCapacity = 2_048
    /// An object with this many keys is looked at before they're all listed.
    private static let bigObject = 256

    let tree: JSONTree
    let limit: Int
    private let knownTables: Set<[Step]>
    private(set) var tallies: [Tally] = []
    private(set) var isComplete = true

    init(_ tree: JSONTree, tables: Set<[Step]>, limit: Int) {
        self.tree = tree
        self.limit = max(limit, 1)
        knownTables = tables
    }

    mutating func run() throws {
        try tree.source.bytes.withUnsafeBufferPointer { try walk($0) }
    }

    private mutating func walk(_ bytes: UnsafeBufferPointer<UInt8>) throws {
        guard tree.count > 0 else { return }
        tallies = [Tally(nil, steps: [], parent: -1, first: JSONTree.root, isTable: knownTables.contains([]))]
        tallies[0].present = 1
        var stack: [Frame] = []
        var node = 0
        var steps = 0
        while node < tree.count {
            steps += 1
            if steps & 0xFFFF == 0 { try Task.checkCancellation() }
            while let frame = stack.last, frame.end <= node { stack.removeLast() }
            var place = 0
            if !stack.isEmpty {
                guard let found = self.place(of: node, in: &stack[stack.count - 1]) else {
                    isComplete = false
                    node = tree.end(node)
                    continue
                }
                place = found
            }
            let kind = tree.kind(node)
            let tally = tallies[place]
            tally.count += 1
            if tally.kinds[Int(kind.rawValue)] == 0 { tally.firstOfKind[Int(kind.rawValue)] = node }
            tally.kinds[Int(kind.rawValue)] += 1
            switch kind {
            case .object:
                tally.objects += 1
                tally.previousObject = tally.object
                tally.object = node
                let size = tree.childCount(node)
                tally.entries += size
                if size >= Self.bigObject, !tally.isTable, !tally.isJudged {
                    tally.isJudged = true
                    tally.isTable = isBigTable(node)
                }
                if tally.isTable {
                    tally.fewest = min(tally.fewest, size)
                    tally.most = max(tally.most, size)
                }
                stack.append(Frame(end: tree.end(node), place: place, isArray: false, number: tally.objects))
            case .array:
                tally.fewest = min(tally.fewest, tree.childCount(node))
                tally.most = max(tally.most, tree.childCount(node))
                stack.append(Frame(end: tree.end(node), place: place, isArray: true))
            case .null: break
            case .string, .number, .boolean: add(node, kind, to: tally, bytes)
            }
            node += 1
        }
    }

    /// The place of a value in the container that's open, or `nil` if there are too many places already.
    private mutating func place(of node: Node, in frame: inout Frame) -> Int? {
        let container = tallies[frame.place]
        if frame.isArray || container.isTable {
            if let known = frame.isArray ? container.items : container.entry { return known }
            guard let new = add(frame.isArray ? .item : .entry, to: frame.place, first: node) else { return nil }
            if frame.isArray { container.items = new } else { container.entry = new }
            return new
        }
        var place: Int
        // Objects in the same place nearly always list their keys in the same order.
        if frame.cursor < container.order.count, tree.hasKey(node, tallies[container.order[frame.cursor]].key) {
            place = container.order[frame.cursor]
            frame.cursor += 1
        } else {
            let key = tree.key(node) ?? ""
            if let known = container.keys[key] {
                place = known
                if let ahead = container.order[min(frame.cursor, container.order.count)...].prefix(8).firstIndex(of: known) { frame.cursor = ahead + 1 }
            } else {
                guard let new = add(.key(key), to: frame.place, first: node) else { return nil }
                place = new
                container.keys[key] = new
                let index = frame.last.flatMap(container.order.firstIndex).map { $0 + 1 } ?? 0
                container.order.insert(new, at: index)
                frame.cursor = index + 1
            }
        }
        frame.last = place
        let tally = tallies[place]
        // A repeated key counts once.
        if tally.lastHolder != frame.number {
            tally.present += 1
            if tally.gap == nil, tally.lastHolder < frame.number - 1 { tally.gap = container.previousObject }
            tally.lastHolder = frame.number
        }
        return place
    }

    private mutating func add(_ step: Step, to parent: Int, first: Node) -> Int? {
        guard tallies.count < limit else { return nil }
        let steps = tallies[parent].steps + [step]
        tallies.append(Tally(step, steps: steps, parent: parent, first: first, isTable: knownTables.contains(steps)))
        return tallies.count - 1
    }

    private func add(_ node: Node, _ kind: JSONKind, to tally: Tally, _ bytes: UnsafeBufferPointer<UInt8>) {
        let (hash, number) = tree.plainValue(node, in: bytes)
        if !tally.isFull {
            tally.values[hash, default: .init(node: node, count: 0)].count += 1
            tally.isFull = tally.values.count >= DocumentSummary.distinctLimit
        } else if let index = tally.values.index(forKey: hash) {
            tally.values.values[index].count += 1
        }
        if tally.plain & (tally.stride - 1) == 0 {
            tally.samples.append(Int32(node))
            if tally.samples.count == Self.sampleCapacity {
                // Every other one, so they stay evenly spaced.
                tally.samples = Swift.stride(from: 0, to: Self.sampleCapacity, by: 2).map { tally.samples[$0] }
                tally.stride *= 2
            }
        }
        tally.plain += 1
        if let number, number.isFinite {
            tally.numbers += 1
            if number < tally.low { (tally.low, tally.lowNode) = (number, node) }
            if number > tally.high { (tally.high, tally.highNode) = (number, node) }
        } else if kind == .string, tally.areDates {
            let range = tree.range(node)
            guard Self.looksLikeDate(bytes, range) else {
                tally.areDates = false
                return
            }
            if tally.count(.string) == 1 || Self.isLess(bytes, range, tree.range(tally.earliest)) { tally.earliest = node }
            if tally.count(.string) == 1 || Self.isLess(bytes, tree.range(tally.latest), range) { tally.latest = node }
        }
    }

    private static func looksLikeDate(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> Bool {
        guard (12...37).contains(range.count) else { return false }
        let start = range.lowerBound + 1
        return bytes[start + 4] == UInt8(ascii: "-") && bytes[start + 7] == UInt8(ascii: "-") && JSONByte.isDigit(bytes[start])
            && JSONByte.isDigit(bytes[start + 9])
    }

    private static func isLess(_ bytes: UnsafeBufferPointer<UInt8>, _ first: Range<Int>, _ second: Range<Int>) -> Bool {
        UnsafeBufferPointer(rebasing: bytes[first]).lexicographicallyPrecedes(UnsafeBufferPointer(rebasing: bytes[second]))
    }

    // MARK: Lookup tables

    /// The places whose objects are lookup tables, now that all of them have been seen.
    var tables: Set<[Step]> {
        var found = Set<[Step]>()
        for tally in tallies where tally.isTable || isTable(tally) { found.insert(tally.steps) }
        return found
    }

    /// Whether an object's keys are data, such as IDs or file names, rather than the names of its parts.
    private func isTable(_ tally: Tally) -> Bool {
        guard tally.order.count >= 24, tally.objects > 0 else { return false }
        if tally.objects >= 4 {
            // Mostly keys that few of the objects have. Those of records are mostly ones that many have, even
            // when some of them are optional.
            let rare = tally.order.lazy.map { tallies[$0].present }.filter { $0 * 5 < tally.objects }.reduce(0, +)
            return rare * 2 > tally.entries
        }
        guard tally.objects == 1 else { return false }
        return Self.isTable(tally.order.map { (Self.usualKind(tallies[$0]), Set(tallies[$0].keys.keys)) })
    }

    private static func usualKind(_ tally: Tally) -> JSONKind {
        JSONKind.allCases.max { tally.count($0) < tally.count($1) } ?? .null
    }

    /// Decides early for a big object, because listing all its keys would take a lot of memory.
    private func isBigTable(_ node: Node) -> Bool {
        let sample = Array(tree.children(node).prefix(200))
        // The next object in the same array having the same keys makes them records.
        if let parent = tree.parent(node), tree.end(node) < tree.end(parent), tree.kind(tree.end(node)) == .object {
            let next = Set(tree.children(tree.end(node)).prefix(1_000).compactMap(tree.key))
            if sample.count(where: { next.contains(tree.key($0) ?? "") }) * 2 >= sample.count { return false }
        }
        return Self.isTable(
            sample.map { child in (tree.kind(child), tree.kind(child) == .object ? Set(tree.children(child).prefix(64).compactMap(tree.key)) : []) })
    }

    /// Whether values are alike enough for their keys to be data: objects that share most of their keys, or
    /// many of the same kind.
    private static func isTable(_ values: [(kind: JSONKind, keys: Set<String>)]) -> Bool {
        let filled = values.filter { $0.kind != .null }
        guard let kind = JSONKind.allCases.max(by: { a, b in filled.count { $0.kind == a } < filled.count { $0.kind == b } }), !filled.isEmpty else {
            return false
        }
        let alike = filled.filter { $0.kind == kind }
        guard alike.count * 10 >= filled.count * 9 else { return false }
        guard kind == .object else { return values.count >= 50 }
        var uses: [String: Int] = [:]
        for value in alike { for key in value.keys { uses[key, default: 0] += 1 } }
        let total = uses.values.reduce(0, +)
        let shared = uses.values.filter { $0 * 5 >= alike.count }.reduce(0, +)
        return shared * 10 >= total * 6
    }

    // MARK: Results

    /// The places in document order, and what's unusual in them.
    func finish() -> ([DocumentSummary.Place], [DocumentSummary.Oddity]) {
        var places: [DocumentSummary.Place] = []
        /// Where each tally went.
        var indexes = [Int](repeating: 0, count: tallies.count)
        // Not recursive, because the threads that tasks run on have small stacks.
        var pending: [(tally: Int, parent: Int?)] = tallies.isEmpty ? [] : [(0, nil)]
        while let (index, parent) = pending.popLast() {
            let tally = tallies[index]
            let place = places.count
            indexes[index] = place
            places.append(summarize(tally, parent: parent))
            for child in (tally.order + [tally.items, tally.entry].compactMap(\.self)).reversed() { pending.append((child, place)) }
        }
        for place in places.indices.reversed() {
            places[place].end = max(places[place].end, place + 1)
            if let parent = places[place].parent { places[parent].end = max(places[parent].end, places[place].end) }
        }
        return (places, oddities(indexes))
    }

    private func summarize(_ tally: Tally, parent: Int?) -> DocumentSummary.Place {
        let isMember = tally.step == .item || tally.step == .entry || tally.step == nil
        var kinds: [DocumentSummary.KindCount] = []
        for kind in JSONKind.allCases where tally.count(kind) > 0 {
            kinds.append(.init(kind: kind, count: tally.count(kind), first: tally.firstOfKind[Int(kind.rawValue)]))
        }
        kinds.sort { ($1.count, $0.first) < ($0.count, $1.first) }
        return DocumentSummary.Place(
            step: tally.step, parent: parent, end: 0, first: tally.first, count: tally.count,
            holders: isMember ? tally.count : tallies[tally.parent].objects, present: isMember ? tally.count : tally.present, kinds: kinds,
            lengths: tally.fewest <= tally.most ? tally.fewest...tally.most : nil, isTable: tally.isTable, values: tally.plain > 0 ? values(tally) : nil)
    }

    private func values(_ tally: Tally) -> DocumentSummary.Values {
        // The first, the last, and evenly between them.
        let count = min(tally.samples.count, DocumentSummary.sampleLimit)
        let samples = (0..<count).map { Int(tally.samples[$0 * (tally.samples.count - 1) / max(count - 1, 1)]) }
        return DocumentSummary.Values(
            count: tally.plain, distinct: tally.values.count, common: Self.mostCommon(tally.values.values), samples: samples, spread: spread(tally))
    }

    private static func mostCommon(_ values: some Sequence<DocumentSummary.Common>) -> [DocumentSummary.Common] {
        func isBefore(_ first: DocumentSummary.Common, _ second: DocumentSummary.Common) -> Bool {
            first.count != second.count ? first.count > second.count : first.node < second.node
        }
        var result: [DocumentSummary.Common] = []
        for value in values {
            if result.count == DocumentSummary.commonLimit {
                guard isBefore(value, result[result.count - 1]) else { continue }
                result.removeLast()
            }
            result.insert(value, at: result.partitioningIndex { isBefore(value, $0) })
        }
        return result
    }

    /// Whether a key, such as `id` or `customerId`, says that its numbers only tell things apart.
    private static func namesID(_ step: Step?) -> Bool {
        guard case .key(let key)? = step else { return false }
        return key.lowercased() == "id" || ["_id", "-id", "Id", "ID"].contains(where: key.hasSuffix)
    }

    private func spread(_ tally: Tally) -> DocumentSummary.Spread? {
        func date(_ node: Node) -> Double? {
            guard case .date(let date, _)? = tree.recognized(node) else { return nil }
            return date.timeIntervalSince1970
        }
        let kind: JSONKind
        if tally.numbers * 2 > tally.plain, !Self.namesID(tally.step) {
            kind = .number
        } else if tally.count(.string) == tally.plain, tally.areDates {
            kind = .string
        } else {
            return nil
        }
        let (lowNode, highNode) = kind == .number ? (tally.lowNode, tally.highNode) : (tally.earliest, tally.latest)
        // A number's key can say that it's a time.
        let dates = (low: date(lowNode), high: date(highNode))
        let isDate = dates.low != nil && dates.high != nil
        guard isDate || kind == .number else { return nil }
        let (low, high) = isDate ? (dates.low ?? 0, dates.high ?? 0) : (tally.low, tally.high)
        guard low < high else { return nil }
        let sampled = tally.samples.compactMap { sample -> Double? in
            let node = Int(sample)
            guard tree.kind(node) == kind else { return nil }
            return isDate ? date(node) : tree.plainValue(node).number.flatMap { $0.isFinite ? $0 : nil }
        }
        guard !sampled.isEmpty else { return nil }
        let sorted = sampled.sorted()
        // One for each whole number when there are few.
        let isWhole = !isDate && high - low < 24 && sampled.allSatisfy { $0 == $0.rounded() }
        let steps = isWhole ? Int(high - low) + 1 : 24
        var counts = [Int](repeating: 0, count: steps)
        for value in sampled {
            // Halved, because the biggest numbers are too far apart to measure.
            let share = isWhole ? value - low : (value / 2 - low / 2) / (high / 2 - low / 2) * Double(steps)
            counts[min(max(Int(share), 0), steps - 1)] += 1
        }
        // The samples can miss the lowest and highest.
        counts[0] = max(counts[0], 1)
        counts[steps - 1] = max(counts[steps - 1], 1)
        let fullest = Double(counts.max() ?? 1)
        return DocumentSummary.Spread(
            isDate: isDate, low: low, high: high, lowNode: lowNode, highNode: highNode, median: sorted[sorted.count / 2],
            bars: counts.map { Double($0) / fullest })
    }
}
