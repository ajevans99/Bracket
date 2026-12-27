import Foundation

/// What a schema allows a value to be, in a few words.
public struct SchemaAllowance: Sendable, Hashable {
    /// One of the values a schema lists.
    public struct Choice: Sendable, Hashable {
        /// Text without quotes, and anything else as JSON.
        public var text: String
        public var kind: JSONKind
        /// Whether the value is this one now.
        public var isCurrent: Bool
    }

    /// The values it lists, if it does, at most ``choiceLimit``.
    public var choices: [Choice] = []
    /// How many more it lists.
    public var otherChoices = 0
    /// The type, such as “number” or “array of Item”. Empty when it lists values.
    public var type = ""
    /// The type as a kind of value, if there's only one besides null.
    public var kind: JSONKind?
    /// What else it says about them, to put after the type, such as “, 0 or more”.
    public var limits = ""
    /// What the value is taken to be when it's left out.
    public var defaultValue: String?
    public var description: String?

    public static let choiceLimit = 12

    /// All of it in a sentence, without the description.
    public var sentence: String {
        let choices = choices.map(\.text) + (otherChoices > 0 ? ["\(otherChoices.formatted()) more"] : [])
        return (choices.isEmpty ? type + limits : ProblemTranslator.list(choices, "or")) + (defaultValue.map { ", default \($0)" } ?? "")
    }
}

extension SchemaDocument {
    /// What's allowed where these schemas apply, or `nil` if there aren't any. While it isn't known which choice
    /// fits, that's any of them.
    ///
    /// - Parameter value: The value there, to say which of those listed it is.
    public func allowance(where applying: ApplyingSchemas, for value: (tree: JSONTree, node: JSONTree.Node)? = nil) -> SchemaAllowance? {
        let known = applying.certain.isEmpty ? applying.possible : applying.certain
        guard let first = described(ApplyingSchemas(certain: known, possible: known)).first ?? known.first else { return nil }
        return allowance(of: first, with: applying.certain, for: value)
    }

    /// - Parameters:
    ///   - others: More schemas that apply to the same value, for what `schema` doesn't say.
    ///   - value: The value, to say which of those listed it is.
    public func allowance(of schema: Node, with others: [Node] = [], for value: (tree: JSONTree, node: JSONTree.Node)? = nil) -> SchemaAllowance {
        let own = facets(of: schema)
        let facets = own + others.filter { !own.contains($0) }
        func find(_ keyword: String) -> Node? { facets.lazy.compactMap { self.keyword(keyword, in: $0) }.first }
        var allowance = SchemaAllowance()
        allowance.description = find("description").flatMap(tree.string)
        allowance.defaultValue = find("default").map(plainText)
        let listed = find("const").map { [$0] } ?? find("enum").flatMap { tree.kind($0) == .array ? Array(tree.children($0)) : nil } ?? []
        if !listed.isEmpty {
            let current = value.flatMap { $0.tree.kind($0.node).isContainer ? nil : $0.tree.plainValue($0.node).hash }
            allowance.choices = listed.prefix(SchemaAllowance.choiceLimit).map { node in
                let isCurrent = !tree.kind(node).isContainer && tree.plainValue(node).hash == current
                return SchemaAllowance.Choice(text: plainText(node), kind: tree.kind(node), isCurrent: isCurrent)
            }
            allowance.otherChoices = listed.count - allowance.choices.count
            return allowance
        }
        allowance.type = typeName(of: schema)
        let kinds = summary(of: schema).kinds.filter { $0 != .null }
        allowance.kind = kinds.count == 1 ? kinds[0] : nil
        allowance.limits = limits(find)
        return allowance
    }

    /// Whether an object that `applying` applies to has to have `key`.
    public func requires(_ key: String, in applying: ApplyingSchemas) -> Bool {
        applying.certain.contains { schema in
            keyword("required", in: schema).map { list in tree.kind(list) == .array && tree.children(list).contains { tree.string($0) == key } } ?? false
        }
    }

