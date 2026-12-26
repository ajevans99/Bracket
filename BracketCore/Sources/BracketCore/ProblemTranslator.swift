import Foundation
import JSONSchema
import OrderedJSON

/// Turns swift-json-schema's results into problems someone can act on: one for each thing to fix,
/// in plain words, with where it is and which rule it breaks.
struct ProblemTranslator {
    let instance: JSONTree
    /// The schema the document was checked with, or `nil` when checking a schema itself.
    let schema: JSONTree?

    private var problems: [Problem] = []
    private var total = 0
    private var resolver: PathResolver

    init(instance: JSONTree, schema: JSONTree?) {
        self.instance = instance
        self.schema = schema
        resolver = PathResolver(tree: instance)
    }

    mutating func report(_ result: ValidationResult, since start: ContinuousClock.Instant) -> ValidationReport {
        for error in result.errors ?? [] {
            for problem in translate(error) { append(problem) }
        }
        problems.sort { ($0.range.lowerBound, $0.id) < ($1.range.lowerBound, $1.id) }
        for index in problems.indices { problems[index].id = index }
        return ValidationReport(problems: problems, total: total, duration: .now - start)
    }

    mutating func add(_ message: String, at node: JSONTree.Node, keyword: String) {
        append(
            Problem(
                id: 0, message: message, node: node, path: instance.path(node), range: instance.range(node),
                rule: Problem.Rule(keyword: keyword, pointer: "", isStandard: true)))
    }

    private mutating func append(_ problem: Problem) {
        // Two parts of a schema can make the same demand.
        if problems.last?.message == problem.message, problems.last?.node == problem.node { return }
        total += 1
        guard problems.count < SchemaValidator.problemLimit else { return }
        var problem = problem
        problem.id = total
        problems.append(problem)
    }

    // MARK: Annotations

    mutating func choices(in result: ValidationResult, schema: SchemaDocument) -> AppliedChoices {
        var choices = AppliedChoices(tree: instance, schema: schema)
        for annotation in result.annotations ?? [] where annotation.keyword == ChoiceMarker.keyword {
            guard let choice = annotation.jsonValue.string.flatMap({ Int($0) }) else { continue }
            choices.branches[resolver.node(atPointer: annotation.instanceLocation.jsonPointerString), default: []].append(choice)
        }
        return choices
    }

    mutating func annotations(in result: ValidationResult) -> [ValueAnnotation] {
        var found: [(node: JSONTree.Node, annotation: ValueAnnotation)] = []
        var seen = Set<ValueAnnotation>()
        for annotation in result.annotations ?? [] where !ValueAnnotation.internalKeywords.contains(annotation.keyword) {
            let node = resolver.node(atPointer: annotation.instanceLocation.jsonPointerString)
            let json = annotation.jsonValue
            let value = ValueAnnotation(path: instance.path(node), keyword: annotation.keyword, value: json.string ?? (try? json.serialized()) ?? "")
            if seen.insert(value).inserted { found.append((node, value)) }
        }
        // Those for the same value stay in the schema's order.
        let order = found.indices.sorted { (found[$0].node, $0) < (found[$1].node, $1) }
        return order.prefix(SchemaValidator.annotationLimit).map { found[$0].annotation }
    }

    // MARK: Errors

    private mutating func translate(_ error: ValidationError) -> [Problem] {
        let nested = error.errors ?? []
        switch error.keyword {
        case "anyOf", "oneOf":
            guard !nested.isEmpty else { return [problem(error, choiceMessage(error, matchesNone: false))] }
            return translateChoice(error, nested)
        case "required":
            return [problem(error, missingKeys(error) ?? sentence(error))]
        default:
            return nested.isEmpty ? [problem(error, sentence(error))] : nested.flatMap { translate($0) }
        }
    }

