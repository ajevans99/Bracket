import Foundation

/// A line of a schema's outline: a property, an item, a choice, or a definition.
public struct SchemaOutlineItem: Sendable, Identifiable, Hashable {
    public enum Role: Sendable, Hashable {
        case root, property, pattern, otherProperties, propertyNames
        case items, prefixItem, contains, otherItems
        case anyOf, oneOf, not, condition, dependent
        case definitionGroup, definition
    }

    /// The way here through the outline. A schema that refers to itself appears at many depths.
    public var id: String
    public var name: String
    public var role: Role
    public var node: JSONTree.Node
    public var isRequired = false
}

/// What a schema says about the values it applies to.
public struct SchemaSummary: Sendable, Hashable {
    public struct Constraint: Sendable, Hashable {
        public var name: String
        public var value: String
        /// Whether the value is code, such as a pattern.
        public var isCode = false
    }

    public var title: String?
    public var description: String?
    /// The type in words, such as “array of Address”.
    public var type: String
    public var kinds: [JSONKind] = []
    public var constraints: [Constraint] = []
    public var allowedValues: [String] = []
    public var defaultValue: String?
    public var examples: [String] = []
    /// “Deprecated”, “Read only” and “Write only”.
    public var flags: [String] = []
    public var comment: String?
    /// Keywords that JSON Schema doesn't define, such as `x-unit`.
    public var custom: [Constraint] = []

    /// For a line that isn't a schema.
    public static let empty = SchemaSummary(type: "")
}

extension SchemaDocument {
    public var outlineRoot: SchemaOutlineItem {
        SchemaOutlineItem(id: "", name: title ?? "Schema", role: .root, node: JSONTree.root)
    }

    /// The lines inside `item`. Asked for as each is opened, because a schema can refer to itself.
    public func outlineChildren(of item: SchemaOutlineItem) -> [SchemaOutlineItem] {
        if item.role == .definitionGroup {
            return tree.children(item.node).map { child($0, name: tree.key($0) ?? "", role: .definition, in: item) }
        }
        var result: [SchemaOutlineItem] = []
        var names = Set<String>()
        let facets = facets(of: item.node)
        let required = Set(
            facets.compactMap { keyword("required", in: $0) }.filter { tree.kind($0) == .array }.flatMap { tree.children($0).compactMap(tree.string) })

        func add(_ keyword: String, _ name: String, _ role: SchemaOutlineItem.Role, in facet: Node) {
            guard let value = self.keyword(keyword, in: facet), tree.kind(value) == .object, tree.childCount(value) > 0 else { return }
            result.append(child(value, name: name, role: role, in: item))
        }
        func members(_ keyword: String, in facet: Node) -> [Node] {
            self.keyword(keyword, in: facet).map { tree.kind($0).isContainer ? Array(tree.children($0)) : [] } ?? []
        }

        for facet in facets {
            for property in members("properties", in: facet) {
                let name = tree.key(property) ?? ""
                guard names.insert(name).inserted else { continue }
                var line = child(property, name: name, role: .property, in: item)
                line.isRequired = required.contains(name)
                result.append(line)
            }
        }
        for facet in facets {
            for pattern in members("patternProperties", in: facet) { result.append(child(pattern, name: tree.key(pattern) ?? "", role: .pattern, in: item)) }
            add("additionalProperties", "Other keys", .otherProperties, in: facet)
            add("unevaluatedProperties", "Other keys", .otherProperties, in: facet)
            add("propertyNames", "Key names", .propertyNames, in: facet)
            for (index, schema) in members("prefixItems", in: facet).enumerated() {
                result.append(child(schema, name: "Item \(index + 1)", role: .prefixItem, in: item))
            }
            if let items = keyword("items", in: facet), tree.kind(items) == .array {
                for (index, schema) in tree.children(items).enumerated() {
                    result.append(child(schema, name: "Item \(index + 1)", role: .prefixItem, in: item))
                }
            } else {
                add("items", members("prefixItems", in: facet).isEmpty ? "Each item" : "Other items", .items, in: facet)
            }
            add("unevaluatedItems", "Other items", .otherItems, in: facet)
            add("contains", "Contains", .contains, in: facet)
            for (keyword, role) in [("anyOf", SchemaOutlineItem.Role.anyOf), ("oneOf", .oneOf)] {
                for (index, schema) in members(keyword, in: facet).enumerated() {
                    result.append(child(schema, name: choiceName(schema) ?? "Option \(index + 1)", role: role, in: item))
                }
            }
            add("not", "Not", .not, in: facet)
            add("if", "If", .condition, in: facet)
            add("then", "Then", .condition, in: facet)
            add("else", "Else", .condition, in: facet)
            for schema in members("dependentSchemas", in: facet) {
                result.append(child(schema, name: "With \(tree.key(schema) ?? "")", role: .dependent, in: item))
            }
        }
        if item.role == .root {
            for keyword in ["$defs", "definitions"] {
                guard let definitions = self.keyword(keyword, in: item.node), tree.kind(definitions) == .object, tree.childCount(definitions) > 0 else {
                    continue
                }
                result.append(child(definitions, name: "Definitions", role: .definitionGroup, in: item))
            }
        }
        return result
    }

