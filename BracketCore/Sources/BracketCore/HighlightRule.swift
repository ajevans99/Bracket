import Foundation

/// Something to make stand out, or fade, wherever it turns up in JSON.
public struct HighlightRule: Hashable, Sendable, Codable, Identifiable {
    public enum Condition: String, Sendable, Codable, CaseIterable {
        case anything, equals, contains, greaterThan, lessThan, isEmpty, isNull, differsFromDefault

        /// Whether ``HighlightRule/value`` has a part in it.
        public var takesValue: Bool { [.equals, .contains, .greaterThan, .lessThan].contains(self) }
    }

    public enum Effect: String, Sendable, Codable, CaseIterable {
        case red, orange, yellow, green, teal, blue, purple, pink, bold, dim
    }

    public var id: UUID
    public var isEnabled: Bool
    /// Keys to look at, separated by commas. `*` stands for any text, and nothing for every value.
    public var keys: String
    public var condition: Condition
    /// For ``Condition/equals``, any of the values between commas.
    public var value: String
    public var effect: Effect

    public init(keys: String = "", _ condition: Condition = .anything, _ value: String = "", effect: Effect, isEnabled: Bool = true) {
        id = UUID()
        self.isEnabled = isEnabled
        self.keys = keys
        self.condition = condition
        self.value = value
        self.effect = effect
    }

    /// Sets of rules to start from.
    public enum Starter: String, CaseIterable, Sendable {
        case logs, responses, configuration, translations

        /// New each time, so a set can be added twice.
        public var rules: [HighlightRule] {
            switch self {
            case .logs:
                let keys = "level, severity, Level, Severity, levelname, log.level"
                return [
                    HighlightRule(keys: keys, .equals, "error, err, fatal, critical, emergency, alert", effect: .red),
                    HighlightRule(keys: keys, .equals, "warn, warning", effect: .orange),
                    HighlightRule(keys: keys, .equals, "info, notice", effect: .blue),
                    HighlightRule(keys: keys, .equals, "debug, trace, verbose", effect: .dim),
                ]
            case .responses: return [HighlightRule(keys: "id, *_id, *Id, *ID", effect: .teal), HighlightRule(.isNull, effect: .dim)]
            case .configuration: return [HighlightRule(.differsFromDefault, effect: .yellow)]
            case .translations: return [HighlightRule(.isEmpty, effect: .pink), HighlightRule(.contains, "TODO", effect: .yellow)]
            }
        }
    }
}

extension HighlightRule {
    fileprivate init(_ condition: Condition, _ value: String = "", effect: Effect) { self.init(keys: "", condition, value, effect: effect) }
}

/// Rules made ready to use. The first that fits a value decides how it looks.
public struct HighlightMatcher: Sendable, Hashable {
    private struct Prepared: Sendable, Hashable {
        var keys: [Pattern]
        var condition: HighlightRule.Condition
        var values: [String]
        var number: Double?
        var effect: HighlightRule.Effect
    }

    /// Text with `*` in it, split there.
    private struct Pattern: Sendable, Hashable {
        var pieces: [Substring]

        init(_ text: String) { pieces = text.split(separator: "*", omittingEmptySubsequences: false) }

        func matches(_ text: String) -> Bool {
            guard pieces.count > 1 else { return pieces[0] == text }
            guard text.hasPrefix(pieces[0]) else { return false }
            var rest = text.dropFirst(pieces[0].count)
            for piece in pieces[1..<(pieces.count - 1)] where !piece.isEmpty {
                guard let found = rest.range(of: piece) else { return false }
                rest = rest[found.upperBound...]
            }
            return rest.hasSuffix(pieces[pieces.count - 1])
        }
    }

    private var rules: [Prepared]

    public init(_ rules: [HighlightRule] = []) {
        func list(_ text: String) -> [String] { text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        self.rules = rules.filter(\.isEnabled).map { rule in
            Prepared(
                keys: list(rule.keys).map(Pattern.init), condition: rule.condition,
                values: rule.condition == .equals ? list(rule.value) : [rule.value].filter { !$0.isEmpty },
                number: Double(rule.value.trimmingCharacters(in: .whitespaces)), effect: rule.effect)
        }
    }

    public var isEmpty: Bool { rules.isEmpty }

    /// - Parameters:
    ///   - kind: `nil` for a value that isn't at hand, whose key can still match.
    ///   - text: A string's text, or how another plain value is written.
    public func effect(key: String?, kind: JSONKind?, text: String?, notes: ValueNotes = []) -> HighlightRule.Effect? {
        rules.first { rule in
            guard rule.keys.isEmpty || key.map({ key in rule.keys.contains { $0.matches(key) } }) == true else { return false }
            switch rule.condition {
            // Without a key to look for, this would be everything.
            case .anything: return !rule.keys.isEmpty
            case .differsFromDefault: return notes.contains(.differsFromDefault)
            case .isNull: return kind == .null
            case .isEmpty: return kind == .string && text?.isEmpty == true
            case .equals: return text.map { text in rule.values.contains { $0.caseInsensitiveCompare(text) == .orderedSame } } ?? false
            case .contains: return text.map { text in rule.values.contains { text.localizedCaseInsensitiveContains($0) } } ?? false
            case .greaterThan, .lessThan:
                guard kind == .number, let number = rule.number, let value = text.flatMap(Double.init) else { return false }
                return rule.condition == .greaterThan ? value > number : value < number
            }
        }?.effect
    }

    /// How a value in a tree looks.
    public func effect(for node: JSONTree.Node, in tree: JSONTree, notes: ValueNotes) -> HighlightRule.Effect? {
        guard !rules.isEmpty else { return nil }
        let kind = tree.kind(node)
        let text = kind.isContainer || tree.range(node).count > 10_000 ? nil : tree.string(node) ?? tree.text(node)
        return effect(key: tree.key(node), kind: kind, text: text, notes: notes)
    }
}
