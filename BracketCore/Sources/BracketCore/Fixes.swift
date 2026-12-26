import Foundation

/// A change that puts something right.
public struct Fix: Sendable, Hashable, Identifiable {
    /// What it does, as a button says it: “Change to “shipped””.
    public var title: String
    public var edit: TextEdit

    public init(title: String, edit: TextEdit) {
        self.title = title
        self.edit = edit
    }

    public var id: Self { self }
}

/// A problem with everything that's needed to find a way out of it.
struct FixRequest {
    var problem: Problem
    var document: JSONTree
    var schema: SchemaDocument
    /// The value the broken keyword has in the schema, such as the list for `enum`.
    var rule: JSONTree.Node
    var indent: JSONFormatter.Indent
}

/// Knows what to do about some of the rules a value can break.
///
/// To offer a new fix, add a type here and to ``Fixer/providers``. It only has to look at the request and
/// say what would change: where fixes are shown, undone and kept up to date is the same for all of them.
protocol FixProvider: Sendable {
    /// The keywords it can help with.
    var keywords: Set<String> { get }
    /// The best first. Empty if there's nothing sensible to do.
    func fixes(for request: FixRequest) -> [Fix]
}

public enum Fixer {
    static let limit = 4
    static let providers: [any FixProvider] = [AllowedValueFixes(), MissingKeyFixes(), UnknownKeyFixes(), TypeFixes()]

    private static let byKeyword: [String: [any FixProvider]] = providers.reduce(into: [:]) { result, provider in
        for keyword in provider.keywords { result[keyword, default: []].append(provider) }
    }

    /// What would fix a problem, if anything would.
    ///
    /// - Parameters:
    ///   - document: The text the problem was found in. The fixes are for it as it is there.
    ///   - schema: What it was validated with, or `nil` for a schema checked against JSON Schema itself.
    public static func fixes(for problem: Problem, in document: JSONTree, schema: SchemaDocument?, indent: JSONFormatter.Indent = .twoSpaces) -> [Fix] {
        guard let rule = problem.rule, let providers = byKeyword[rule.keyword], problem.node < document.count,
            let schema = rule.isStandard ? StandardSchema.document : schema,
            let node = schema.node(atPointer: rule.pointer, in: rule.resource)
        else { return [] }
        let request = FixRequest(problem: problem, document: document, schema: schema, rule: node, indent: indent)
        var fixes: [Fix] = []
        for fix in providers.flatMap({ $0.fixes(for: request) }) where !fixes.contains(where: { $0.edit == fix.edit }) { fixes.append(fix) }
        return Array(fixes.prefix(limit))
    }
}

/// Changes a value to one that's allowed.
private struct AllowedValueFixes: FixProvider {
    let keywords: Set = ["enum", "const"]

    func fixes(for request: FixRequest) -> [Fix] {
        let schema = request.schema.tree
        let isList = request.problem.rule?.keyword == "enum"
        guard !isList || schema.kind(request.rule) == .array else { return [] }
        let values = isList ? Array(schema.children(request.rule)) : [request.rule]
        let nearest = request.document.string(request.problem.node).flatMap { text in
            Spelling.nearest(to: text, in: values.compactMap(schema.string))
        }
        let ordered = values.filter { nearest != nil && schema.string($0) == nearest } + values.filter { nearest == nil || schema.string($0) != nearest }
        return ordered.prefix(Fixer.limit).map {
            Fix(title: "Change to \(ProblemTranslator.inline(schema, $0))", edit: request.document.replacingValue(request.problem.node, with: schema.text($0)))
        }
    }
}

/// Adds the keys an object must have.
private struct MissingKeyFixes: FixProvider {
    let keywords: Set = ["required", "dependentRequired"]

    func fixes(for request: FixRequest) -> [Fix] {
        let (document, schema, object) = (request.document, request.schema, request.problem.node)
        guard document.kind(object) == .object else { return [] }
        let present = Set(document.children(object).compactMap(document.key))
        let missing = schema.requiredKeys(of: [schema.tree.parent(request.rule) ?? request.rule], with: present)
        guard !missing.isEmpty else { return [] }
        let schemas = schema.applying(at: request.problem.path).possible
        let members = missing.map { key in (key: key, json: schema.placeholder(for: schema.values(.key(key), of: schemas))) }
        let names = missing.count > 2 ? "\(missing.count) Missing Keys" : ProblemTranslator.list(missing.map { "“\($0)”" }, "and")
        return [Fix(title: "Add \(names)", edit: document.appending(members, to: object, indent: request.indent))]
    }
}

