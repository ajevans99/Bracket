import Foundation

/// The version of JSON Schema a schema declares.
public enum SchemaDialect: Sendable, Hashable {
    /// Draft 2020-12, which is also assumed when `$schema` is missing.
    case supported(isDeclared: Bool)
    /// A version Bracket can't validate with.
    case unsupported(name: String)
    /// A `$schema` that isn't a published draft.
    case unknown(uri: String)

    public var isSupported: Bool {
        if case .supported = self { true } else { false }
    }

    public var name: String {
        switch self {
        case .supported: "Draft 2020-12"
        case .unsupported(let name): name
        case .unknown(let uri): uri
        }
    }

    init(uri: String?) {
        guard let uri else {
            self = .supported(isDeclared: false)
            return
        }
        var identifier = uri.hasSuffix("#") ? String(uri.dropLast()) : uri
        for scheme in ["https://", "http://"] where identifier.hasPrefix(scheme) { identifier.removeFirst(scheme.count) }
        switch identifier {
        case "json-schema.org/draft/2020-12/schema": self = .supported(isDeclared: true)
        case "json-schema.org/draft/2019-09/schema": self = .unsupported(name: "Draft 2019-09")
        case "json-schema.org/draft-07/schema": self = .unsupported(name: "Draft 7")
        case "json-schema.org/draft-06/schema": self = .unsupported(name: "Draft 6")
        case "json-schema.org/draft-04/schema": self = .unsupported(name: "Draft 4")
        case "json-schema.org/draft-03/schema": self = .unsupported(name: "Draft 3")
        default: self = .unknown(uri: uri)
        }
    }
}

/// One of the files a schema is in.
public struct SchemaPart: Sendable {
    /// The address references find it by. It's where the file is, unless a schema with an `$id` led to it.
    public var address: URL
    /// More addresses that lead to the same file.
    public var aliases: [URL] = []
    /// Where it was read from. `nil` for text that isn't in a file.
    public var file: URL?
    /// Whether it's a copy of one on the web, which `address` is of.
    public var isDownloaded: Bool
    public var tree: JSONTree

    public init(address: URL, aliases: [URL] = [], file: URL?, isDownloaded: Bool = false, tree: JSONTree) {
        self.address = address
        self.aliases = aliases
        self.file = file
        self.isDownloaded = isDownloaded
        self.tree = tree
    }

    /// The address of a schema that has none.
    public static let unnamed = URL(string: "https://bracket.invalid/schema")!

    public var name: String { file.flatMap { isDownloaded ? nil : $0.lastPathComponent } ?? Self.name(of: address) }
    /// Its `$id`, as an address.
    var id: URL? { tree.child(JSONTree.root, key: "$id").flatMap(tree.string).flatMap { URL(string: $0, relativeTo: address)?.absoluteURL } }

    /// What to call the file at an address: the end of it that says something, which a version by itself
    /// doesn't.
    public static func name(of address: URL) -> String {
        let components = address.pathComponents.filter { $0 != "/" }
        guard let last = components.last else { return address.host() ?? address.absoluteString }
        let isVersion = last.wholeMatch(of: /v?[0-9][0-9.\-]*/) != nil
        return isVersion && components.count > 1 ? components.suffix(2).joined(separator: "/") : last
    }
}

/// Why a file that a schema refers to isn't part of it.
public enum MissingPart: Sendable, Hashable {
    case notFound(name: String)
    /// It's in a folder that Bracket can't read.
    case needsPermission(URL)
    /// It's on the web, and wasn't downloaded.
    case web(URL)
    /// It was found, and isn't a schema.
    case unusable(name: String, reason: String)

    public var name: String {
        switch self {
        case .notFound(let name), .unusable(let name, _): name
        case .needsPermission(let file): file.lastPathComponent
        case .web(let address): SchemaPart.name(of: address)
        }
    }
}