    public func hasOutlineChildren(_ item: SchemaOutlineItem) -> Bool {
        item.role == .definitionGroup || !outlineChildren(of: item).isEmpty
    }

    /// The items to open, outermost first, to show `node` in the outline, ending with its own.
    public func outlinePath(to node: Node) -> [SchemaOutlineItem] {
        let schema = schema(containing: node)
        var ancestors: [Node] = []
        var current: Node? = schema
        while let node = current {
            ancestors.append(node)
            current = tree.parent(node)
        }
        var path = [outlineRoot]
        // Each step goes to the child nearest the schema, by the document's own structure.
        while let last = path.last, last.node != schema || last.role == .definitionGroup {
            let next = outlineChildren(of: last).filter { ancestors.contains($0.node) && $0.node != last.node }
                .min { (ancestors.firstIndex(of: $0.node) ?? 0) > (ancestors.firstIndex(of: $1.node) ?? 0) }
            guard let next, path.count < JSONTree.depthLimit else { break }
            path.append(next)
        }
        return path
    }

    private func child(_ node: Node, name: String, role: SchemaOutlineItem.Role, in parent: SchemaOutlineItem) -> SchemaOutlineItem {
        SchemaOutlineItem(id: parent.id + "/\(node)", name: name, role: role, node: node)
    }

    func choiceName(_ schema: Node) -> String? {
        keyword("title", in: schema).flatMap(tree.string) ?? referenceName(schema) ?? facet("title", of: schema).flatMap(tree.string)
    }

    /// The last part of what a schema's `$ref` names, such as `Address`.
    func referenceName(_ schema: Node) -> String? {
        guard let reference = keyword("$ref", in: schema).flatMap(tree.string) else { return nil }
        if reference == "#" { return target(of: schema).flatMap({ keyword("title", in: $0) }).flatMap(tree.string) ?? "this schema" }
        guard var name = reference.split(whereSeparator: { $0 == "/" || $0 == "#" }).last.map(String.init) else { return nil }
        name = name.removingPercentEncoding ?? name
        // A whole file goes by its name.
        if !reference.contains("#") || reference.hasSuffix("#") {
            for suffix in [".schema.json", ".jsonschema", ".json"] where name.count > suffix.count && name.hasSuffix(suffix) {
                return String(name.dropLast(suffix.count))
            }
        }
        return name
    }

    // MARK: Summaries

    /// - Parameter others: More schemas that apply to the same values, for what `schema` doesn't say.
    public func summary(of schema: Node, with others: [Node] = []) -> SchemaSummary {
        let own = facets(of: schema)
        let facets = own + others.filter { !own.contains($0) }
        func facet(_ keyword: String, of _: Node) -> Node? { facets.lazy.compactMap { self.keyword(keyword, in: $0) }.first }
        func text(_ keyword: String) -> String? { facet(keyword, of: schema).flatMap(tree.string) }
        func flag(_ keyword: String) -> Bool { facet(keyword, of: schema).flatMap(tree.boolean) == true }
        var summary = SchemaSummary(type: typeDescription(of: schema))
        // A choice's title names the choice, not what it's a choice for.
        summary.title = own.lazy.compactMap { keyword("title", in: $0) }.first.flatMap(tree.string)
        summary.description = text("description")
        summary.comment = text("$comment")
        summary.kinds = kinds(of: schema)
        summary.defaultValue = facet("default", of: schema).map(inlineText)
        if let examples = facet("examples", of: schema), tree.kind(examples) == .array { summary.examples = tree.children(examples).prefix(20).map(inlineText) }
        if let values = facet("enum", of: schema), tree.kind(values) == .array { summary.allowedValues = tree.children(values).prefix(200).map(inlineText) }
        if let value = facet("const", of: schema) { summary.allowedValues = [inlineText(value)] }
        if flag("deprecated") { summary.flags.append("Deprecated") }
        if flag("readOnly") { summary.flags.append("Read only") }
        if flag("writeOnly") { summary.flags.append("Write only") }
        for (keyword, name, isCode) in Self.constraintNames {
            guard let value = facet(keyword, of: schema) else { continue }
            if keyword == "uniqueItems" || keyword == "additionalProperties" || keyword == "unevaluatedProperties" {
                guard tree.boolean(value) == (keyword == "uniqueItems") else { continue }
                summary.constraints.append(.init(name: name, value: keyword == "uniqueItems" ? "Yes" : "Not allowed"))
            } else {
                summary.constraints.append(.init(name: name, value: tree.string(value) ?? inlineText(value), isCode: isCode))
            }
        }
        for facet in facets where tree.kind(facet) == .object {
            for member in tree.children(facet) {
                guard let name = tree.key(member), !StandardKeywords.all.contains(name) else { continue }
                let constraint = SchemaSummary.Constraint(name: name, value: tree.string(member) ?? inlineText(member), isCode: tree.kind(member).isContainer)
                if !summary.custom.contains(constraint) { summary.custom.append(constraint) }
            }
        }
        return summary
    }

