import Foundation
import JSONSchema
import OrderedJSON

/// Turns swift-json-schema's results into problems someone can act on: one for each thing to fix,
/// in plain words, with where it is and which rule it breaks.
struct ProblemTranslator {
    let instance: JSONTree
    /// The schema the document was checked with, or `nil` when checking a schema itself.
    let schema: SchemaDocument?

    private var problems: [Problem] = []
    private var total = 0
    private var lastIdentity: String?
    private var resolver: PathResolver

    init(instance: JSONTree, schema: SchemaDocument?) {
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

    private struct Translated {
        var problem: Problem
        var identity: String
    }

    mutating func add(_ message: String, at node: JSONTree.Node, keyword: String) {
        append(
            Translated(
                problem: Problem(
                    id: 0, message: message, node: node, path: instance.path(node), range: instance.range(node),
                    rule: Problem.Rule(keyword: keyword, pointer: "", isStandard: true)),
                identity: message))
    }

    private mutating func append(_ translated: Translated) {
        // Two parts of a schema can make the same demand.
        if lastIdentity == translated.identity, problems.last?.node == translated.problem.node { return }
        total += 1
        guard problems.count < SchemaValidator.problemLimit else { return }
        var problem = translated.problem
        problem.id = total
        problems.append(problem)
        lastIdentity = translated.identity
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

    private mutating func translate(_ error: ValidationError) -> [Translated] {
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
    private mutating func translateChoice(_ error: ValidationError, _ nested: [ValidationError]) -> [Translated] {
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
        choice.problem.alternatives = options.prefix(20).flatMap { $0.errors.prefix(1).flatMap { translate($0).prefix(1).map(\.problem) } }
        for index in choice.problem.alternatives.indices { choice.problem.alternatives[index].id = index }
        return [choice]
    }

    private func choiceMessage(_ error: ValidationError, matchesNone: Bool) -> CoreStrings.Message {
        guard matchesNone else { return CoreStrings.message("Fits more than one of the allowed options. It must fit exactly one.") }
        return CoreStrings.message(
            "Doesn’t fit any of the %@ allowed options.", .init(verbatim: String(ruleValue(error).map { $0.tree.childCount($0.node) } ?? 0)))
    }

    private mutating func problem(_ error: ValidationError, _ message: CoreStrings.Message) -> Translated {
        let node = resolver.node(atPointer: error.instanceLocation.jsonPointerString)
        let rule = rule(of: error)
        let isUnwantedKey = error.keyword == "boolean" || rule.pointer.contains("/propertyNames")
        let range = isUnwantedKey ? instance.keyRange(node) ?? instance.markedRange(node) : instance.markedRange(node)
        let isUnchecked = ["$ref", "$dynamicRef"].contains(error.keyword) && (error.errors ?? []).isEmpty
        return Translated(
            problem: Problem(id: 0, message: message.localized, node: node, path: instance.path(node), range: range, rule: rule, isUnchecked: isUnchecked),
            identity: message.english)
    }

    private func rule(of error: ValidationError) -> Problem.Rule {
        let fragment = error.absoluteKeywordLocation?.fragment(percentEncoded: false)
        let resource = error.absoluteKeywordLocation.map { String($0.absoluteString.prefix { $0 != "#" }) }
        // A schema can refer to JSON Schema's own without having it among its files.
        let isStandard = schema.map { $0.node(atPointer: "", in: resource) == nil && error.absoluteKeywordLocation?.host() == "json-schema.org" } ?? true
        return Problem.Rule(
            keyword: error.keyword == "boolean" ? error.keywordLocation.jsonPointerString.split(separator: "/").last.map(String.init) ?? "" : error.keyword,
            pointer: fragment ?? error.keywordLocation.jsonPointerString,
            resource: isStandard ? resource : resource.flatMap { schema?.isMain($0) == true ? nil : $0 }, isStandard: isStandard)
    }

    /// The value the failed keyword has in its schema.
    private func ruleValue(_ error: ValidationError) -> (tree: JSONTree, node: JSONTree.Node)? {
        let rule = rule(of: error)
        if rule.isStandard {
            guard let tree = StandardSchema.tree(for: error.absoluteKeywordLocation), let node = tree.node(atPointer: rule.pointer) else { return nil }
            return (tree, node)
        }
        return schema.flatMap { schema in schema.node(of: rule).map { (schema.tree, $0) } }
    }

    // MARK: Words

    private mutating func missingKeys(_ error: ValidationError) -> CoreStrings.Message? {
        guard let (tree, node) = ruleValue(error), tree.kind(node) == .array else { return nil }
        let object = resolver.node(atPointer: error.instanceLocation.jsonPointerString)
        let missing = tree.children(node).compactMap(tree.string).filter { instance.child(object, key: $0) == nil }
        guard !missing.isEmpty else { return nil }
        return CoreStrings.message("Missing %@.", Self.diagnosticList(missing.map { .init(verbatim: "“\($0)”") }, isAnd: true))
    }

    private mutating func sentence(_ error: ValidationError) -> CoreStrings.Message {
        let value = ruleValue(error)
        let number = CoreStrings.Message(verbatim: value.map { $0.tree.text($0.node) } ?? "")
        let count = value.flatMap { $0.tree.integer($0.node) }
        switch error.keyword {
        case "type":
            guard let (tree, node) = value else { break }
            let types = tree.string(node).map { [$0] } ?? tree.children(node).compactMap(tree.string)
            let actual = actualKind(error)
            return CoreStrings.message("Must be %@, not %@.", Self.diagnosticList(types.map(Self.diagnosticNoun)), actual)
        case "enum":
            guard let (tree, node) = value else { break }
            let values = tree.children(node).prefix(8).map { CoreStrings.Message(verbatim: Self.inline(tree, $0)) }
            let more = tree.childCount(node) - values.count
            let options =
                more > 0
                ? CoreStrings.message("%@, or one of %@ more", Self.diagnosticJoin(values), .init(verbatim: String(more)))
                : Self.diagnosticList(values)
            return CoreStrings.message("Must be %@.", options)
        case "const":
            guard let (tree, node) = value else { break }
            return CoreStrings.message("Must be %@.", .init(verbatim: Self.inline(tree, node)))
        case "minimum": return CoreStrings.message("Must be at least %@.", number)
        case "maximum": return CoreStrings.message("Must be at most %@.", number)
        case "exclusiveMinimum": return CoreStrings.message("Must be greater than %@.", number)
        case "exclusiveMaximum": return CoreStrings.message("Must be less than %@.", number)
        case "multipleOf": return CoreStrings.message("Must be a multiple of %@.", number)
        case "minLength":
            return count == 1 ? CoreStrings.message("Can’t be empty.") : CoreStrings.message("Must have at least %@ characters.", number)
        case "maxLength":
            return CoreStrings.message(count == 1 ? "Must have at most %@ character." : "Must have at most %@ characters.", number)
        case "pattern":
            return value.flatMap { $0.tree.string($0.node) }.map { CoreStrings.message("Must match the pattern %@", .init(verbatim: $0)) }
                ?? CoreStrings.message("Must match a pattern.")
        case "format":
            return value.flatMap { $0.tree.string($0.node) }.map { CoreStrings.message("Must be %@.", Self.formatNoun($0)) }
                ?? CoreStrings.message("Has the wrong format.")
        case "minItems":
            return CoreStrings.message(count == 1 ? "Must have at least %@ item." : "Must have at least %@ items.", number)
        case "maxItems":
            return CoreStrings.message(count == 1 ? "Must have at most %@ item." : "Must have at most %@ items.", number)
        case "uniqueItems": return CoreStrings.message("Items can’t repeat.")
        case "contains": return CoreStrings.message("Must contain an item that fits the schema’s “contains” rule.")
        case "minContains":
            return CoreStrings.message(count == 1 ? "Must contain at least %@ matching item." : "Must contain at least %@ matching items.", number)
        case "maxContains":
            return CoreStrings.message(count == 1 ? "Must contain at most %@ matching item." : "Must contain at most %@ matching items.", number)
        case "minProperties":
            return CoreStrings.message(count == 1 ? "Must have at least %@ key." : "Must have at least %@ keys.", number)
        case "maxProperties":
            return CoreStrings.message(count == 1 ? "Must have at most %@ key." : "Must have at most %@ keys.", number)
        case "dependentRequired":
            guard let (tree, node) = value, tree.kind(node) == .object else { break }
            let object = resolver.node(atPointer: error.instanceLocation.jsonPointerString)
            var sentences: [CoreStrings.Message] = []
            for trigger in tree.children(node) where instance.child(object, key: tree.key(trigger) ?? "") != nil && tree.kind(trigger) == .array {
                let missing = tree.children(trigger).compactMap(tree.string).filter { instance.child(object, key: $0) == nil }
                guard !missing.isEmpty else { continue }
                sentences.append(
                    CoreStrings.message(
                        missing.count == 1 ? "Missing %@, which goes with “%@”." : "Missing %@, which go with “%@”.",
                        Self.diagnosticList(missing.map { .init(verbatim: "“\($0)”") }, isAnd: true), .init(verbatim: tree.key(trigger) ?? "")))
            }
            if !sentences.isEmpty {
                return CoreStrings.join(sentences, separator: " ")
            }
        case "not": return CoreStrings.message("Fits a schema it must not fit.")
        case "boolean":
            let location = error.instanceLocation.jsonPointerString
            guard let name = JSONPath.tokens(ofPointer: location).last else { return CoreStrings.message("No value is allowed here.") }
            let isItem = ["items", "unevaluatedItems", "additionalItems"].contains(rule(of: error).keyword)
            return isItem
                ? CoreStrings.message("Has more items than allowed.")
                : CoreStrings.message("“%@” isn’t an allowed key.", .init(verbatim: name))
        case "$ref", "$dynamicRef":
            guard let schema, let value, let reference = schema.unresolvedReference(at: value.node) else { break }
            // Reference explanation still has its own English-only fallback.
            return .init(verbatim: "Not checked. " + schema.explanation(of: reference, isShort: true))
        default: break
        }
        return error.message.isEmpty
            ? CoreStrings.message("Doesn’t follow the “%@” rule.", .init(verbatim: error.keyword))
            : .init(verbatim: error.message + (error.message.hasSuffix(".") ? "" : "."))
    }

    private mutating func actualKind(_ error: ValidationError) -> CoreStrings.Message {
        let node = resolver.node(atPointer: error.instanceLocation.jsonPointerString)
        switch instance.kind(node) {
        case .number: return ruleWantsInteger(error) ? .init(verbatim: instance.text(node)) : CoreStrings.message("a number")
        case let kind: return Self.diagnosticNoun(String(describing: kind))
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

    private static func diagnosticNoun(_ type: String) -> CoreStrings.Message {
        switch type {
        case "object": CoreStrings.message("an object")
        case "array": CoreStrings.message("an array")
        case "integer": CoreStrings.message("an integer")
        case "null": CoreStrings.message("null")
        case "boolean": CoreStrings.message("true or false")
        case "string": CoreStrings.message("a string")
        case "number": CoreStrings.message("a number")
        default: CoreStrings.message("a %@", .init(verbatim: type))
        }
    }

    private static func formatNoun(_ format: String) -> CoreStrings.Message {
        switch format {
        case "email": CoreStrings.message("an email address")
        case "date-time": CoreStrings.message("a date and time, such as 2026-01-31T09:30:00Z")
        case "date": CoreStrings.message("a date, such as 2026-01-31")
        case "time": CoreStrings.message("a time, such as 09:30:00Z")
        case "uri": CoreStrings.message("a URL")
        case "uri-reference": CoreStrings.message("a URL or relative path")
        case "uuid": CoreStrings.message("a UUID")
        case "ipv4": CoreStrings.message("an IPv4 address")
        case "ipv6": CoreStrings.message("an IPv6 address")
        case "hostname": CoreStrings.message("a host name")
        default: CoreStrings.message("a valid %@", .init(verbatim: format))
        }
    }

    private static func diagnosticJoin(_ items: [CoreStrings.Message]) -> CoreStrings.Message {
        CoreStrings.join(items, separator: ", ")
    }

    private static func diagnosticList(_ items: [CoreStrings.Message], isAnd: Bool = false) -> CoreStrings.Message {
        switch items.count {
        case 0: .init(verbatim: "")
        case 1: items[0]
        case 2: CoreStrings.message(isAnd ? "%@ and %@" : "%@ or %@", items[0], items[1])
        default: CoreStrings.message(isAnd ? "%@, and %@" : "%@, or %@", diagnosticJoin(Array(items.dropLast())), items[items.count - 1])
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
