import Foundation
import OrderedCollections
import OrderedJSON

/// Which of a schema's choices each value of a document turned out to fit.
///
/// Members of `anyOf` and `oneOf`, and what follows from `if`, apply to some values and not others, and
/// only validating tells which. A value that breaks a rule may have no record here, because what's said
/// about it by a schema it doesn't fit doesn't count.
public struct AppliedChoices: Sendable {
    /// The document, as it was when it was validated.
    let tree: JSONTree
    public let schema: SchemaDocument
    var branches: [JSONTree.Node: [SchemaDocument.Node]] = [:]

    subscript(node: JSONTree.Node?) -> [SchemaDocument.Node] { node.flatMap { branches[$0] } ?? [] }
}

/// The parts of a schema that apply to a value.
public struct ApplyingSchemas: Sendable, Hashable {
    /// Those known to apply.
    public internal(set) var certain: [SchemaDocument.Node] = []
    /// Those and the ones that might, such as all the members of an `anyOf` when it isn't known which
    /// one fits.
    public internal(set) var possible: [SchemaDocument.Node] = []
    /// What the choices that fit are called.
    public internal(set) var matches: [String] = []
}

/// Marks each choice in a schema, so that validating reports the ones that applied.
///
/// A keyword the validator doesn't know becomes an annotation wherever its schema applies. This one's
/// value is the choice's place in the schema's tree.
struct ChoiceMarker {
    static let keyword = "bracket:choice"
    private let tree: JSONTree
    private let choices: Set<JSONTree.Node>
    private let conditions: Set<JSONTree.Node>

    init(_ document: SchemaDocument) {
        tree = document.tree
        choices = Set(document.choices)
        conditions = Set(document.conditionsWithoutElse)
    }

    func value(of node: JSONTree.Node) -> JSONValue {
        tree.jsonValue(node) { node, object in
            // It's about schemas that name this one in `$schema`, and not about this one. swift-json-schema
            // applies it here too, and then refuses vocabularies it doesn't know and skips keywords.
            object["$vocabulary"] = nil
            if choices.contains(node) { object[JSONKey(Self.keyword)] = .string(String(node)) }
            // That `if` failed is also worth knowing: it means `then` doesn't apply.
            if conditions.contains(node) { object["else"] = .object([JSONKey(Self.keyword): .string(String(node))]) }
        }
    }
}

extension SchemaDocument {
    /// The schemas that apply to a value only if it fits them.
    var choices: [Node] { schemas.flatMap { choiceGroups(of: $0).joined() }.filter { tree.kind($0) == .object } }

    var conditionsWithoutElse: [Node] { schemas.filter { keyword("if", in: $0) != nil && keyword("else", in: $0) == nil } }

    /// Whether validating says more about which schemas apply than the schema does by itself.
    public var hasChoices: Bool { schemas.contains { !choiceGroups(of: $0).isEmpty } }

    /// Schemas of which some apply to the same value as `schema`. When one in a group is known to
    /// apply, the others in it are known not to.
    private func choiceGroups(of schema: Node) -> [[Node]] {
        guard tree.kind(schema) == .object else { return [] }
        var groups: [[Node]] = []
        for key in ["anyOf", "oneOf"] {
            if let list = keyword(key, in: schema), tree.kind(list) == .array { groups.append(Array(tree.children(list))) }
        }
        if let condition = keyword("if", in: schema) {
            groups.append([condition] + ["then", "else"].compactMap { keyword($0, in: schema) })
        }
        if let map = keyword("dependentSchemas", in: schema), tree.kind(map) == .object { groups.append(contentsOf: tree.children(map).map { [$0] }) }
        return groups
    }

    /// `schemas`, and everything they apply to the same value, given the choices known to fit it.
    func expand(_ schemas: [Node], choices: [Node]) -> ApplyingSchemas {
        ApplyingSchemas(
            certain: walk(schemas) { group, _ in group.filter(choices.contains) },
            possible: walk(schemas) { group, schema in
                let fitting = group.filter(choices.contains)
                // The schema itself stands for the `else` it doesn't have.
                let isKnown = !fitting.isEmpty || (keyword("if", in: schema) == group.first && choices.contains(schema) && keyword("else", in: schema) == nil)
                return isKnown ? fitting : group
            })
    }

    private func walk(_ schemas: [Node], choosing: ([Node], Node) -> [Node]) -> [Node] {
        var result: [Node] = []
        var pending = Array(schemas.reversed())
        while let current = pending.popLast() {
            guard !result.contains(current), result.count < 256 else { continue }
            result.append(current)
            var next = target(of: current).map { [$0] } ?? []
            if let list = keyword("allOf", in: current), tree.kind(list) == .array { next.append(contentsOf: tree.children(list)) }
            for group in choiceGroups(of: current) { next.append(contentsOf: choosing(group, current)) }
            pending.append(contentsOf: next.reversed())
        }
        return result
    }

