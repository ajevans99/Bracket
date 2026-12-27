import Foundation

/// What changed from one document to another, by value: the order of keys, whitespace, and how
/// numbers and strings are spelled don't count.
public struct JSONComparison: Sendable {
    public enum Kind: Sendable, Hashable { case added, removed, changed }

    public struct Change: Sendable, Identifiable {
        public var id: Int
        public var kind: Kind
        /// Where the value is: in the new document, or in the old one if it was removed.
        public var path: JSONPath
        public var before: JSONTree.Node?
        public var after: JSONTree.Node?
    }

    public var before: JSONTree
    public var after: JSONTree
    /// The changes in document order, at most ``limit``.
    public var changes: [Change] = []
    public var added = 0
    public var removed = 0
    public var changed = 0

    public static let limit = 10_000

    public var isIdentical: Bool { added + removed + changed == 0 }

    public init(before: JSONTree, after: JSONTree) throws {
        self.before = before
        self.after = after
        let beforeHashes = try before.contentHashes()
        let afterHashes = try after.contentHashes()
        var stack: [(Int?, Int?)] = [(0, 0)]
        var steps = 0
        while let pair = stack.popLast() {
            steps += 1
            if steps & 0xFFF == 0 { try Task.checkCancellation() }
            switch pair {
            case (let old?, let new?):
                if beforeHashes[old] == afterHashes[new] { continue }
                guard before.kind(old) == after.kind(new), before.kind(old).isContainer else {
                    record(.changed, before: old, after: new)
                    continue
                }
                let pairs =
                    before.kind(old) == .object
                    ? pairMembers(old, new) : pairItems(old, new, beforeHashes: beforeHashes, afterHashes: afterHashes)
                stack.append(contentsOf: pairs.reversed())
            case (let old?, nil): record(.removed, before: old, after: nil)
            case (nil, let new?): record(.added, before: nil, after: new)
            case (nil, nil): break
            }
        }
    }

    private mutating func record(_ kind: Kind, before old: Int?, after new: Int?) {
        switch kind {
        case .added: added += 1
        case .removed: removed += 1
        case .changed: changed += 1
        }
        guard changes.count < Self.limit else { return }
        let path = new.map(after.path) ?? old.map(before.path) ?? .root
        changes.append(Change(id: changes.count, kind: kind, path: path, before: old, after: new))
    }

    private func pairMembers(_ old: Int, _ new: Int) -> [(Int?, Int?)] {
        var unmatched = Dictionary(before.children(old).map { (before.key($0) ?? "", $0) }, uniquingKeysWith: { _, last in last })
        var pairs: [(Int?, Int?)] = []
        // The last of a repeated key is the one that counts.
        let current = Dictionary(after.children(new).map { (after.key($0) ?? "", $0) }, uniquingKeysWith: { _, last in last })
        var removedKeys: [(Int?, Int?)] = []
        for child in after.children(new) {
            let key = after.key(child) ?? ""
            guard current[key] == child else { continue }
            pairs.append((unmatched.removeValue(forKey: key), child))
        }
        for child in unmatched.values.sorted() { removedKeys.append((child, nil)) }
        return removedKeys + pairs
    }

    /// Keys that tell the items of an array apart, most reliable first.
    private static let identityKeys = ["id", "_id", "uuid", "guid", "key", "slug", "code", "name"]