/// Renames a key that isn't allowed to the one that was meant, or removes it.
private struct UnknownKeyFixes: FixProvider {
    let keywords: Set = ["additionalProperties", "unevaluatedProperties"]

    func fixes(for request: FixRequest) -> [Fix] {
        let (document, schema, node) = (request.document, request.schema, request.problem.node)
        guard let key = document.key(node), let object = document.parent(node), document.kind(object) == .object else { return [] }
        var fixes: [Fix] = []
        let present = Set(document.children(object).compactMap(document.key))
        let known = schema.keys(for: schema.applying(at: document.path(object)).possible, besides: present).map(\.label)
        if let nearest = Spelling.nearest(to: key, in: known), let edit = document.renamingKey(node, to: nearest) {
            fixes.append(Fix(title: "Rename to “\(nearest)”", edit: edit))
        }
        if let edit = document.removing(node) { fixes.append(Fix(title: "Remove “\(key)”", edit: edit)) }
        return fixes
    }
}

/// Writes a value as the type it should be, when it says the same thing.
private struct TypeFixes: FixProvider {
    let keywords: Set = ["type"]

    func fixes(for request: FixRequest) -> [Fix] {
        let (document, schema, node) = (request.document, request.schema.tree, request.problem.node)
        let types = schema.string(request.rule).map { [$0] } ?? schema.children(request.rule).compactMap(schema.string)
        let text = document.text(node)
        return types.compactMap { type in
            let json: String?
            switch (type, document.kind(node)) {
            case ("string", .number), ("string", .boolean): json = JSONText.quoted(text)
            case ("number", .string), ("integer", .string): json = document.string(node).flatMap { Self.number($0, isWhole: type == "integer") }
            case ("boolean", .string):
                let word = document.string(node)?.lowercased()
                json = word == "true" || word == "false" ? word : nil
            case ("null", .string): json = document.string(node)?.lowercased() == "null" ? "null" : nil
            case ("array", let kind) where kind != .array && kind != .null: json = "[\(text)]"
            default: json = nil
            }
            guard let json else { return nil }
            let shown = json.count > 40 ? json.prefix(40) + "…" : json[...]
            return Fix(title: type == "array" ? "Put in an Array" : "Change to \(shown)", edit: document.replacingValue(node, with: json))
        }
    }

    /// The number that text is, as JSON writes it.
    private static func number(_ text: String, isWhole: Bool) -> String? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard let tree = try? JSONTree.parse(text), tree.kind(JSONTree.root) == .number else { return nil }
        guard isWhole, let point = text.firstIndex(of: ".") else { return text.contains(where: { "eE".contains($0) }) && isWhole ? nil : text }
        return text[text.index(after: point)...].allSatisfy { $0 == "0" } ? String(text[..<point]) : nil
    }
}

/// Finds the word that was meant.
enum Spelling {
    /// The nearest of `words`, if it's near enough to be a slip.
    static func nearest(to word: String, in words: [String]) -> String? {
        let typed = Array(word.lowercased())
        guard !typed.isEmpty, typed.count < 100 else { return nil }
        let limit = max(1, min(typed.count / 3, 3))
        let near = words.compactMap { candidate -> (word: String, distance: Int)? in
            let letters = Array(candidate.lowercased())
            guard abs(letters.count - typed.count) <= limit, candidate != word else { return nil }
            let distance = distance(typed, letters)
            return distance <= limit ? (candidate, distance) : nil
        }
        return near.min { $0.distance < $1.distance }?.word
    }

    /// How many letters to add, remove, change or swap with the next to get from one to the other.
    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
        var beforeLast: [Int] = []
        var last = Array(0...b.count)
        for i in 1...a.count {
            var row = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                row[j] = min(last[j] + 1, row[j - 1] + 1, last[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { row[j] = min(row[j], beforeLast[j - 2] + 1) }
            }
            (beforeLast, last) = (last, row)
        }
        return last[b.count]
    }
}
