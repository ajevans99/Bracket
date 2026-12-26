import Foundation

/// What Bracket's Shortcuts actions do: text in, text out.
public enum JSONActions {
    /// Why an action couldn't finish, in a sentence for the person who ran it.
    public struct Failure: LocalizedError, Hashable {
        public var message: String
        public var errorDescription: String? { message }
    }

    public struct Validation: Sendable, Hashable {
        public struct Problem: Sendable, Hashable {
            /// Such as `items[1].quantity`, or empty for the top level or text that isn't JSON.
            public var path: String
            public var message: String

            /// The path and the message in a line.
            public var line: String { path.isEmpty ? message : "\(path): \(message)" }
        }

        /// At most ``SchemaValidator/problemLimit``.
        public var problems: [Problem]
        public var total: Int
        /// What the schema says about the values that fit it, at most ``SchemaValidator/annotationLimit``.
        public var annotations: [ValueAnnotation] = []
        public var isValid: Bool { total == 0 }
    }

    public struct Comparison: Sendable, Hashable {
        /// Such as `price: 10 → 12`. At most ``JSONComparison/limit`` in all.
        public var changed: [String] = []
        public var added: [String] = []
        public var removed: [String] = []
        public var total = 0
    }

    /// How to take a new value.
    public enum ValueKind: Sendable, Hashable, CaseIterable {
        /// JSON if it reads as JSON, and text otherwise.
        case automatic
        case text, json
    }

    // MARK: Actions

    /// Checks that text is JSON, and that it fits a schema if there is one.
    public static func validate(_ text: String, schema schemaText: String?, checksFormats: Bool = true) async throws -> Validation {
        let validator: SchemaValidator?
        if let schemaText {
            let document: SchemaDocument
            do {
                document = SchemaDocument(tree: try JSONTree.parse(schemaText))
            } catch let error as JSONSyntaxError {
                throw Failure(message: "The schema isn’t valid JSON. Line \(error.line): \(error.message)")
            }
            validator = try await SchemaValidator(document: document, checksFormats: checksFormats)
        } else {
            validator = nil
        }
        let tree: JSONTree
        do {
            tree = try JSONTree.parse(text)
        } catch let error as JSONSyntaxError {
            return Validation(problems: [.init(path: "", message: "Line \(error.line), column \(error.column): \(error.message)")], total: 1)
        }
        guard let report = try await validator?.validate(tree, listsAnnotations: true) else { return Validation(problems: [], total: 0) }
        return Validation(
            problems: report.problems.map { .init(path: $0.path.expression, message: $0.message) }, total: report.total,
            annotations: report.annotations)
    }

    /// The value at a path: a string's own text, and anything else as JSON. `nil` if nothing's there.
    public static func value(in text: String, at path: String) throws -> String? {
        let tree = try parse(text)
        return tree.node(atTokens: try tokens(path)).map { node in
            tree.string(node) ?? (tree.kind(node).isContainer ? JSONFormatter(style: .pretty(.twoSpaces)).string(tree, node: node) : tree.text(node))
        }
    }

    /// Why nothing is at a path.
    public static func missing(_ path: String, in text: String) -> Failure {
        guard let tree = try? parse(text), let tokens = try? tokens(path) else { return Failure(message: "Nothing is at “\(path)”.") }
        let nearest = tree.nearestNode(atTokens: tokens)
        let place = nearest == JSONTree.root ? "The top level" : "“\(tree.path(nearest).expression)”"
        let count = tree.childCount(nearest)
        switch tree.kind(nearest) {
        case .array: return Failure(message: "Nothing is at “\(path)”. \(place) has \(count) \(count == 1 ? "item" : "items").")
        case .object: return Failure(message: "Nothing is at “\(path)”. \(place) doesn’t have the key “\(tokens[tree.path(nearest).components.count])”.")
        default: return Failure(message: "Nothing is at “\(path)”. \(place) has no values inside it.")
        }
    }