/// A reference that leads nowhere.
public struct UnresolvedReference: Sendable, Hashable {
    /// The value of the `$ref`.
    public var node: JSONTree.Node
    /// The file it leads to, without the place in it.
    public var address: URL?
    /// Why that file is missing. `nil` if it's there, and the place in it isn't.
    public var missing: MissingPart?
}

/// A JSON Schema: its tree, and where its references lead.
///
/// It can be in several files. They're all in one ``tree``, the first of them first, so that following a
/// reference to another is no different from following one inside a file. Finding the files is up to
/// ``SchemaCollector``.
public struct SchemaDocument: Sendable {
    public typealias Node = JSONTree.Node

    /// Every file, one after another. The first one's values and places are the same as in ``main``.
    public let tree: JSONTree
    /// The files, the first one first.
    public let parts: [SchemaPart]
    /// Where each part starts in ``tree``.
    private let starts: [Node]
    public let dialect: SchemaDialect
    /// Every schema in the document, in document order.
    public let schemas: [Node]
    /// The `$ref` values that lead nowhere.
    public let unresolvedReferences: [UnresolvedReference]
    /// The `$ref` that makes a schema apply itself to the same value forever, if there is one.
    /// Validating with such a schema would never end.
    public let loopingReference: Node?

    private let targets: [Node: Node]
    /// The schemas with an `$id`, by the address it gives them.
    private let resources: [String: Node]
    /// Keywords whose value is a schema.
    static let schemaKeywords = [
        "additionalProperties", "unevaluatedProperties", "items", "additionalItems", "unevaluatedItems", "contains", "propertyNames", "not", "if", "then",
        "else", "contentSchema",
    ]
    /// Keywords whose value is an object of schemas.
    static let schemaMapKeywords = ["properties", "patternProperties", "$defs", "definitions", "dependentSchemas"]
    /// Keywords whose value is an array of schemas. Before 2020-12, `items` could be one.
    static let schemaListKeywords = ["prefixItems", "allOf", "anyOf", "oneOf", "items"]
    static let metaschemaURI = "https://json-schema.org/draft/2020-12/schema"

    /// A schema in one file, or in text.
    public init(tree: JSONTree) { self.init(SchemaPart(address: Self.unnamedAddress, file: nil, tree: tree)) }

    /// - Parameters:
    ///   - others: The other files it refers to, directly or not.
    ///   - missing: Why files that it refers to aren't among them, by their addresses.
    public init(_ main: SchemaPart, others: [SchemaPart] = [], missing: [URL: MissingPart] = [:]) {
        parts = [main] + others
        let (tree, offsets) = main.tree.joined(with: others.map(\.tree))
        self.tree = tree
        starts = [JSONTree.root] + offsets
        let declared = tree.child(JSONTree.root, key: "$schema").flatMap(tree.string)
        dialect = SchemaDialect(uri: declared)
        var index = ReferenceIndex(tree: tree)
        index.build(Array(zip(parts, starts)))
        schemas = index.schemas.sorted()
        targets = index.targets
        resources = index.resources
        unresolvedReferences = index.unresolved.map { node, address in
            UnresolvedReference(node: node, address: address, missing: address.flatMap { index.resources[$0.absoluteString] == nil ? missing[$0] : nil })
        }.sorted { $0.node < $1.node }
        loopingReference = index.findLoop()
    }

    static var unnamedAddress: URL { SchemaPart.unnamed }

    /// The first file, which is the one the schema starts with.
    public var main: JSONTree { parts[0].tree }

    /// Which of ``parts`` a value is in, and which value of that file it is.
    public func place(of node: Node) -> (part: Int, node: Node) {
        let part = max(starts.partitioningIndex { $0 > node } - 1, 0)
        return (part, node - starts[part])
    }

    /// A value of one of ``parts``, in ``tree``.
    public func node(_ node: Node, inPart part: Int) -> Node { starts[part] + node }