    /// When only one option is meant for this kind of value, its problems are the ones to fix.
    /// Otherwise there's one problem, with why each option doesn't fit.
    private mutating func translateChoice(_ error: ValidationError, _ nested: [ValidationError]) -> [Problem] {
        let prefix = error.keywordLocation.jsonPointerString + "/"
        let place = error.instanceLocation.jsonPointerString
        var options: [(name: Substring, errors: [ValidationError])] = []
        for child in nested {
            let location = child.keywordLocation.jsonPointerString
            let name = location.hasPrefix(prefix) ? location.dropFirst(prefix.count).prefix { $0 != "/" } : ""
            if let index = options.firstIndex(where: { $0.name == name }) { options[index].errors.append(child) } else { options.append((name, [child])) }
        }
        func isWrongKind(_ error: ValidationError) -> Bool {
            if ["type", "const", "enum"].contains(error.keyword) { return error.instanceLocation.jsonPointerString == place }
            return error.keyword == "$ref" && (error.errors ?? []).contains(where: isWrongKind)
        }
        func isWrongType(_ error: ValidationError) -> Bool {
            if error.keyword == "type" { return error.instanceLocation.jsonPointerString == place }
            return error.keyword == "$ref" && (error.errors ?? []).contains(where: isWrongType)
        }
        /// Whether an option is for objects marked differently, such as another `"kind"`.
        func hasWrongMarker(_ error: ValidationError) -> Bool {
            if error.keyword == "const" || error.keyword == "enum" {
                let location = error.instanceLocation.jsonPointerString
                return location != place && !location.dropFirst(place.count + 1).contains("/")
            }
            return ["$ref", "properties"].contains(error.keyword) && (error.errors ?? []).contains(where: hasWrongMarker)
        }
        var likely = options.filter { !$0.errors.contains(where: isWrongType) }
        if likely.count > 1 {
            let unmarked = likely.filter { !$0.errors.contains(where: hasWrongMarker) }
            if unmarked.count == 1 { likely = unmarked }
        }
        if likely.count == 1 { return likely[0].errors.flatMap { translate($0) } }
        var choice = problem(error, choiceMessage(error, matchesNone: true))
        choice.alternatives = options.prefix(20).flatMap { $0.errors.prefix(1).flatMap { translate($0).prefix(1) } }
        for index in choice.alternatives.indices { choice.alternatives[index].id = index }
        return [choice]
    }

    private func choiceMessage(_ error: ValidationError, matchesNone: Bool) -> String {
        guard matchesNone else { return "Fits more than one of the allowed options. It must fit exactly one." }
        return "Doesn’t fit any of the \(ruleValue(error).map { $0.tree.childCount($0.node) } ?? 0) allowed options."
    }

    private mutating func problem(_ error: ValidationError, _ message: String) -> Problem {
        let node = resolver.node(atPointer: error.instanceLocation.jsonPointerString)
        let rule = rule(of: error)
        let isUnwantedKey = error.keyword == "boolean" || rule.pointer.contains("/propertyNames")
        let range = isUnwantedKey ? instance.keyRange(node) ?? instance.markedRange(node) : instance.markedRange(node)
        return Problem(id: 0, message: message, node: node, path: instance.path(node), range: range, rule: rule)
    }

    private func rule(of error: ValidationError) -> Problem.Rule {
        let fragment = error.absoluteKeywordLocation?.fragment(percentEncoded: false)
        let isStandard = schema == nil || error.absoluteKeywordLocation?.host() == "json-schema.org"
        return Problem.Rule(
            keyword: error.keyword == "boolean" ? error.keywordLocation.jsonPointerString.split(separator: "/").last.map(String.init) ?? "" : error.keyword,
            pointer: fragment ?? error.keywordLocation.jsonPointerString, isStandard: isStandard)
    }

    /// The value the failed keyword has in its schema.
    private func ruleValue(_ error: ValidationError) -> (tree: JSONTree, node: JSONTree.Node)? {
        let rule = rule(of: error)
        guard let tree = rule.isStandard ? StandardSchemas.tree(for: error.absoluteKeywordLocation) : schema,
            let node = tree.node(atPointer: rule.pointer)
        else { return nil }
        return (tree, node)
    }

    // MARK: Words