    public static func format(_ text: String, style: JSONFormatter.Style, sortsKeys: Bool) throws -> String {
        try JSONFormatter(style: style, sortsKeys: sortsKeys).format(parse(text)).string
    }

    public static func compare(_ before: String, _ after: String) throws -> Comparison {
        let comparison = try JSONComparison(before: parse(before, name: "The first JSON"), after: parse(after, name: "The second JSON"))
        var result = Comparison(total: comparison.added + comparison.removed + comparison.changed)
        for change in comparison.changes {
            let path = change.path.isRoot ? "Top level" : change.path.expression
            let old = change.before.map { summary(of: $0, in: comparison.before) } ?? ""
            let new = change.after.map { summary(of: $0, in: comparison.after) } ?? ""
            switch change.kind {
            case .changed: result.changed.append("\(path): \(old) → \(new)")
            case .added: result.added.append("\(path): \(new)")
            case .removed: result.removed.append("\(path): \(old)")
            }
        }
        return result
    }

    public static func draftSchema(from text: String, title: String?, requiresKeys: Bool, detectsFormats: Bool) throws -> String {
        var draft = SchemaDraft(title: title)
        draft.requiresKeys = requiresKeys
        draft.detectsFormats = detectsFormats
        return try draft.make(from: parse(text))
    }

    /// Changes the value at a path and leaves everything else as it was written. Adds a key that its
    /// object doesn't have, or an item just past the end of its array.
    public static func set(_ value: String, as kind: ValueKind = .automatic, in text: String, at path: String) throws -> String {
        let tree = try parse(text)
        let tokens = try tokens(path)
        let literal = try literal(value, kind)
        let edit: TextEdit
        if let node = tree.node(atTokens: tokens) {
            edit = tree.replacingValue(node, with: literal)
        } else if let last = tokens.last, let parent = tree.node(atTokens: tokens.dropLast()) {
            switch tree.kind(parent) {
            case .object: edit = tree.appending(literal, key: last, to: parent)
            case .array where Int(last) == tree.childCount(parent) || last == "-": edit = tree.appending(literal, to: parent)
            default: throw missing(path, in: text)
            }
        } else {
            throw missing(path, in: text)
        }
        return tree.source.replacing(edit.range, with: edit.replacement).string
    }

    // MARK: Pieces

    private static func parse(_ text: String, name: String = "The text") throws -> JSONTree {
        do {
            return try JSONTree.parse(text)
        } catch let error as JSONSyntaxError {
            throw Failure(message: "\(name) isn’t valid JSON. Line \(error.line): \(error.message)")
        }
    }

    /// Nothing, `$` and `.` are the top level.
    private static func tokens(_ path: String) throws -> [String] {
        let path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["", "$", ".", "#"].contains(path) { return [] }
        guard let tokens = JSONPath.typedTokens(path) else { throw Failure(message: "“\(path)” isn’t a path. Use one such as items[2].price.") }
        return tokens
    }

    private static func literal(_ value: String, _ kind: ValueKind) throws -> String {
        switch kind {
        case .text: return JSONText.quoted(value)
        case .automatic, .json:
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                _ = try JSONTree.parse(trimmed)
                return trimmed
            } catch let error as JSONSyntaxError {
                guard kind == .json else { return JSONText.quoted(value) }
                throw Failure(message: "The new value isn’t valid JSON. \(error.message)")
            }
        }
    }

    private static func summary(of node: JSONTree.Node, in tree: JSONTree) -> String {
        let count = tree.childCount(node)
        switch tree.kind(node) {
        case .object: return count == 1 ? "1 key" : "\(count) keys"
        case .array: return count == 1 ? "1 item" : "\(count) items"
        default:
            let (text, isTruncated) = tree.source.prefix(of: tree.range(node), limit: 200)
            return isTruncated ? text + "…" : text
        }
    }
}
