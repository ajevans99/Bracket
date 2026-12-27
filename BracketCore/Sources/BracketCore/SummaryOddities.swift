import Foundation

extension DocumentSummary {
    /// Something that's true of nearly every value in a place, and not of this one.
    public struct Oddity: Sendable, Identifiable, Hashable {
        public enum Reason: Sendable, Hashable {
            /// It has no such key, and nearly all the others do.
            case missing
            /// It has a key that hardly any of the others have.
            case extra
            case kind(JSONKind, usually: JSONKind)
            /// It isn't the same as this one, and nearly all the others are.
            case value(usually: Node)
            /// It's text a letter away from this, which is much more common.
            case lookalike(Node)
        }

        public var id: Int
        public var reason: Reason
        public var place: Int
        /// The first that's like this. For a missing key, an object without it.
        public var node: Node
        /// How many are like this, how many are the way that's usual, and how many there are.
        public var count: Int
        public var usual: Int
        public var total: Int
        /// How many more keys are unusual in the same items.
        public var others = 0
    }

    /// The most that are listed.
    public static let oddityLimit = 100

    /// Whether so few are worth pointing out: 1 of 16, 2 of 100, or 25 of 10,000.
    static func isRare(_ count: Int, of total: Int) -> Bool { count > 0 && Double(count) <= Double(total).squareRoot() / 4 }

    /// What finds the values that are like `oddity`.
    public func filter(_ oddity: Oddity) -> Filter {
        switch oddity.reason {
        case .missing: filter(lacking: oddity.place)
        case .extra: filter(oddity.place)
        case .kind(let kind, _): filter(oddity.place, kind: kind)
        case .value, .lookalike: filter(oddity.place, like: oddity.node)
        }
    }

    /// What's unusual, in a sentence or two.
    public func message(_ oddity: Oddity) -> String {
        let more =
            oddity.others == 1 ? " One more key is unusual there." : oddity.others > 1 ? " \(oddity.others.formatted()) more keys are unusual there." : ""
        return sentence(oddity) + more
    }

    private func sentence(_ oddity: Oddity) -> String {
        let name = name(of: oddity.place)
        let isOne = oddity.count == 1
        let some = "\(oddity.count.formatted()) of \(oddity.total.formatted())"
        // Whether the rest are all alike.
        let isOnly = oddity.count + oddity.usual == oddity.total
        let usual = oddity.usual.formatted()
        let shown = "\(name) is \(shown(oddity))\(isOne ? "" : " in \(some)")."
        switch oddity.reason {
        case .missing: return isOne ? "No \(name). The other \(usual) have it." : "\(some) have no \(name)."
        case .extra: return isOne ? "Has \(name), and the other \(usual) don’t." : "\(some) have \(name)."
        case .kind(_, let kind):
            let rest = !isOnly ? "\(usual) of \(oddity.total.formatted())" : isOne ? "The other \(usual)" : "The rest"
            return "\(shown) \(rest) are \(Self.plural(kind))."
        case .value(let node):
            let rest = !isOnly ? "\(usual) of \(oddity.total.formatted())" : isOne ? "the other \(usual)" : "the rest"
            return "\(shown) It’s \(ProblemTranslator.inline(tree, node)) in \(rest)."
        case .lookalike(let node): return "\(shown) It’s \(ProblemTranslator.inline(tree, node)) in \(usual)."
        }
    }

    private func shown(_ oddity: Oddity) -> String {
        // Among nulls, what the value is says more than its kind.
        if case .kind(let kind, let usual) = oddity.reason, usual != .null || oddity.count > 1 || kind.isContainer {
            return ProblemTranslator.noun(String(describing: kind))
        }
        return ProblemTranslator.inline(tree, oddity.node)
    }

    /// What to call a place in a sentence.
    private func name(of place: Int) -> String {
        if let name = places[place].name { return "“\(name)”" }
        guard let parent = places[place].parent, let name = places[parent].name else { return "An item" }
        return "An item in “\(name)”"
    }

    private static func plural(_ kind: JSONKind) -> String {
        switch kind {
        case .boolean: "true or false"
        case .null: "null"
        default: "\(kind)s"
        }
    }
}