    private func pairItems(_ old: Int, _ new: Int, beforeHashes: [UInt64], afterHashes: [UInt64]) -> [(Int?, Int?)] {
        let old = Array(before.children(old))
        let new = Array(after.children(new))
        if let pairs = pairByIdentity(old, new, beforeHashes: beforeHashes, afterHashes: afterHashes) { return pairs }

        // Items with the same content in both, in the longest run of the same order.
        var start = 0
        while start < old.count, start < new.count, beforeHashes[old[start]] == afterHashes[new[start]] { start += 1 }
        var oldEnd = old.count
        var newEnd = new.count
        while oldEnd > start, newEnd > start, beforeHashes[old[oldEnd - 1]] == afterHashes[new[newEnd - 1]] {
            oldEnd -= 1
            newEnd -= 1
        }
        var pairs: [(Int?, Int?)] = []
        func pairGap(_ oldGap: Range<Int>, _ newGap: Range<Int>) {
            for offset in 0..<max(oldGap.count, newGap.count) {
                pairs.append(
                    (offset < oldGap.count ? old[oldGap.lowerBound + offset] : nil, offset < newGap.count ? new[newGap.lowerBound + offset] : nil))
            }
        }
        var oldNext = start
        var newNext = start
        for (oldIndex, newIndex) in Self.anchors(
            old[start..<oldEnd].map { beforeHashes[$0] }, new[start..<newEnd].map { afterHashes[$0] })
        {
            pairGap(oldNext..<start + oldIndex, newNext..<start + newIndex)
            oldNext = start + oldIndex + 1
            newNext = start + newIndex + 1
        }
        pairGap(oldNext..<oldEnd, newNext..<newEnd)
        return pairs
    }

    private func pairByIdentity(_ old: [Int], _ new: [Int], beforeHashes: [UInt64], afterHashes: [UInt64]) -> [(Int?, Int?)]? {
        func identities(_ tree: JSONTree, _ nodes: [Int], _ hashes: [UInt64], _ key: String) -> [UInt64: Int]? {
            var result = [UInt64: Int](minimumCapacity: nodes.count)
            for node in nodes {
                guard let value = tree.child(node, key: key), !tree.kind(value).isContainer, tree.kind(value) != .null,
                    result.updateValue(node, forKey: hashes[value]) == nil
                else { return nil }
            }
            return result
        }
        guard !old.isEmpty, !new.isEmpty else { return nil }
        for key in Self.identityKeys where before.child(old[0], key: key) != nil && after.child(new[0], key: key) != nil {
            guard var remaining = identities(before, old, beforeHashes, key), identities(after, new, afterHashes, key) != nil else { continue }
            var pairs: [(Int?, Int?)] = []
            for node in new {
                let value = after.child(node, key: key).map { afterHashes[$0] } ?? 0
                pairs.append((remaining.removeValue(forKey: value), node))
            }
            return remaining.values.sorted().map { ($0, nil) } + pairs
        }
        return nil
    }

    /// Pairs of positions with equal hashes, increasing on both sides.
    static func anchors(_ old: [UInt64], _ new: [UInt64]) -> [(Int, Int)] {
        guard !old.isEmpty, !new.isEmpty else { return [] }
        if old.count * new.count <= 1_000_000 {
            // Longest common subsequence.
            let width = new.count + 1
            var lengths = [Int32](repeating: 0, count: (old.count + 1) * width)
            for i in old.indices.reversed() {
                for j in new.indices.reversed() {
                    lengths[i * width + j] =
                        old[i] == new[j] ? lengths[(i + 1) * width + j + 1] + 1 : max(lengths[(i + 1) * width + j], lengths[i * width + j + 1])
                }
            }
            var result: [(Int, Int)] = []
            var i = 0
            var j = 0
            while i < old.count, j < new.count {
                if old[i] == new[j] {
                    result.append((i, j))
                    i += 1
                    j += 1
                } else if lengths[(i + 1) * width + j] >= lengths[i * width + j + 1] {
                    i += 1
                } else {
                    j += 1
                }
            }
            return result
        }
        // Too big for that: the longest increasing run of items that appear once on each side.
        var positions: [UInt64: (count: Int, index: Int)] = [:]
        for (index, hash) in new.enumerated() { positions[hash] = ((positions[hash]?.count ?? 0) + 1, index) }
        var counts: [UInt64: Int] = [:]
        for hash in old { counts[hash, default: 0] += 1 }
        let candidates = old.enumerated().compactMap { index, hash -> (Int, Int)? in
            guard counts[hash] == 1, let position = positions[hash], position.count == 1 else { return nil }
            return (index, position.index)
        }
        var tails: [Int] = []
        var previous = [Int](repeating: -1, count: candidates.count)
        for (index, candidate) in candidates.enumerated() {
            let place = tails.partitioningIndex { candidates[$0].1 >= candidate.1 }
            if place > 0 { previous[index] = tails[place - 1] }
            if place == tails.count { tails.append(index) } else { tails[place] = index }
        }
        var result: [(Int, Int)] = []
        var current = tails.last ?? -1
        while current >= 0 {
            result.append(candidates[current])
            current = previous[current]
        }
        return result.reversed()
    }
}

