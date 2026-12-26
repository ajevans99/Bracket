import Foundation
import JSONSchema
import OrderedJSON

/// What a schema says is inside some text, such as JSON in Base64.
public struct ContentRule: Sendable, Hashable {
    public var mediaType: String?
    public var encoding: String?
    /// The schema's keyword to point at when the content doesn't fit.
    var node: SchemaDocument.Node
    /// The `contentSchema` for JSON inside.
    var schema: SchemaDocument.Node?

    public var isJSON: Bool {
        guard let type = essence else { return false }
        return type == "application/json" || type == "text/json" || type.hasSuffix("+json")
    }

    public var isImage: Bool { essence?.hasPrefix("image/") == true }

    /// Whether what's inside is different from the text itself.
    public var isEncoded: Bool { encoding.map { !["7bit", "8bit", "binary"].contains($0.lowercased()) } ?? false }

    /// The type without parameters such as `charset`.
    private var essence: String? { mediaType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() }
}

/// What was inside some text.
public struct EmbeddedContent: Sendable {
    public enum Value: Sendable {
        case json(JSONTree)
        case text(String)
        case data(Data)
    }

    public var value: Value
    /// How big it is, decoded.
    public var size: Int

    public struct Failure: Error, Sendable, Hashable, LocalizedError {
        public var message: String
        /// Whether the text is wrong, rather than encoded in a way Bracket can't read.
        public var isProblem: Bool
        public var errorDescription: String? { message }
    }

    public init(_ text: String, rule: ContentRule) throws(Failure) {
        let data = try Self.decode(text, rule)
        size = data.count
        if rule.isJSON {
            do {
                value = .json(try JSONTree.parse(SourceText(utf8: [UInt8](data))))
            } catch let error as JSONSyntaxError {
                throw Failure(message: "The JSON inside isn’t valid. Line \(error.line), column \(error.column): \(error.message)", isProblem: true)
            } catch {
                throw Failure(message: "The JSON inside isn’t valid.", isProblem: true)
            }
        } else if let text = String(data: data, encoding: .utf8),
            !text.unicodeScalars.contains(where: { $0.value < 0x20 && !"\t\n\r".unicodeScalars.contains($0) })
        {
            value = .text(text)
        } else {
            value = .data(data)
        }
    }

    private static func decode(_ text: String, _ rule: ContentRule) throws(Failure) -> Data {
        guard rule.isEncoded, let encoding = rule.encoding else { return Data(text.utf8) }
        let name: String
        let data: Data?
        switch encoding.lowercased() {
        case "base64": (name, data) = ("Base64", Data(base64Encoded: String(text.filter { !$0.isWhitespace })))
        case "base64url":
            let standard = text.replacing("-", with: "+").replacing("_", with: "/")
            let digits = standard.prefix { $0 != "=" }
            (name, data) = ("Base64URL", Data(base64Encoded: digits + String(repeating: "=", count: (4 - digits.count % 4) % 4)))
        case "base32": (name, data) = ("Base32", bits(text.uppercased(), alphabet: "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567", width: 5, group: 8))
        case "base16": (name, data) = ("Base16", bits(text.uppercased(), alphabet: "0123456789ABCDEF", width: 4, group: 2))
        default: throw Failure(message: "Bracket can’t decode “\(encoding)”.", isProblem: false)
        }
        guard let data else { throw Failure(message: "This isn’t valid \(name).", isProblem: true) }
        return data
    }

    private static func bits(_ text: String, alphabet: String, width: Int, group: Int) -> Data? {
        guard text.utf8.count.isMultiple(of: group) else { return nil }
        let values = Dictionary(uniqueKeysWithValues: alphabet.utf8.enumerated().map { ($1, $0) })
        var digits = text.utf8[...]
        if group > 2 { while digits.last == UInt8(ascii: "=") { digits.removeLast() } }
        var data = Data(capacity: digits.count * width / 8)
        var (buffer, count) = (0, 0)
        for digit in digits {
            guard let value = values[digit] else { return nil }
            buffer = (buffer << width | value) & 0xFFFF
            count += width
            if count >= 8 {
                count -= 8
                data.append(UInt8(truncatingIfNeeded: buffer >> count))
            }
        }
        return data
    }
}

extension SchemaDocument {
    public var describesContent: Bool { schemas.contains { keyword("contentMediaType", in: $0) != nil || keyword("contentEncoding", in: $0) != nil } }