    /// The schemas in one of ``parts``, as that file's own values.
    func schemas(inPart part: Int) -> [Node] {
        let start = starts[part]
        let end = start + parts[part].tree.count
        return schemas[schemas.partitioningIndex { $0 >= start }..<schemas.partitioningIndex { $0 >= end }].map { $0 - start }
    }

    /// The file a value is in, if it isn't the first.
    public func otherPart(of node: Node) -> SchemaPart? {
        let part = place(of: node).part
        return part == 0 ? nil : parts[part]
    }

    /// The file with an address.
    func part(at address: URL) -> SchemaPart? { resources[address.absoluteString].map { parts[place(of: $0).part] } }

    /// The addresses of files that aren't here, and why, in the order they're referred to.
    public var missingParts: [(address: URL, reason: MissingPart?)] {
        var seen = Set<URL>()
        return unresolvedReferences.compactMap { reference in
            guard let address = reference.address, resources[address.absoluteString] == nil, seen.insert(address).inserted else { return nil }
            return (address, reference.missing)
        }
    }

    /// Whether a document is a schema rather than data. A document can name its own schema in
    /// `$schema` too, so only published drafts count.
    public static func looksLikeSchema(_ tree: JSONTree, fileName: String? = nil) -> Bool {
        guard tree.kind(JSONTree.root) == .object else { return false }
        func value(_ key: String) -> Node? { tree.child(JSONTree.root, key: key) }
        if let declared = value("$schema").flatMap(tree.string) { return declared.contains("json-schema.org/draft") }
        if let fileName = fileName?.lowercased(), fileName.hasSuffix(".schema.json") || fileName.hasSuffix(".jsonschema") { return true }
        let hasType = value("type").flatMap(tree.string).map(types.contains) ?? false
        let hasStructure = ["properties", "$defs", "definitions"].contains { key in
            value(key).map { container in
                tree.kind(container) == .object && tree.children(container).allSatisfy { [.object, .boolean].contains(tree.kind($0)) }
            } ?? false
        }
        return hasType && (hasStructure || value("items").map { tree.kind($0) == .object } ?? false)
    }

    /// Whether this is some other JSON, such as a package.json, that means nothing as a schema.
    ///
    /// JSON Schema ignores keys it doesn't define, so a schema without rules allows everything. That's
    /// what `{}` is for, and what a schema with only a title does. But with keys of its own and nothing
    /// that could be a rule, a file wasn't written as a schema.
    var isOtherJSON: Bool { Self.isOtherJSON(main) }

    static func isOtherJSON(_ tree: JSONTree) -> Bool {
        guard tree.kind(JSONTree.root) == .object else { return false }
        var hasOtherKeys = false
        for member in tree.children(JSONTree.root) {
            let key = tree.key(member) ?? ""
            switch key {
            // Other JSON has these too, with other values.
            case "type":
                let names = tree.kind(member) == .array ? Array(tree.children(member)) : [member]
                if names.contains(where: { tree.string($0).map(types.contains) ?? false }) { return false }
            case "items": if [.object, .boolean].contains(tree.kind(member)) { return false }
            case "id", "title", "description", "default", "examples", "format", "deprecated", "readOnly", "writeOnly", "dependencies": break
            case _ where StandardKeywords.all.contains(key): return false
            default: if !key.hasPrefix("x-") { hasOtherKeys = true }
            }
        }
        return hasOtherKeys
    }

    private static let types: Set = ["object", "array", "string", "number", "integer", "boolean", "null"]

    public var title: String? { keyword("title", in: JSONTree.root).flatMap(tree.string) }

    func keyword(_ name: String, in schema: Node) -> Node? { tree.child(schema, key: name) }

    /// The place a pointer leads to from the file or schema with an address, or from the top.
    public func node(atPointer pointer: String, in resource: String?) -> Node? {
        guard let resource else { return tree.node(atPointer: pointer) }
        guard var node = resources[resource] else { return nil }
        for token in JSONPath.tokens(ofPointer: pointer) {
            guard let child = tree.child(node, token: token) else { return nil }
            node = child
        }
        return node
    }