extension JSONTree {
    /// A hash of each value's content: equal for values that mean the same, however they're
    /// written.
    func contentHashes() throws -> [UInt64] {
        var hashes = [UInt64](repeating: 0, count: count)
        // Children come after their container, so going backward has theirs ready.
        for node in records.indices.reversed() {
            if node & 0xFFFF == 0 { try Task.checkCancellation() }
            let range = self.range(node)
            let seed = FNV.seed &+ UInt64(records[node].kind.rawValue) &* 0x9e37_79b9_7f4a_7c15
            switch records[node].kind {
            case .string:
                hashes[node] =
                    records[node].hasEscapes
                    ? FNV.hash((string(node) ?? "").utf8, seed: seed) : FNV.hash(source.bytes[range.lowerBound + 1..<range.upperBound - 1], seed: seed)
            case .number: hashes[node] = Self.numberHash(source.bytes[range], seed: seed)
            case .boolean, .null: hashes[node] = FNV.hash(source.bytes[range], seed: seed)
            case .array:
                var hash = seed
                for child in children(node) { hash = FNV.mix(hash &+ hashes[child]) &* 31 }
                hashes[node] = FNV.mix(hash)
            case .object:
                // Added together, so order doesn't matter.
                var hash = seed
                for child in children(node) {
                    let key = keyRange(child) ?? 0..<2
                    let keyHash =
                        records[child].keyHasEscapes
                        ? FNV.hash((self.key(child) ?? "").utf8) : FNV.hash(source.bytes[key.lowerBound + 1..<key.upperBound - 1])
                    hash = hash &+ FNV.mix(keyHash &* 3 &+ hashes[child])
                }
                hashes[node] = FNV.mix(hash)
            }
        }
        return hashes
    }

    /// Hashes the value of a number rather than its spelling: `1`, `1.0` and `10e-1` are the same.
    static func numberHash(_ bytes: ArraySlice<UInt8>, seed: UInt64) -> UInt64 {
        var digits: [UInt8] = []
        var exponent = 0
        var isNegative = false
        var isFraction = false
        var index = bytes.startIndex
        while index < bytes.endIndex {
            let byte = bytes[index]
            if byte == UInt8(ascii: "-") {
                isNegative = true
            } else if byte == UInt8(ascii: ".") {
                isFraction = true
            } else if JSONByte.isDigit(byte) {
                if !(digits.isEmpty && byte == 0x30) { digits.append(byte) }
                if isFraction { exponent -= 1 }
            } else {
                let written = String(decoding: bytes[(index + 1)...], as: UTF8.self)
                guard let value = Int(written), value.magnitude < 1 << 40 else { return FNV.hash(bytes, seed: seed) }
                exponent += value
                break
            }
            index += 1
        }
        while digits.last == 0x30 {
            digits.removeLast()
            exponent += 1
        }
        if digits.isEmpty { return FNV.mix(seed) }
        return FNV.mix(FNV.hash(digits, seed: seed) &+ UInt64(bitPattern: Int64(exponent)) &* 0x9e37_79b9 &+ (isNegative ? 1 : 0))
    }
}