    private mutating func missingKeys(_ error: ValidationError) -> String? {
        guard let (tree, node) = ruleValue(error), tree.kind(node) == .array else { return nil }
        let object = resolver.node(atPointer: error.instanceLocation.jsonPointerString)
        let missing = tree.children(node).compactMap(tree.string).filter { instance.child(object, key: $0) == nil }
        guard !missing.isEmpty else { return nil }
        return "Missing \(Self.list(missing.map { "“\($0)”" }, "and"))."
    }

    private mutating func sentence(_ error: ValidationError) -> String {
        let value = ruleValue(error)
        let number = value.map { $0.tree.text($0.node) } ?? ""
        let count = value.flatMap { $0.tree.integer($0.node) }
        func plural(_ word: String) -> String { "\(number) \(word)\(count == 1 ? "" : "s")" }
        switch error.keyword {
        case "type":
            guard let (tree, node) = value else { break }
            let types = tree.string(node).map { [$0] } ?? tree.children(node).compactMap(tree.string)
            let actual = actualKind(error)
            return "Must be \(Self.list(types.map(Self.noun), "or")), not \(actual)."
        case "enum":
            guard let (tree, node) = value else { break }
            let values = tree.children(node).prefix(8).map { Self.inline(tree, $0) }
            let more = tree.childCount(node) - values.count
            return "Must be \(more > 0 ? values.joined(separator: ", ") + ", or one of \(more) more" : Self.list(values, "or"))."
        case "const":
            guard let (tree, node) = value else { break }
            return "Must be \(Self.inline(tree, node))."
        case "minimum": return "Must be at least \(number)."
        case "maximum": return "Must be at most \(number)."
        case "exclusiveMinimum": return "Must be greater than \(number)."
        case "exclusiveMaximum": return "Must be less than \(number)."
        case "multipleOf": return "Must be a multiple of \(number)."
        case "minLength": return count == 1 ? "Can’t be empty." : "Must have at least \(plural("character"))."
        case "maxLength": return "Must have at most \(plural("character"))."
        case "pattern": return value.flatMap { $0.tree.string($0.node) }.map { "Must match the pattern \($0)" } ?? "Must match a pattern."
        case "format": return value.flatMap { $0.tree.string($0.node) }.map { "Must be \(Self.formatNoun($0))." } ?? "Has the wrong format."
        case "minItems": return "Must have at least \(plural("item"))."
        case "maxItems": return "Must have at most \(plural("item"))."
        case "uniqueItems": return "Items can’t repeat."
        case "contains": return "Must contain an item that fits the schema’s “contains” rule."
        case "minContains": return "Must contain at least \(plural("matching item"))."
        case "maxContains": return "Must contain at most \(plural("matching item"))."
        case "minProperties": return "Must have at least \(plural("key"))."
        case "maxProperties": return "Must have at most \(plural("key"))."
        case "dependentRequired":
            guard let (tree, node) = value, tree.kind(node) == .object else { break }
            let object = resolver.node(atPointer: error.instanceLocation.jsonPointerString)
            var sentences: [String] = []
            for trigger in tree.children(node) where instance.child(object, key: tree.key(trigger) ?? "") != nil && tree.kind(trigger) == .array {
                let missing = tree.children(trigger).compactMap(tree.string).filter { instance.child(object, key: $0) == nil }
                guard !missing.isEmpty else { continue }
                sentences.append(
                    "Missing \(Self.list(missing.map { "“\($0)”" }, "and")), which \(missing.count == 1 ? "goes" : "go") with “\(tree.key(trigger) ?? "")”.")
            }
            if !sentences.isEmpty { return sentences.joined(separator: " ") }
        case "not": return "Fits a schema it must not fit."
        case "boolean":
            let location = error.instanceLocation.jsonPointerString
            guard let name = JSONPath.tokens(ofPointer: location).last else { return "No value is allowed here." }
            let isItem = ["items", "unevaluatedItems", "additionalItems"].contains(rule(of: error).keyword)
            return isItem ? "Has more items than allowed." : "“\(name)” isn’t an allowed key."
        case "$ref", "$dynamicRef":
            let reference = value.flatMap { $0.tree.string($0.node) } ?? ""
            return "Couldn’t check this value, because “\(reference)” is in another document."
        default: break
        }
        return error.message.isEmpty ? "Doesn’t follow the “\(error.keyword)” rule." : error.message + (error.message.hasSuffix(".") ? "" : ".")
    }