    /// The keyword at a place, as a rule.
    func rule(at node: Node, keyword: String) -> Problem.Rule {
        let place = place(of: node)
        let part = parts[place.part]
        return Problem.Rule(
            keyword: keyword, pointer: part.tree.path(place.node).pointer, resource: place.part == 0 ? nil : part.address.absoluteString, isStandard: false)
    }

    /// The place a rule is at.
    public func node(of rule: Problem.Rule) -> Node? { node(atPointer: rule.pointer, in: rule.resource) }

    /// Whether an address is of the first file, so that pointers are from its top.
    func isMain(_ resource: String) -> Bool { resources[resource] == JSONTree.root }

    /// Where a schema's `$ref` leads, if it has one that resolves.
    public func target(of schema: Node) -> Node? { targets[schema] }

    /// The innermost schema that contains `node`.
    public func schema(containing node: Node) -> Node {
        let known = schemas
        var current = node
        while true {
            let position = known.partitioningIndex { $0 >= current }
            if position < known.count, known[position] == current { return current }
            guard let parent = tree.parent(current) else { return JSONTree.root }
            current = parent
        }
    }

    /// A schema and everything that applies to the same values along with it: what its `$ref`
    /// leads to, and the members of `allOf`.
    func facets(of schema: Node) -> [Node] {
        var result: [Node] = []
        var pending = [schema]
        while let current = pending.popLast() {
            guard !result.contains(current), result.count < 64 else { continue }
            result.append(current)
            var next: [Node] = []
            if let target = targets[current] { next.append(target) }
            if let list = keyword("allOf", in: current), tree.kind(list) == .array { next.append(contentsOf: tree.children(list)) }
            pending.append(contentsOf: next.reversed())
        }
        return result
    }

    /// The first of a schema's facets that has `keyword`, and its value.
    func facet(_ keyword: String, of schema: Node) -> Node? {
        for facet in facets(of: schema) {
            if let value = self.keyword(keyword, in: facet) { return value }
        }
        return nil
    }

    /// The schemas that describe the value at `path` of a document, those with the most to say
    /// first. Choices such as `anyOf` contribute all their members.
    public func schemas(describing path: JSONPath) -> [Node] {
        described(applying(at: path))
    }

    /// A pattern that matches the way validating does.
    static func regex(_ pattern: String) -> Regex<AnyRegexOutput>? {
        try? Regex(pattern).matchingSemantics(.unicodeScalar).asciiOnlyDigits().asciiOnlyWordCharacters()
    }

    func step(_ component: JSONPath.Component, from schema: Node) -> [Node] {
        switch component {
        case .key(let key):
            var result: [Node] = []
            if let property = keyword("properties", in: schema).flatMap({ tree.child($0, key: key) }) { result.append(property) }
            if let patterns = keyword("patternProperties", in: schema), tree.kind(patterns) == .object {
                for pattern in tree.children(patterns) {
                    guard let text = tree.key(pattern), let regex = Self.regex(text) else { continue }
                    if key.firstMatch(of: regex) != nil { result.append(pattern) }
                }
            }
            if result.isEmpty, let other = keyword("additionalProperties", in: schema) ?? keyword("unevaluatedProperties", in: schema) { result.append(other) }
            return result
        case .index(let index):
            let prefix = keyword("prefixItems", in: schema)
            if let item = prefix.flatMap({ tree.child($0, at: index) }) { return [item] }
            guard let items = keyword("items", in: schema) else { return [] }
            return tree.kind(items) == .array ? tree.child(items, at: index).map { [$0] } ?? [] : [items]
        }
    }