    private static let constraintNames: [(String, String, Bool)] = [
        ("format", "Format", false), ("pattern", "Pattern", true), ("minLength", "Minimum length", false), ("maxLength", "Maximum length", false),
        ("minimum", "Minimum", false), ("exclusiveMinimum", "Greater than", false), ("maximum", "Maximum", false),
        ("exclusiveMaximum", "Less than", false), ("multipleOf", "Multiple of", false), ("minItems", "Minimum items", false),
        ("maxItems", "Maximum items", false), ("uniqueItems", "Unique items", false), ("minContains", "Minimum matches", false),
        ("maxContains", "Maximum matches", false), ("minProperties", "Minimum keys", false), ("maxProperties", "Maximum keys", false),
        ("additionalProperties", "Other keys", false), ("unevaluatedProperties", "Other keys", false), ("contentMediaType", "Content", false),
        ("contentEncoding", "Encoding", false),
    ]

    func inlineText(_ node: Node) -> String {
        tree.string(node).map { "“\($0)”" } ?? (tree.kind(node).isContainer ? JSONFormatter(style: .minified).string(tree, node: node) : tree.text(node))
    }

    func kinds(of schema: Node) -> [JSONKind] {
        guard let type = facet("type", of: schema) else {
            return facet("properties", of: schema) != nil ? [.object] : facet("items", of: schema) != nil ? [.array] : []
        }
        let names = tree.string(type).map { [$0] } ?? (tree.kind(type) == .array ? tree.children(type).compactMap(tree.string) : [])
        return names.compactMap {
            switch $0 {
            case "object": .object
            case "array": .array
            case "string": .string
            case "number", "integer": .number
            case "boolean": .boolean
            case "null": .null
            default: nil
            }
        }
    }

    /// The kinds of value `enum` or `const` allows, or `nil` without either.
    private func allowedKinds(of schema: Node) -> Set<JSONKind>? {
        if let value = facet("const", of: schema) { return [tree.kind(value)] }
        guard let values = facet("enum", of: schema), tree.kind(values) == .array else { return nil }
        return Set(tree.children(values).map(tree.kind))
    }

    private func typeDescription(of schema: Node, depth: Int = 0) -> String {
        if let allowed = tree.boolean(schema) { return allowed ? "any value" : "not allowed" }
        guard tree.kind(schema) == .object else { return "any value" }
        if depth > 0, let name = referenceName(schema) { return name }
        var names: [String] = []
        if let type = facet("type", of: schema) {
            names = tree.string(type).map { [$0] } ?? (tree.kind(type) == .array ? tree.children(type).compactMap(tree.string) : [])
        }
        func count(_ keyword: String) -> Int? { facet(keyword, of: schema).flatMap { tree.kind($0) == .array ? tree.childCount($0) : nil } }
        if names.isEmpty {
            if let count = count("oneOf") { return "one of \(count) options" }
            if let count = count("anyOf") { return "any of \(count) options" }
            if let kinds = allowedKinds(of: schema) {
                guard kinds.count == 1, let kind = kinds.first else { return "fixed values" }
                return String(describing: kind)
            }
            if facet("properties", of: schema) != nil { names = ["object"] }
            if facet("items", of: schema) != nil || facet("prefixItems", of: schema) != nil { names = ["array"] }
        }
        guard !names.isEmpty else { return keyword("$ref", in: schema) != nil && target(of: schema) == nil ? "another schema" : "any value" }
        if names.contains("array"), depth < 3, let items = facet("items", of: schema), tree.kind(items) == .object, tree.childCount(items) > 0 {
            names = names.map { $0 == "array" ? "array of \(typeDescription(of: items, depth: depth + 1))" : $0 }
        }
        if names.count > 1 { return names.dropLast().joined(separator: ", ") + " or " + names[names.count - 1] }
        return names[0]
    }
}