extension DocumentSurvey {
    /// - Parameter indexes: The place each tally became.
    func oddities(_ indexes: [Int]) -> [DocumentSummary.Oddity] {
        var found: [DocumentSummary.Oddity] = []
        func add(_ reason: DocumentSummary.Oddity.Reason, _ tally: Int, _ node: Node, _ count: Int, usual: Int, of total: Int) {
            found.append(.init(id: tally, reason: reason, place: indexes[tally], node: node, count: count, usual: usual, total: total))
        }
        for (index, tally) in tallies.enumerated() {
            addKinds(of: tally) { add($0, index, $1, $2, usual: $3, of: tally.count) }
            addValues(of: tally) { add($0, index, $1, $2, usual: $3, of: tally.count) }
            // Where many keys are rare, that's how the objects are.
            let rare = tally.order.filter { DocumentSummary.isRare(tallies[$0].present, of: tally.objects) }
            for key in tally.order {
                let child = tallies[key]
                let missing = tally.objects - child.present
                if DocumentSummary.isRare(missing, of: tally.objects) {
                    add(.missing, key, child.gap ?? tally.object, missing, usual: child.present, of: tally.objects)
                } else if rare.count <= 8, DocumentSummary.isRare(child.present, of: tally.objects) {
                    add(.extra, key, child.first, child.present, usual: missing, of: tally.objects)
                }
            }
        }
        // Likely typing mistakes are surest, and then what's rarest.
        func rank(_ oddity: DocumentSummary.Oddity) -> (Int, Double, Node) {
            let isLookalike = if case .lookalike = oddity.reason { true } else { false }
            return (isLookalike ? 0 : 1, Double(oddity.count) / Double(oddity.total), oddity.node)
        }
        found.sort { rank($0) < rank($1) }
        // Keys that are unusual in the same items are one thing to look at.
        struct Items: Hashable {
            var first: Node
            var count: Int
        }
        var known: [Items: Int] = [:]
        var result: [DocumentSummary.Oddity] = []
        for var oddity in found {
            let steps = tallies[oddity.id].steps
            let items = Items(first: tree.item(around: oddity.node, steps: oddity.reason == .missing ? steps.dropLast() : steps), count: oddity.count)
            if let index = known[items] {
                result[index].others += 1
            } else {
                known[items] = result.count
                oddity.id = result.count
                result.append(oddity)
            }
        }
        return Array(result.prefix(DocumentSummary.oddityLimit))
    }

    private func addKinds(of tally: Tally, _ add: (DocumentSummary.Oddity.Reason, Node, Int, _ usual: Int) -> Void) {
        let usual = JSONKind.allCases.max { tally.count($0) < tally.count($1) } ?? .null
        guard tally.count(usual) * 10 >= tally.count * 9 else { return }
        for kind in JSONKind.allCases where kind != usual && DocumentSummary.isRare(tally.count(kind), of: tally.count) {
            add(.kind(kind, usually: usual), tally.firstOfKind[Int(kind.rawValue)], tally.count(kind), tally.count(usual))
        }
    }

    private func addValues(of tally: Tally, _ add: (DocumentSummary.Oddity.Reason, Node, Int, _ usual: Int) -> Void) {
        guard !tally.isFull, tally.values.count > 1, let usual = tally.values.values.max(by: { ($0.count, $1.node) < ($1.count, $0.node) }) else { return }
        // Nearly always the same.
        if DocumentSummary.isRare(tally.plain - usual.count, of: tally.plain) {
            for value in tally.values.values where value.node != usual.node && tree.kind(value.node) == tree.kind(usual.node) {
                add(lookalike(value, usual) ? .lookalike(usual.node) : .value(usually: usual.node), value.node, value.count, usual.count)
            }
        } else if tally.values.count <= max(12, Int(Double(tally.plain).squareRoot())), tally.count(.string) == tally.plain {
            // One of a few, such as a status, and spelled a little differently from another.
            for value in tally.values.values where value.count <= 2 {
                guard let match = tally.values.values.filter({ lookalike(value, $0) }).max(by: { $0.count < $1.count }) else { continue }
                add(.lookalike(match.node), value.node, value.count, match.count)
            }
        }
    }

    /// Whether text is probably a mistake for text that's more common.
    private func lookalike(_ value: DocumentSummary.Common, _ common: DocumentSummary.Common) -> Bool {
        guard common.count >= 4 * value.count, tree.range(value.node).count < 100, tree.range(common.node).count < 100,
            let value = tree.string(value.node), let common = tree.string(common.node)
        else { return false }
        return Self.isLookalike(value, common)
    }

    /// Whether two texts differ only in case, spaces, or one letter that's wrong, missing, extra or swapped.
    static func isLookalike(_ first: String, _ second: String) -> Bool {
        guard first != second else { return false }
        func plain(_ text: String) -> [Character] { Array(text.trimmingCharacters(in: .whitespaces).lowercased()) }
        let (first, second) = (plain(first), plain(second))
        if first == second { return true }
        // In short words one letter can make a different one, and text with digits is often an ID or a version.
        guard min(first.count, second.count) >= 5, abs(first.count - second.count) <= 1, !(first + second).contains(where: \.isNumber) else { return false }
        let start = zip(first, second).prefix { $0 == $1 }.count
        let end = zip(first.dropFirst(start).reversed(), second.dropFirst(start).reversed()).prefix { $0 == $1 }.count
        let changed = (Array(first[start..<first.count - end]), Array(second[start..<second.count - end]))
        return max(changed.0.count, changed.1.count) <= 1 || (changed.0.count == 2 && changed.0 == changed.1.reversed())
    }
}
