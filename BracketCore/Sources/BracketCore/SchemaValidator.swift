import Foundation
import JSONSchema
import OrderedCollections
import OrderedJSON

/// Something wrong with a value: where it is, and the rule it breaks.
public struct Problem: Sendable, Identifiable, Hashable {
    /// The keyword that failed, by its place in a schema.
    public struct Rule: Sendable, Hashable {
        public var keyword: String
        /// A JSON Pointer to the keyword in the schema.
        public var pointer: String
        /// The schema that the pointer starts from, by its `$id`, when that isn't the document's.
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
        /// It's some other JSON.
        case notSchema

        public var errorDescription: String? {
            switch self {
            case .unsupportedDialect(.unknown(let uri)): "This schema uses the dialect “\(uri)”. Bracket validates only with Draft 2020-12."
            case .unsupportedDialect(let dialect): "This schema uses \(dialect.name). Bracket validates only with Draft 2020-12."
            case .notSchema: "This file isn’t a JSON Schema. It has no rules to validate with."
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
        // An external reference fails only where it's used, so the rest of the schema still works.
        let blocking = check.problems.count { $0.rule?.keyword != "$ref" || $0.node == document.loopingReference }
        guard blocking == 0 else { throw Failure.invalid(problems: blocking) }
        self.document = document
        schema = try await LargeStack.run {
            try Schema(
                rawSchema: ChoiceMarker.schemaValue(document),
                context: Context(dialect: .draft2020_12, formatValidators: checksFormats ? DefaultFormatValidators.all : []))
        }
    }

    public func validate(_ tree: JSONTree, listsAnnotations: Bool = false) async throws -> ValidationReport {
        let schema = schema
        let document = document
        return try await LargeStack.run {
            let start = ContinuousClock.now
            let instance = tree.jsonValue()
            try Task.checkCancellation()
            let result = schema.validate(instance)
            var translator = ProblemTranslator(instance: tree, schema: document.tree)
            var report = translator.report(result, since: start)
            if document.hasChoices { report.choices = translator.choices(in: result, schema: document) }
            if listsAnnotations { report.annotations = translator.annotations(in: result) }
            report.duration = .now - start
            return report
        }
    }

    /// Checks a schema against Draft 2020-12's own schema, and its references and patterns. A schema
    /// for another draft isn't checked.
    public static func check(_ document: SchemaDocument) async throws -> ValidationReport {
        guard document.dialect.isSupported else { return ValidationReport(problems: [], total: 0, duration: .zero) }
        return try await LargeStack.run {
            let start = ContinuousClock.now
            let tree = document.tree
            let result = try Dialect.draft2020_12.validateSchema(tree.jsonValue())
            var translator = ProblemTranslator(instance: tree, schema: nil)
            for node in document.unresolvedReferences {
                let reference = tree.string(node) ?? ""
                translator.add(
                    reference.hasPrefix("#")
                        ? "“\(reference)” isn’t in this schema."
                        : "“\(reference)” is in another document. Bracket doesn’t download schemas.", at: node, keyword: "$ref")
            }
            if let node = document.loopingReference {
                translator.add("This reference leads back to itself without moving to another value, so validating would never end.", at: node, keyword: "$ref")
            }
            for schema in document.schemas {
                if let pattern = document.keyword("pattern", in: schema), let text = tree.string(pattern), SchemaDocument.regex(text) == nil {
                    translator.add("This isn’t a valid regular expression.", at: pattern, keyword: "pattern")
                }
                if let patterns = document.keyword("patternProperties", in: schema), tree.kind(patterns) == .object {
                    for pattern in tree.children(patterns) where SchemaDocument.regex(tree.key(pattern) ?? "") == nil {
                        translator.add("This key isn’t a valid regular expression.", at: pattern, keyword: "patternProperties")
                    }
                }
            }
            return translator.report(result, since: start)
        }
    }
}

/// Runs recursive work on a thread with a stack that can hold it. Tasks run on threads with
/// 512 KB, which deeply nested documents overflow.
enum LargeStack {
    private static let size = 128 << 20

    static func run<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let priority = Task.currentPriority
        return try await withCheckedThrowingContinuation { continuation in
            let thread = Thread {
                continuation.resume(with: Result { try autoreleasepool(invoking: work) })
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