    /// The schemas a schema applies to the same value: references, combinations and conditions.
    fileprivate static func inPlace(_ schema: Node, tree: JSONTree, target: Node?) -> [Node] {
        guard tree.kind(schema) == .object else { return [] }
        var result = target.map { [$0] } ?? []
        for key in ["allOf", "anyOf", "oneOf"] {
            if let list = tree.child(schema, key: key), tree.kind(list) == .array { result.append(contentsOf: tree.children(list)) }
        }
        for key in ["not", "if", "then", "else"] {
            if let child = tree.child(schema, key: key) { result.append(child) }
        }
        if let map = tree.child(schema, key: "dependentSchemas"), tree.kind(map) == .object { result.append(contentsOf: tree.children(map)) }
        return result
    }

    /// The schemas directly inside a schema, whichever keyword holds them.
    fileprivate static func inside(_ schema: Node, tree: JSONTree) -> [Node] {
        guard tree.kind(schema) == .object else { return [] }
        var result: [Node] = []
        for child in tree.children(schema) {
            guard let key = tree.key(child) else { continue }
            let kind = tree.kind(child)
            if schemaKeywords.contains(key), kind == .object || kind == .boolean {
                result.append(child)
            } else if schemaMapKeywords.contains(key), kind == .object {
                result.append(contentsOf: tree.children(child))
            } else if schemaListKeywords.contains(key), kind == .array {
                result.append(contentsOf: tree.children(child))
            }
        }
        return result
    }

    /// Finds every schema, the names it goes by, and what each reference leads to.
    private struct ReferenceIndex {
        let tree: JSONTree
        var schemas: Set<Node> = []
        var targets: [Node: Node] = [:]
        var unresolved: [(node: Node, address: URL?)] = []

        /// Schemas whose references haven't been followed yet.
        private var pending: [Node] = []
        private var bases: [Node: URL] = [:]
        private(set) var resources: [String: Node] = [:]
        private var anchors: [String: Node] = [:]
        private var dynamicAnchors: [String: [Node]] = [:]
        private var dynamicTargets: [Node: [Node]] = [:]
        init(tree: JSONTree) { self.tree = tree }

        mutating func build(_ parts: [(SchemaPart, Node)]) {
            for (part, root) in parts {
                for address in [part.address] + part.aliases where resources[address.absoluteString] == nil { resources[address.absoluteString] = root }
                visit(root, base: part.address)
            }
            pending = schemas.sorted()
            while let schema = pending.popLast() { resolveReferences(of: schema) }
        }

        private mutating func visit(_ start: Node, base: URL) {
            var pending = [(start, base)]
            while let (schema, inherited) = pending.popLast() {
                guard schemas.insert(schema).inserted else { continue }
                var base = inherited
                if let id = tree.child(schema, key: "$id").flatMap(tree.string), let url = URL(string: id, relativeTo: inherited)?.absoluteURL {
                    base = Self.split(url).base
                    // Of two with the same `$id`, the first counts.
                    if resources[base.absoluteString] == nil { resources[base.absoluteString] = schema }
                }
                bases[schema] = base
                if let name = tree.child(schema, key: "$anchor").flatMap(tree.string) { anchors[base.absoluteString + "#" + name] = schema }
                if let name = tree.child(schema, key: "$dynamicAnchor").flatMap(tree.string) {
                    anchors[base.absoluteString + "#" + name] = schema
                    dynamicAnchors[name, default: []].append(schema)
                }
                for child in SchemaDocument.inside(schema, tree: tree) { pending.append((child, base)) }
            }
        }