    /// The parts of the schema that apply to the value at `path` of a document.
    ///
    /// - Parameter choices: What validating the document found out. Without it, every choice might apply.
    public func applying(at path: JSONPath, choices: AppliedChoices? = nil) -> ApplyingSchemas {
        var node: JSONTree.Node? = choices == nil ? nil : JSONTree.root
        var current = expand([JSONTree.root], choices: choices?[node] ?? [])
        for component in path.components {
            node = node.flatMap { choices?.tree.child($0, token: component.token) }
            let fitting = choices?[node] ?? []
            let next = expand(current.possible.flatMap { step(component, from: $0) }, choices: fitting)
            current = ApplyingSchemas(certain: expand(current.certain.flatMap { step(component, from: $0) }, choices: fitting).certain, possible: next.possible)
            if current.possible.isEmpty { return current }
        }
        for choice in choices?[node] ?? [] where current.certain.contains(choice) {
            guard let list = tree.parent(choice).flatMap(tree.key), list == "anyOf" || list == "oneOf",
                let name = facet("title", of: choice).flatMap(tree.string) ?? choiceName(choice)
            else { continue }
            if !current.matches.contains(name) { current.matches.append(name) }
        }
        return current
    }

    /// The schemas for the object at `path`, given what's already in it. Choices that its values rule out,
    /// such as the one for another `kind`, are left out.
    func fitting(_ siblings: [TypingContext.Sibling], at path: JSONPath) -> [Node] {
        let starts = path.components.last.map { last in applying(at: path.parent).possible.flatMap { step(last, from: $0) } } ?? [JSONTree.root]
        return walk(starts) { group, _ in
            let fitting = group.filter { !rulesOut($0, siblings) }
            return fitting.isEmpty ? group : fitting
        }
    }

    /// The schemas for a value of an object whose schemas are known.
    func values(_ component: JSONPath.Component, of schemas: [Node]) -> [Node] {
        walk(schemas.flatMap { step(component, from: $0) }) { group, _ in group }
    }

    private func rulesOut(_ schema: Node, _ siblings: [TypingContext.Sibling]) -> Bool {
        facets(of: schema).contains { facet in
            guard let properties = keyword("properties", in: facet) else { return false }
            return siblings.contains { sibling in
                guard let literal = sibling.literal, let property = tree.child(properties, key: sibling.key) else { return false }
                if let value = self.facet("const", of: property) { return !isSame(value, literal) }
                guard let values = self.facet("enum", of: property), tree.kind(values) == .array else { return false }
                return !tree.children(values).contains { isSame($0, literal) }
            }
        }
    }

    private func isSame(_ value: Node, _ literal: String) -> Bool {
        tree.string(value).map { literal.hasPrefix("\"") && $0 == JSONText.contents(ofLiteral: literal) } ?? (tree.text(value) == literal)
    }

    /// Those with something to say about a value, with the ones that describe it first.
    public func described(_ applying: ApplyingSchemas) -> [Node] {
        let described = applying.possible.filter { keyword("description", in: $0) != nil || keyword("title", in: $0) != nil }
        return described + applying.possible.filter { !described.contains($0) && tree.childCount($0) > 0 }
    }
}

/// Something a schema says about a value that fits it, such as its description.
public struct ValueAnnotation: Sendable, Hashable {
    public var path: JSONPath
    public var keyword: String
    /// Text as it is, and anything else as JSON.
    public var value: String

    /// Annotations that only say how the validator got its result.
    static let internalKeywords: Set = [
        ChoiceMarker.keyword, "properties", "patternProperties", "additionalProperties", "unevaluatedProperties", "prefixItems", "items", "contains",
        "unevaluatedItems",
    ]
}

/// The keywords that JSON Schema defines, in this draft or an earlier one.
enum StandardKeywords {
    static let all: Set = [
        "$schema", "$id", "$ref", "$anchor", "$dynamicRef", "$dynamicAnchor", "$recursiveRef", "$recursiveAnchor", "$vocabulary", "$comment", "$defs",
        "definitions", "id", "type", "enum", "const", "multipleOf", "maximum", "exclusiveMaximum", "minimum", "exclusiveMinimum", "maxLength", "minLength",
        "pattern", "maxItems", "minItems", "uniqueItems", "maxContains", "minContains", "maxProperties", "minProperties", "required", "dependentRequired",
        "dependencies", "allOf", "anyOf", "oneOf", "not", "if", "then", "else", "dependentSchemas", "prefixItems", "items", "additionalItems", "contains",
        "properties", "patternProperties", "additionalProperties", "propertyNames", "unevaluatedItems", "unevaluatedProperties", "title", "description",
        "default", "deprecated", "readOnly", "writeOnly", "examples", "format", "contentEncoding", "contentMediaType", "contentSchema",
    ]
}
