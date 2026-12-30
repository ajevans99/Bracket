import Foundation
import JSONSchema
import OrderedCollections
import OrderedJSON
import Synchronization

/// Something wrong with a value: where it is, and the rule it breaks.
public struct Problem: Sendable, Identifiable, Hashable {
    /// The keyword that failed, by its place in a schema.
    public struct Rule: Sendable, Hashable {
        public var keyword: String
        /// A JSON Pointer to the keyword in the schema.
        public var pointer: String
        /// The address of the file or schema that the pointer starts from, when that isn't the top of the
        /// first file.
        public var resource: String?
        /// Whether the rule is part of JSON Schema itself rather than someone's schema.
        public var isStandard: Bool
    }

    public var id: Int
    public var message: String
    public var node: JSONTree.Node
    public var path: JSONPath
    /// The bytes to mark in the text.
    public var range: Range<Int>
    public var rule: Rule?
    /// Whether nothing's known to be wrong, because the rule is in a file that isn't there.
    public var isUnchecked = false
    /// For a value that fits none of several options, why it doesn't fit each.
    public var alternatives: [Problem] = []
}

public struct ValidationReport: Sendable {
    /// In document order, at most ``SchemaValidator/problemLimit``.
    public var problems: [Problem]
    public var total: Int
    public var duration: Duration
    /// Which of the schema's choices each value fits. `nil` if the schema has none.
    public var choices: AppliedChoices?
    /// What the schema says about values that fit it, in document order, if it was asked for. At most
    /// ``SchemaValidator/annotationLimit``.
    public var annotations: [ValueAnnotation] = []

    public var isValid: Bool { total == 0 }
}

/// Validates documents with a schema, using swift-json-schema.
public struct SchemaValidator: Sendable {
    /// Why a schema can't be used to validate.
    public enum Failure: Error, Sendable, Hashable, LocalizedError {
        case unsupportedDialect(SchemaDialect)
        case invalid(problems: Int)
        /// Another file that the schema refers to can't be used.
        case otherFile(name: String, SchemaDialect?, problems: Int)
        /// It's some other JSON.
        case notSchema

        public var errorDescription: String? {
            switch self {
            case .unsupportedDialect(.unknown(let uri)): "This schema uses the dialect “\(uri)”. Bracket validates only with Draft 2020-12."
            case .unsupportedDialect(let dialect): "This schema uses \(dialect.name). Bracket validates only with Draft 2020-12."
            case .notSchema: "This file isn’t a JSON Schema. It has no rules to validate with."
            case .otherFile(let name, let dialect?, _): "“\(name)” uses \(dialect.name). Bracket validates only with Draft 2020-12."
            case .otherFile(let name, nil, let problems):
                problems == 1 ? "“\(name)” has a problem to fix first." : "“\(name)” has \(problems) problems to fix first."
            case .invalid(let problems): problems == 1 ? "This schema has a problem to fix first." : "This schema has \(problems) problems to fix first."
            }
        }
    }

    public static let problemLimit = 1_000
    public static let annotationLimit = 5_000

    public let document: SchemaDocument
    private let schema: Schema

    /// Checks the schema, then prepares it.
    ///
    /// - Parameter checksFormats: Whether `format` is enforced. In Draft 2020-12 it's only a note.
    /// - Throws: ``Failure`` or `CancellationError`.
    public init(document: SchemaDocument, checksFormats: Bool) async throws {
        guard document.dialect.isSupported else { throw Failure.unsupportedDialect(document.dialect) }
        guard !document.isOtherJSON else { throw Failure.notSchema }
        let check = try await Self.check(document)
        // A reference that leads nowhere fails only where it's used, so the rest of the schema still works.
        let loop = document.loopingReference.map(document.place)
        let own = Self.blocking(check) + (loop?.part == 0 ? 1 : 0)
        guard own == 0 else { throw Failure.invalid(problems: own) }
        let counts = try await Self.blockingProblems(document)
        for (index, part) in document.parts.enumerated().dropFirst() {
            let dialect = SchemaDialect(uri: part.tree.child(JSONTree.root, key: "$schema").flatMap(part.tree.string))
            guard dialect.isSupported else { throw Failure.otherFile(name: part.name, dialect, problems: 0) }
            let count = counts[index, default: 0] + (loop?.part == index ? 1 : 0)
            guard count == 0 else { throw Failure.otherFile(name: part.name, nil, problems: count) }
        }
        self.document = document
        schema = try await LargeStack.run { try document.prepared(JSONTree.root, checksFormats: checksFormats) }
    }

