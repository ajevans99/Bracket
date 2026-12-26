import Foundation

/// A key or a value that a schema allows at the insertion point.
public struct Suggestion: Sendable, Hashable, Identifiable {
    public enum Role: Sendable, Hashable {
        case key
        case value(JSONKind)
    }

    public var role: Role
    /// The key, or the value as someone reads it.
    public var label: String
    /// What goes in the text: JSON, with its quotation marks.
    public var literal: String
    /// A key's kind of value, or what a value is, such as the default.
    public var detail: String
    public var description: String?
    public var isRequired = false
    public var isDeprecated = false
    /// For a key, what its value starts as, and where in that the insertion point goes.
    var start = ValueStart()

    public var id: String { literal }
}

/// What a value starts as, before someone fills it in.
struct ValueStart: Sendable, Hashable {
    var text = ""
    var caret = 0
}

public struct Suggestions: Sendable, Hashable {
    public var context: TypingContext
    /// The best first.
    public var items: [Suggestion]

    /// The rest of the only suggestion there is, to show ahead of the insertion point.
    public var completion: String? {
        guard items.count == 1, let label = items.first?.label, label.hasPrefix(context.typed), label != context.typed else { return nil }
        // What's in quotation marks has to be text, and what isn't can't be.
        guard context.isInQuotes || context.typed.isEmpty == false || items[0].role != .key else { return nil }
        return String(label.dropFirst(context.typed.count))
    }

    /// The change that takes a suggestion. It adds what goes around it: a key's colon, the start of its
    /// value, and commas that are missing.
    public func edit(for suggestion: Suggestion, in source: SourceText) -> TypedEdit {
        var text = suggestion.literal
        var caret = text.utf16.count
        if suggestion.role == .key, !context.hasColon {
            text += ": "
            caret = text.utf16.count + suggestion.start.caret
            text += suggestion.start.text
        }
        if context.needsCommaAfter { text += "," }
        var range = context.token
        if let end = context.missingCommaBefore {
            let between = source.string(in: end..<range.lowerBound)
            text = "," + between + text
            caret += 1 + between.utf16.count
            range = end..<range.upperBound
        }
        return TypedEdit(range: source.utf16Range(of: range), text: text, caret: caret)
    }
}

extension SchemaDocument {
    /// What fits at a place in a document that's being typed.
    ///
    /// - Parameter offset: The insertion point, in bytes.
    public func suggestions(in source: SourceText, at offset: Int) -> Suggestions? {
        guard let context = TypingContext(in: source, at: offset) else { return nil }
        let items: [Suggestion]
        switch context.role {
        case .key: items = keys(for: fitting(context.siblings, at: context.path), besides: Set(context.siblings.map(\.key)))
        case .value:
            let isMember = !context.path.isRoot
            let schemas =
                isMember
                ? values(context.path.components[context.path.components.count - 1], of: fitting(context.siblings, at: context.path.parent))
                : fitting([], at: .root)
            items = allowedValues(schemas).filter { !context.isInQuotes || $0.role == .value(.string) }
        }
        let matching = Self.rank(items, typed: context.typed)
        // What's typed is already it.
        if matching.count == 1, matching[0].label == context.typed, context.role == .value || context.hasColon { return nil }
        return matching.isEmpty ? nil : Suggestions(context: context, items: matching)
    }

    private static func rank(_ items: [Suggestion], typed: String) -> [Suggestion] {
        guard !typed.isEmpty else { return items }
        // Letters scattered through a name aren't what someone started typing.
        let scored = items.enumerated().compactMap { offset, item in
            FuzzyMatch.match(typed, in: item.label).flatMap { $0.score > 300 ? (offset: offset, score: $0.score, item: item) : nil }
        }
        return scored.sorted { ($1.score, $0.offset) < ($0.score, $1.offset) }.map(\.item)
    }

    /// The keys that objects can have, the ones they must have first.
    func keys(for schemas: [Node], besides present: Set<String>) -> [Suggestion] {
        let required = requiredKeys(of: schemas, with: present)
        var order: [String] = []
        var seen = present
        for schema in schemas {
            if let properties = keyword("properties", in: schema), tree.kind(properties) == .object {
                for property in tree.children(properties) where tree.boolean(property) != false {
                    if let key = tree.key(property), seen.insert(key).inserted { order.append(key) }
                }
            }
            if let names = keyword("propertyNames", in: schema).flatMap({ facet("enum", of: $0) }), tree.kind(names) == .array {
                for key in tree.children(names).compactMap(tree.string) where seen.insert(key).inserted { order.append(key) }
            }
        }
        for key in required where seen.insert(key).inserted { order.append(key) }
        let items = order.map { key in
            let schemas = values(.key(key), of: schemas)
            let summary = schemas.first.map { self.summary(of: $0, with: Array(schemas.dropFirst())) }
            return Suggestion(
                role: .key, label: key, literal: JSONText.quoted(key), detail: summary?.type ?? "", description: summary?.description ?? summary?.title,
                isRequired: required.contains(key), isDeprecated: summary?.flags.contains("Deprecated") == true, start: start(for: schemas))
        }
        return items.filter(\.isRequired) + items.filter { !$0.isRequired && !$0.isDeprecated } + items.filter { !$0.isRequired && $0.isDeprecated }
    }