    /// What the schemas that apply to some text say is inside it.
    public func contentRule(in schemas: [Node]) -> ContentRule? {
        let type = schemas.first { keyword("contentMediaType", in: $0) != nil }
        let encoding = schemas.first { keyword("contentEncoding", in: $0) != nil }
        guard let node = type.flatMap({ keyword("contentMediaType", in: $0) }) ?? encoding.flatMap({ keyword("contentEncoding", in: $0) }) else { return nil }
        return ContentRule(
            mediaType: type.flatMap { keyword("contentMediaType", in: $0) }.flatMap(tree.string),
            encoding: encoding.flatMap { keyword("contentEncoding", in: $0) }.flatMap(tree.string),
            // Without a type beside it, `contentSchema` has no meaning.
            node: node, schema: type.flatMap { keyword("contentSchema", in: $0) })
    }

    /// Checks what's inside text: that it decodes, that JSON is valid, and that it fits its
    /// `contentSchema`. Draft 2020-12 leaves this to the app, so none of it makes a document invalid.
    public func contentProblems(in tree: JSONTree, _ contents: [(node: JSONTree.Node, rule: ContentRule)], checksFormats: Bool) async throws -> [Problem] {
        guard !contents.isEmpty, dialect.isSupported else { return [] }
        return try await LargeStack.run {
            var schemas: [Node: ContentSchema?] = [:]
            var problems: [Problem] = []
            for (node, rule) in contents {
                try Task.checkCancellation()
                guard problems.count < SchemaValidator.problemLimit else { break }
                func add(_ message: String, rule: Problem.Rule, alternatives: [Problem] = []) {
                    problems.append(
                        Problem(
                            id: problems.count, message: message, node: node, path: tree.path(node), range: tree.range(node), rule: rule,
                            alternatives: alternatives))
                }
                do {
                    guard case .json(let content) = try EmbeddedContent(tree.string(node) ?? "", rule: rule).value, let schema = rule.schema else { continue }
                    if schemas[schema] == nil { schemas[schema] = .some(ContentSchema(schema, in: self, checksFormats: checksFormats)) }
                    for problem in (schemas[schema] ?? nil)?.problems(in: content) ?? [] {
                        guard let broken = problem.rule else { continue }
                        let place = problem.path.isRoot ? "" : "\(problem.path.expression): "
                        add(
                            "In the JSON inside, \(place.isEmpty ? "the top level: " : place)\(problem.message)", rule: broken,
                            alternatives: problem.alternatives)
                    }
                } catch let failure as EmbeddedContent.Failure {
                    guard failure.isProblem else { continue }
                    let keyword = self.tree.key(rule.node) ?? ""
                    add(failure.message, rule: Problem.Rule(keyword: keyword, pointer: self.tree.path(rule.node).pointer, isStandard: false))
                }
            }
            return problems
        }
    }
}

/// A `contentSchema`, ready to validate with.
///
/// Its references lead to places in the whole schema, so it's used through a small schema that
/// holds the whole one and refers to it.
private struct ContentSchema {
    private static let prefix = "/$defs/document"
    let schema: Schema
    let tree: JSONTree

    init?(_ node: SchemaDocument.Node, in document: SchemaDocument, checksFormats: Bool) {
        let id = document.tree.child(JSONTree.root, key: "$id").flatMap(document.tree.string) ?? "https://bracket.invalid/schema"
        var components = URLComponents(string: id)
        components?.fragment = document.tree.path(node).pointer
        guard let reference = components?.string else { return nil }
        let whole = document.tree.jsonValue(JSONTree.root) { node, object in if node == JSONTree.root { object["$id"] = .string(id) } }
        let wrapper = JSONValue.object(["$ref": .string(reference), "$defs": .object(["document": whole])])
        guard let text = try? wrapper.serialized(), let tree = try? JSONTree.parse(text),
            let schema = try? Schema(
                rawSchema: wrapper, context: Context(dialect: .draft2020_12, formatValidators: checksFormats ? DefaultFormatValidators.all : []))
        else { return nil }
        self.schema = schema
        self.tree = tree
    }

    func problems(in content: JSONTree) -> [Problem] {
        var translator = ProblemTranslator(instance: content, schema: tree)
        func inOriginal(_ problem: Problem) -> Problem {
            var problem = problem
            if let pointer = problem.rule?.pointer, pointer.hasPrefix(Self.prefix) { problem.rule?.pointer = String(pointer.dropFirst(Self.prefix.count)) }
            return problem
        }
        return translator.report(schema.validate(content.jsonValue()), since: .now).problems.map(inOriginal)
    }
}