    private static func blocking(_ report: ValidationReport) -> Int { report.problems.count { $0.rule?.keyword != "$ref" } }

    /// How many problems files have, by what's in them. A schema is prepared again after each pause in typing,
    /// and most of its files are the same as before.
    private static let known = Mutex<[UInt64: Int]>([:])

    /// Checks every file but the first, several at a time.
    private static func blockingProblems(_ document: SchemaDocument) async throws -> [Int: Int] {
        try await withThrowingTaskGroup(of: (Int, Int).self) { group in
            var counts: [Int: Int] = [:]
            var waiting = Array(document.parts.indices.dropFirst())
            for _ in 0..<min(ProcessInfo.processInfo.activeProcessorCount, waiting.count) {
                let part = waiting.removeLast()
                group.addTask { (part, try await blockingProblems(document, part: part)) }
            }
            while let (part, count) = try await group.next() {
                counts[part] = count
                if let part = waiting.popLast() { group.addTask { (part, try await blockingProblems(document, part: part)) } }
            }
            return counts
        }
    }

    private static func blockingProblems(_ document: SchemaDocument, part: Int) async throws -> Int {
        let hash = FNV.hash(document.parts[part].tree.source.bytes)
        if let count = known.withLock({ $0[hash] }) { return count }
        let count = blocking(try await check(document, part: part))
        known.withLock { known in
            if known.count > 5_000 { known = [:] }
            known[hash] = count
        }
        return count
    }

    public func validate(_ tree: JSONTree, listsAnnotations: Bool = false) async throws -> ValidationReport {
        let schema = schema
        let document = document
        return try await LargeStack.run {
            let start = ContinuousClock.now
            let instance = tree.jsonValue()
            try Task.checkCancellation()
            let result = schema.validate(instance)
            var translator = ProblemTranslator(instance: tree, schema: document)
            var report = translator.report(result, since: start)
            if document.hasChoices { report.choices = translator.choices(in: result, schema: document) }
            if listsAnnotations { report.annotations = translator.annotations(in: result) }
            report.duration = .now - start
            return report
        }
    }

    /// Checks a schema against Draft 2020-12's own schema, and its references and patterns. A schema
    /// for another draft isn't checked.
    ///
    /// - Parameter part: Which of the schema's files to check. Values in the result are that file's own.
    public static func check(_ document: SchemaDocument, part: Int = 0) async throws -> ValidationReport {
        guard document.dialect.isSupported else { return ValidationReport(problems: [], total: 0, duration: .zero) }
        return try await LargeStack.run {
            let start = ContinuousClock.now
            let tree = document.parts[part].tree
            func own(_ node: JSONTree.Node) -> JSONTree.Node? {
                let place = document.place(of: node)
                return place.part == part ? place.node : nil
            }
            let result = try Dialect.draft2020_12.validateSchema(tree.jsonValue())
            var translator = ProblemTranslator(instance: tree, schema: nil)
            for reference in document.unresolvedReferences {
                if let node = own(reference.node) { translator.add(document.explanation(of: reference), at: node, keyword: "$ref") }
            }
            if let node = document.loopingReference.flatMap(own) {
                translator.add("This reference leads back to itself without moving to another value, so validating would never end.", at: node, keyword: "$ref")
            }
            for schema in document.schemas(inPart: part) {
                func keyword(_ name: String) -> JSONTree.Node? { tree.child(schema, key: name) }
                if let pattern = keyword("pattern"), let text = tree.string(pattern), SchemaDocument.regex(text) == nil {
                    translator.add("This isn’t a valid regular expression.", at: pattern, keyword: "pattern")
                }
                if let patterns = keyword("patternProperties"), tree.kind(patterns) == .object {
                    for pattern in tree.children(patterns) where SchemaDocument.regex(tree.key(pattern) ?? "") == nil {
                        translator.add("This key isn’t a valid regular expression.", at: pattern, keyword: "patternProperties")
                    }
                }
            }
            return translator.report(result, since: start)
        }
    }
}