    /// JSON to give a new key that this schema is for: its default, the first of its choices, or else
    /// something of the right type.
    public func startingValue(of schema: Node) -> String {
        for keyword in ["default", "const", "enum"] {
            guard let value = facet(keyword, of: schema), let node = keyword == "enum" ? tree.child(value, at: 0) : value else { continue }
            return JSONFormatter(style: .minified).string(tree, node: node)
        }
        if kinds(of: schema).first == .number, let least = facet("minimum", of: schema) { return tree.text(least) }
        return placeholder(for: facets(of: schema))
    }

    /// The type, or for an object the name it's known by.
    private func typeName(of schema: Node) -> String {
        if let names = choiceNames(of: schema) { return ProblemTranslator.list(names, "or") }
        let type = summary(of: schema).type
        guard type == "object" else { return type == "boolean" ? "true or false" : type }
        return referenceName(schema) ?? facet("title", of: schema).flatMap(tree.string) ?? type
    }

    /// What an `anyOf` or `oneOf` has to choose from, when that's all the schema says and there are few.
    private func choiceNames(of schema: Node) -> [String]? {
        guard facet("type", of: schema) == nil, let list = facet("oneOf", of: schema) ?? facet("anyOf", of: schema),
            tree.kind(list) == .array, (1...4).contains(tree.childCount(list))
        else { return nil }
        var names: [String] = []
        for choice in tree.children(list) {
            let name = choiceName(choice) ?? typeName(of: choice)
            if name == "any value" { return nil }
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    private func limits(_ find: (String) -> Node?) -> String {
        func number(_ keyword: String) -> String? { find(keyword).flatMap { tree.kind($0) == .number ? tree.text($0) : nil } }
        // Everything has at least none.
        func least(_ keyword: String) -> String? { number(keyword).flatMap { $0 == "0" ? nil : $0 } }
        // The first goes with the type.
        var parts = [""]
        if let format = find("format").flatMap(tree.string) { parts.append(Self.formatNames[format] ?? format) }
        if let pattern = find("pattern").flatMap(tree.string) { parts[parts.count - 1] += " matching \(pattern)" }
        if let range = Self.range(least("minLength"), number("maxLength")) {
            parts.append(range == "1 or more" ? "not empty" : Self.counted(range, "character"))
        }
        if number("exclusiveMinimum") == nil, number("exclusiveMaximum") == nil {
            if let range = Self.range(number("minimum"), number("maximum")) { parts.append(range) }
        } else {
            if let low = number("exclusiveMinimum") { parts.append("more than \(low)") } else if let low = number("minimum") { parts.append("\(low) or more") }
            if let high = number("exclusiveMaximum") {
                parts.append("less than \(high)")
            } else if let high = number("maximum") {
                parts.append("up to \(high)")
            }
        }
        if let step = number("multipleOf") { parts.append("a multiple of \(step)") }
        if let range = Self.range(least("minItems"), number("maxItems")) { parts.append(range) }
        if find("uniqueItems").flatMap(tree.boolean) == true { parts.append("no repeats") }
        if let range = Self.range(least("minProperties"), number("maxProperties")) { parts.append(Self.counted(range, "key")) }
        if ["additionalProperties", "unevaluatedProperties"].contains(where: { find($0).flatMap(tree.boolean) == false }) { parts.append("no other keys") }
        return parts.joined(separator: ", ")
    }

    private static func range(_ low: String?, _ high: String?) -> String? {
        switch (low, high) {
        case (let low?, let high?): low == high ? low : "\(low) to \(high)"
        case (let low?, nil): "\(low) or more"
        case (nil, let high?): "up to \(high)"
        case (nil, nil): nil
        }
    }

    private static func counted(_ range: String, _ noun: String) -> String { "\(range) \(noun)\(["1", "up to 1"].contains(range) ? "" : "s")" }

    /// Text as it is, unless that would be hard to see.
    private func plainText(_ node: Node) -> String {
        guard let text = tree.string(node) else { return inlineText(node) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? tree.text(node) : text
    }

    private static let formatNames = [
        "email": "email address", "date-time": "date and time", "uri": "URL", "uri-reference": "URL or relative path", "uuid": "UUID", "ipv4": "IPv4 address",
        "ipv6": "IPv6 address", "hostname": "host name", "regex": "regular expression", "json-pointer": "JSON Pointer",
    ]
}