    private mutating func actualKind(_ error: ValidationError) -> String {
        let node = resolver.node(atPointer: error.instanceLocation.jsonPointerString)
        switch instance.kind(node) {
        case .number: return ruleWantsInteger(error) ? instance.text(node) : "a number"
        case let kind: return Self.noun(String(describing: kind))
        }
    }

    private func ruleWantsInteger(_ error: ValidationError) -> Bool {
        guard let (tree, node) = ruleValue(error) else { return false }
        return tree.string(node) == "integer" || tree.children(node).contains { tree.string($0) == "integer" }
    }

    static func noun(_ type: String) -> String {
        switch type {
        case "object", "array", "integer": "an \(type)"
        case "null": "null"
        case "boolean": "true or false"
        default: "a \(type)"
        }
    }

    private static func formatNoun(_ format: String) -> String {
        switch format {
        case "email": "an email address"
        case "date-time": "a date and time, such as 2026-01-31T09:30:00Z"
        case "date": "a date, such as 2026-01-31"
        case "time": "a time, such as 09:30:00Z"
        case "uri": "a URL"
        case "uri-reference": "a URL or relative path"
        case "uuid": "a UUID"
        case "ipv4": "an IPv4 address"
        case "ipv6": "an IPv6 address"
        case "hostname": "a host name"
        default: "a valid \(format)"
        }
    }

    static func inline(_ tree: JSONTree, _ node: JSONTree.Node) -> String {
        let text = tree.string(node).map { "“\($0)”" } ?? tree.text(node)
        return text.count > 60 ? text.prefix(60) + "…" : text
    }

    static func list(_ items: [String], _ conjunction: String) -> String {
        switch items.count {
        case 0: ""
        case 1: items[0]
        case 2: "\(items[0]) \(conjunction) \(items[1])"
        default: items.dropLast().joined(separator: ", ") + ", \(conjunction) " + items[items.count - 1]
        }
    }
}

/// Finds many values by pointer without walking the same long arrays each time.
private struct PathResolver {
    let tree: JSONTree
    private var members: [JSONTree.Node: [JSONKey: JSONTree.Node]] = [:]
    private var items: [JSONTree.Node: [JSONTree.Node]] = [:]

    init(tree: JSONTree) { self.tree = tree }

    mutating func node(atPointer pointer: String) -> JSONTree.Node {
        var node = JSONTree.root
        for token in JSONPath.tokens(ofPointer: pointer) {
            guard let child = child(of: node, token: token) else { break }
            node = child
        }
        return node
    }

    private mutating func child(of node: JSONTree.Node, token: String) -> JSONTree.Node? {
        guard tree.childCount(node) > 16 else { return tree.child(node, token: token) }
        if tree.kind(node) == .array {
            if items[node] == nil { items[node] = Array(tree.children(node)) }
            guard let index = Int(token), let list = items[node], list.indices.contains(index) else { return nil }
            return list[index]
        }
        if members[node] == nil {
            members[node] = Dictionary(tree.children(node).map { (JSONKey(tree.key($0) ?? ""), $0) }, uniquingKeysWith: { _, last in last })
        }
        return members[node]?[JSONKey(token)]
    }
}

/// Draft 2020-12's own schemas, which swift-json-schema includes, to quote the rules in them.
enum StandardSchemas {
    static func tree(for location: URL?) -> JSONTree? {
        guard let location else { return nil }
        return trees[location.lastPathComponent]
    }

    private static let trees: [String: JSONTree] = {
        let urls = Bundle.jsonSchemaResources.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? []
        return Dictionary(
            urls.compactMap { url in
                (try? Data(contentsOf: url)).flatMap { try? JSONTree.parse(SourceText(utf8: [UInt8]($0))) }
                    .map { (url.deletingPathExtension().lastPathComponent, $0) }
            }, uniquingKeysWith: { first, _ in first })
    }()
}