extension SchemaDocument {
    /// Why a reference leads nowhere.
    func explanation(of reference: UnresolvedReference, isShort: Bool = false) -> String {
        let text = tree.string(reference.node) ?? ""
        switch reference.missing {
        case .notFound(let name)?: return "“\(name)” can’t be found."
        case .needsPermission(let file)? where isShort: return "“\(file.lastPathComponent)” needs permission."
        case .needsPermission(let file)?: return "Bracket doesn’t have permission to read “\(file.lastPathComponent)”."
        case .web(let address)? where isShort: return "“\(SchemaPart.name(of: address))” hasn’t been downloaded."
        case .web(let address)?: return "“\(SchemaPart.name(of: address))” is on \(address.host() ?? "the web"), and hasn’t been downloaded."
        case .unusable(let name, let reason)?: return "“\(name)” can’t be used. \(reason)"
        case nil:
            guard !text.hasPrefix("#") else { return "“\(text)” isn’t in this schema." }
            // Nothing looked for it.
            guard let name = reference.address.flatMap({ part(at: $0) })?.name else { return "“\(text)” can’t be found." }
            let place = text.split(separator: "#", maxSplits: 1).last.map { "#" + $0 } ?? text
            return "“\(place)” isn’t in “\(name)”."
        }
    }

    /// Why a schema's reference leads nowhere, if it has one that does.
    public func whyUnresolved(_ schema: Node) -> String? {
        (keyword("$ref", in: schema) ?? keyword("$dynamicRef", in: schema)).flatMap(unresolvedReference).map { explanation(of: $0) }
    }

    /// Why the file that a reference leads to is missing, if it is.
    public func missingPart(at node: Node?) -> MissingPart? { node.flatMap(unresolvedReference)?.missing }

    /// Whether a value is the text of a reference.
    public func isReference(_ node: Node) -> Bool { tree.kind(node) == .string && ["$ref", "$dynamicRef"].contains(tree.key(node)) }

    /// The unresolved reference at a place, if the one there is.
    func unresolvedReference(at node: Node) -> UnresolvedReference? { unresolvedReferences.first { $0.node == node } }

    /// The schema at `node` for swift-json-schema to validate with, along with every file. Recursive, so it
    /// needs a ``LargeStack``.
    func prepared(_ node: Node, checksFormats: Bool) throws -> Schema {
        let markers = ChoiceMarker(self)
        var others: [String: JSONValue] = [:]
        for (index, part) in parts.enumerated() {
            let value = markers.value(of: self.node(JSONTree.root, inPart: index))
            for address in [part.address, part.id].compactMap(\.self) + part.aliases {
                let key = String(address.absoluteString.prefix { $0 != "#" })
                if others[key] == nil { others[key] = value }
            }
        }
        let context = Context(dialect: .draft2020_12, remoteSchema: others, formatValidators: checksFormats ? DefaultFormatValidators.all : [])
        guard node != JSONTree.root else {
            return try Schema(rawSchema: markers.value(of: node), context: context, baseURI: parts[0].address)
        }
        // One further in needs the rest around it for its references, so this only refers to it.
        let place = place(of: node)
        let part = parts[place.part]
        var components = URLComponents(url: part.address, resolvingAgainstBaseURL: true)
        components?.fragment = part.tree.path(place.node).pointer
        return try Schema(rawSchema: .object(["$ref": .string(components?.string ?? "")]), context: context)
    }
}

/// Runs recursive work on a thread with a stack that can hold it. Tasks run on threads with
/// 512 KB, which deeply nested documents overflow.
enum LargeStack {
    private static let size = 128 << 20

    static func run<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let priority = Task.currentPriority
        // This explicitly created thread does not inherit task-local values.
        let language = CoreStrings.language
        return try await withCheckedThrowingContinuation { continuation in
            let thread = Thread {
                continuation.resume(
                    with: Result {
                        try CoreStrings.$language.withValue(language) { try autoreleasepool(invoking: work) }
                    })
            }
            thread.stackSize = size
            thread.qualityOfService = priority >= .userInitiated ? .userInitiated : .utility
            thread.name = "Bracket validation"
            thread.start()
        }
    }
}

extension JSONTree {
    /// The document as a value swift-json-schema can validate. Recursive, so it needs a
    /// ``LargeStack``.
    ///
    /// - Parameter change: Changes an object before it's used.
    func jsonValue(_ node: Node = JSONTree.root, change: ((Node, inout JSONValue.Object) -> Void)? = nil) -> JSONValue {
        switch kind(node) {
        case .object:
            var object = JSONValue.Object(minimumCapacity: childCount(node))
            for child in children(node) { object[JSONKey(key(child) ?? "")] = jsonValue(child, change: change) }
            change?(node, &object)
            return .object(object)
        case .array:
            var array: [JSONValue] = []
            array.reserveCapacity(childCount(node))
            for child in children(node) { array.append(jsonValue(child, change: change)) }
            return .array(array)
        case .string: return .string(string(node) ?? "")
        case .number: return (try? JSONNumberLiteral(text(node))).map(JSONValue.numberLiteral) ?? .null
        case .boolean: return .boolean(boolean(node) ?? false)
        case .null: return .null
        }
    }
}
