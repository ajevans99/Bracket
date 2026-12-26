import Foundation

/// What a schema says about a value that isn't a mistake.
public struct ValueNotes: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    /// The same as the schema's `default`, so it could be left out.
    public static let isDefault = ValueNotes(rawValue: 1)
    /// The schema has a `default`, and this isn't it.
    public static let differsFromDefault = ValueNotes(rawValue: 2)
    public static let isDeprecated = ValueNotes(rawValue: 4)
    /// The schema lists an object's keys, and this isn't one, though it's allowed.
    public static let isUnknown = ValueNotes(rawValue: 8)
}

/// Notes on all of a document's values.
public struct SchemaNotes: Sendable {
    /// Only values with notes, in document order.
    public private(set) var nodes: [(node: JSONTree.Node, notes: ValueNotes)] = []
    private var index: [JSONTree.Node: ValueNotes] = [:]

    public subscript(node: JSONTree.Node) -> ValueNotes { index[node] ?? [] }

    public init() {}

    /// Text that the schema says holds something else, such as JSON.
    public private(set) var contents: [(node: JSONTree.Node, rule: ContentRule)] = []

    /// - Parameter choices: What validating `tree` found out about which choices fit.
    /// - Throws: Only `CancellationError`.
    public init(_ tree: JSONTree, schema: SchemaDocument, choices: AppliedChoices? = nil) throws {
        let values = try tree.contentHashes()
        let defaults = try schema.tree.contentHashes()
        let describesContent = schema.describesContent
        var walker = Walker(schema: schema)
        // What applies to each container that's open, innermost last.
        var stack: [(end: JSONTree.Node, scope: Scope)] = []
        for node in 0..<tree.count {
            if node & 0xFFF == 0 { try Task.checkCancellation() }
            while let last = stack.last, node >= last.end { stack.removeLast() }
            let fitting = choices?[node] ?? []
            var notes: ValueNotes = []
            var scope: Scope
            if let parent = stack.last?.scope {
                let component: JSONPath.Component = tree.key(node).map { .key($0) } ?? .index(tree.ordinal(node))
                scope = walker.step(component, from: parent, choices: fitting)
                if case .key(let key) = component, walker.isUnknown(key, in: parent) { notes.insert(.isUnknown) }
            } else {
                scope = schema.expand([JSONTree.root], choices: fitting)
            }
            if scope.certain.contains(where: { schema.keyword("deprecated", in: $0).flatMap(schema.tree.boolean) == true }) { notes.insert(.isDeprecated) }
            if let value = scope.certain.lazy.compactMap({ schema.keyword("default", in: $0) }).first {
                notes.insert(values[node] == defaults[value] ? .isDefault : .differsFromDefault)
            }
            if describesContent, tree.kind(node) == .string, let rule = schema.contentRule(in: scope.certain) { contents.append((node, rule)) }
            if !notes.isEmpty {
                nodes.append((node, notes))
                index[node] = notes
            }
            if tree.childCount(node) > 0 {
                // Nothing below is described, so there's nothing to say about it.
                if scope.possible.isEmpty { scope = Scope() }
                stack.append((tree.end(node), scope))
            }
        }
    }

    private typealias Scope = ApplyingSchemas

    /// Values in the same place have the same schemas, so each step is worked out once.
    private struct Walker {
        let schema: SchemaDocument
        private struct Step: Hashable {
            var scope: Scope
            var component: JSONPath.Component
            var choices: [JSONTree.Node] = []
        }
        private var steps: [Step: Scope] = [:]
        private var unknown: [Step: Bool] = [:]

        init(schema: SchemaDocument) { self.schema = schema }

        mutating func step(_ component: JSONPath.Component, from scope: Scope, choices: [JSONTree.Node]) -> Scope {
            guard !scope.possible.isEmpty else { return Scope() }
            var component = component
            // Items past the ones a schema lists by place all have the same schema.
            if case .index(let index) = component {
                let listed =
                    scope.possible.compactMap { schema.keyword("prefixItems", in: $0) ?? schema.keyword("items", in: $0) }
                    .filter { schema.tree.kind($0) == .array }.map(schema.tree.childCount).max() ?? 0
                component = .index(min(index, listed))
            }
            let step = Step(scope: scope, component: component, choices: choices)
            if let known = steps[step] { return known }
            let result = Scope(
                certain: schema.expand(scope.certain.flatMap { schema.step(component, from: $0) }, choices: choices).certain,
                possible: schema.expand(scope.possible.flatMap { schema.step(component, from: $0) }, choices: choices).possible)
            // Keys can be data, and then remembering them all would cost more than it saves.
            if steps.count < 20_000 { steps[step] = result }
            return result
        }

        mutating func isUnknown(_ key: String, in scope: Scope) -> Bool {
            guard !scope.possible.isEmpty else { return false }
            let step = Step(scope: scope, component: .key(key))
            if let known = unknown[step] { return known }
            let lists = scope.possible.contains { schema.keyword("properties", in: $0) != nil }
            let isOpen = scope.possible.contains { node in
                ["additionalProperties", "unevaluatedProperties"].contains { schema.keyword($0, in: node) != nil }
            }
            let result = lists && !isOpen && key != "$schema" && scope.possible.allSatisfy { schema.step(.key(key), from: $0).isEmpty }
            if unknown.count < 20_000 { unknown[step] = result }
            return result
        }
    }
}