    /// The keys that objects must have, in the schema's order.
    func requiredKeys(of schemas: [Node], with present: Set<String>) -> [String] {
        var result: [String] = []
        func add(_ list: Node?) {
            guard let list, tree.kind(list) == .array else { return }
            for key in tree.children(list).compactMap(tree.string) where !present.contains(key) && !result.contains(key) { result.append(key) }
        }
        for schema in schemas {
            add(keyword("required", in: schema))
            guard let dependent = keyword("dependentRequired", in: schema), tree.kind(dependent) == .object else { continue }
            for trigger in tree.children(dependent) where present.contains(tree.key(trigger) ?? "") { add(trigger) }
        }
        return result
    }

    /// The values that schemas name, or their only possible ones.
    func allowedValues(_ schemas: [Node]) -> [Suggestion] {
        var items: [Suggestion] = []
        func add(_ node: Node, _ detail: String) {
            let literal = tree.kind(node).isContainer ? JSONFormatter(style: .minified).string(tree, node: node) : tree.text(node)
            guard literal.utf16.count <= 200 else { return }
            if let index = items.firstIndex(where: { $0.literal == literal }) {
                if items[index].detail.isEmpty { items[index].detail = detail }
            } else {
                items.append(Suggestion(role: .value(tree.kind(node)), label: tree.string(node) ?? literal, literal: literal, detail: detail))
            }
        }
        for schema in schemas {
            if let value = keyword("const", in: schema) { add(value, "") }
            if let values = keyword("enum", in: schema), tree.kind(values) == .array { for value in tree.children(values).prefix(500) { add(value, "") } }
        }
        let isFixed = !items.isEmpty
        for schema in schemas {
            if let value = keyword("default", in: schema), !isFixed || items.contains(where: { $0.literal == tree.text(value) }) { add(value, "Default") }
            guard !isFixed, let examples = keyword("examples", in: schema), tree.kind(examples) == .array else { continue }
            for example in tree.children(examples).prefix(20) { add(example, "Example") }
        }
        guard !isFixed else { return items }
        let kinds = kinds(ofAll: schemas)
        for (kind, literals) in [(JSONKind.boolean, ["true", "false"]), (.null, ["null"])] where kinds.contains(kind) {
            for literal in literals where !items.contains(where: { $0.literal == literal }) {
                items.append(Suggestion(role: .value(kind), label: literal, literal: literal, detail: ""))
            }
        }
        return items
    }

    private func kinds(ofAll schemas: [Node]) -> [JSONKind] {
        var result: [JSONKind] = []
        for schema in schemas { for kind in kinds(of: schema) where !result.contains(kind) { result.append(kind) } }
        return result
    }

    /// What to put after a new key: its only value, or the quotation marks or brackets of the kind it is.
    private func start(for schemas: [Node]) -> ValueStart {
        if let value = schemas.lazy.compactMap({ self.keyword("const", in: $0) }).first, !tree.kind(value).isContainer {
            return ValueStart(text: tree.text(value), caret: tree.text(value).utf16.count)
        }
        var kinds = Set(kinds(ofAll: schemas))
        if let values = schemas.lazy.compactMap({ self.keyword("enum", in: $0) }).first, tree.kind(values) == .array {
            kinds = Set(tree.children(values).map(tree.kind))
        }
        guard kinds.count == 1, let kind = kinds.first else { return ValueStart() }
        switch kind {
        case .string: return ValueStart(text: "\"\"", caret: 1)
        case .object: return ValueStart(text: "{}", caret: 1)
        case .array: return ValueStart(text: "[]", caret: 1)
        case .number, .boolean, .null: return ValueStart()
        }
    }

    /// A value to stand in for one that's missing: what the schema fixes or defaults to, or an empty one.
    func placeholder(for schemas: [Node]) -> String {
        for name in ["const", "default"] {
            if let value = schemas.lazy.compactMap({ self.keyword(name, in: $0) }).first { return tree.text(value) }
        }
        switch kinds(ofAll: schemas).first {
        case .object: return "{}"
        case .array: return "[]"
        case .number: return "0"
        case .boolean: return "false"
        case .null: return "null"
        case .string, nil: return "\"\""
        }
    }
}