        private mutating func resolveReferences(of schema: Node) {
            guard let base = bases[schema] else { return }
            for key in ["$ref", "$dynamicRef"] {
                guard let node = tree.child(schema, key: key), let reference = tree.string(node) else { continue }
                if var target = resolve(reference, base: base) {
                    if key == "$dynamicRef" { target = outermost(target, reference) }
                    if key == "$ref" || targets[schema] == nil { targets[schema] = target }
                    // A reference can lead to a place no keyword does, with more references in it.
                    if !schemas.contains(target), tree.kind(target) == .object || tree.kind(target) == .boolean {
                        let known = schemas
                        visit(target, base: self.base(around: target))
                        pending.append(contentsOf: schemas.subtracting(known))
                    }
                } else if URL(string: reference, relativeTo: base)?.absoluteString.hasPrefix(SchemaDocument.metaschemaURI) != true {
                    unresolved.append((node, URL(string: reference, relativeTo: base).map { Self.split($0.absoluteURL).base }))
                }
                if key == "$dynamicRef", let name = reference.split(separator: "#").last {
                    dynamicTargets[schema] = dynamicAnchors[String(name)] ?? []
                }
            }
        }

        /// The base address of what a value is in, which can be another file than the reference to it.
        private func base(around node: Node) -> URL {
            var current: Node? = node
            while let node = current {
                if let base = bases[node] { return base }
                current = tree.parent(node)
            }
            return SchemaDocument.unnamedAddress
        }

        /// Where a dynamic reference leads. It goes to the outermost schema with the anchor, and validating
        /// always starts at the top.
        private func outermost(_ target: Node, _ reference: String) -> Node {
            guard let name = reference.split(separator: "#").last.map(String.init),
                tree.child(target, key: "$dynamicAnchor").flatMap(tree.string) == name,
                tree.child(JSONTree.root, key: "$dynamicAnchor").flatMap(tree.string) == name
            else { return target }
            return JSONTree.root
        }

        private func resolve(_ reference: String, base: URL) -> Node? {
            guard let url = URL(string: reference, relativeTo: base)?.absoluteURL else { return nil }
            let (document, fragment) = Self.split(url)
            guard let resource = resources[document.absoluteString] else { return nil }
            guard let fragment, !fragment.isEmpty else { return resource }
            if fragment.hasPrefix("/") {
                var node = resource
                for token in JSONPath.tokens(ofPointer: fragment) {
                    guard let child = tree.child(node, token: token) else { return nil }
                    node = child
                }
                return node
            }
            // The file may go by its `$id` instead.
            return anchors[document.absoluteString + "#" + fragment] ?? bases[resource].flatMap { anchors[$0.absoluteString + "#" + fragment] }
        }

        static func split(_ url: URL) -> (base: URL, fragment: String?) {
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return (url, nil) }
            let fragment = components.fragment
            components.fragment = nil
            return (components.url ?? url, fragment)
        }

        /// Follows only the keywords that stay at the same value. A cycle among those never ends.
        func findLoop() -> Node? {
            enum Mark { case visiting, done }
            var marks: [Node: Mark] = [:]
            func edges(_ schema: Node) -> [Node] {
                SchemaDocument.inPlace(schema, tree: tree, target: targets[schema]) + (dynamicTargets[schema] ?? [])
            }
            for start in schemas.sorted() where marks[start] == nil {
                var stack: [(node: Node, edges: [Node])] = [(start, edges(start))]
                marks[start] = .visiting
                while let (node, remaining) = stack.last {
                    guard let next = remaining.first else {
                        marks[node] = .done
                        stack.removeLast()
                        continue
                    }
                    stack[stack.count - 1].edges.removeFirst()
                    switch marks[next] {
                    case .done?: continue
                    case .visiting?:
                        // Point at a reference on the way around.
                        let loop = stack.map(\.node)
                        let start = loop.firstIndex(of: next) ?? 0
                        let culprit = loop[start...].last { tree.child($0, key: "$ref") != nil || tree.child($0, key: "$dynamicRef") != nil } ?? node
                        return tree.child(culprit, key: "$ref") ?? tree.child(culprit, key: "$dynamicRef") ?? culprit
                    case nil:
                        marks[next] = .visiting
                        stack.append((next, edges(next)))
                    }
                }
            }
            return nil
        }
    }
}
