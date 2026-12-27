import Foundation
import Testing

@testable import BracketCore

/// Files in memory.
private struct Files: SchemaSource {
    var files: [String: String]
    var downloads: [String: String] = [:]
    var locked: Set<String> = []

    func read(_ file: URL) async -> SchemaFileContents {
        let path = file.path(percentEncoded: false)
        if locked.contains(path) { return .noPermission(isThere: true) }
        guard let text = files[path] else { return .absent }
        do { return .tree(try JSONTree.parse(text)) } catch { return .unusable(reason: "It isn’t valid JSON.") }
    }

    func downloaded(_ address: URL) async -> (tree: JSONTree, file: URL)? {
        let key = SchemaLocator.key(address)
        return downloads[key].flatMap { try? JSONTree.parse($0) }.map { ($0, URL(filePath: "/downloads/\(key.hashValue)")) }
    }

    func files(around file: URL) async -> [String: URL] {
        var found: [String: URL] = [:]
        for (path, text) in files {
            guard let tree = try? JSONTree.parse(text), let id = tree.child(JSONTree.root, key: "$id").flatMap(tree.string).flatMap({ URL(string: $0) }) else {
                continue
            }
            found[SchemaLocator.key(id)] = URL(filePath: path)
        }
        return found
    }

    func collect(_ path: String, sizeLimit: Int = .max) async throws -> SchemaDocument {
        let url = URL(filePath: path)
        let main = SchemaPart(address: url, file: url, tree: try JSONTree.parse(#require(files[path])))
        return try await SchemaCollector.collect(main, from: self, sizeLimit: sizeLimit)
    }
}

@Suite("Schemas in several files")
struct SchemaFilesTests {
    private func messages(_ json: String, _ schema: SchemaDocument) async throws -> [String] {
        let tree = try JSONTree.parse(json)
        return try await SchemaValidator(document: schema, checksFormats: true).validate(tree).problems.map { problem in
            let node = try #require(problem.rule.flatMap(schema.node(of:)))
            let place = schema.place(of: node)
            return "\(problem.path.expression): \(problem.message) \(schema.parts[place.part].name)\(schema.tree.path(node).pointer)"
        }
    }

    private static let shop = Files(files: [
        "/s/order.json": """
        {"properties": {
          "customer": {"$ref": "types/person.json"}, "total": {"$ref": "types/money.json#/$defs/amount"}, "note": {"$ref": "types/money.json#short"}
        }, "$defs": {"amount": {"type": "string"}}}
        """,
        "/s/types/person.json": """
        {"title": "Person", "description": "Who ordered.", "type": "object", "required": ["name"],
         "properties": {"name": {"type": "string"}, "owes": {"$ref": "money.json#/$defs/amount"}, "friend": {"$ref": "#"}, "last": {"$ref": "../order.json"}}}
        """,
        "/s/types/money.json": """
        {"$defs": {"amount": {"type": "number", "minimum": 0}, "short": {"$anchor": "short", "maxLength": 3}}}
        """,
    ])

    @Test func followsReferencesBetweenFiles() async throws {
        let schema = try await Self.shop.collect("/s/order.json")
        #expect(schema.parts.map(\.name) == ["order.json", "person.json", "money.json"])
        #expect(schema.unresolvedReferences.isEmpty)
        #expect(
            try await messages(#"{"customer": {"owes": -1, "friend": {"name": 1, "last": {"total": "x"}}}, "total": -2, "note": "long"}"#, schema) == [
                "customer: Missing “name”. person.json/required", "customer.owes: Must be at least 0. money.json/$defs/amount/minimum",
                "customer.friend.name: Must be text, not a number. person.json/properties/name/type".replacing("text", with: "a string"),
                "customer.friend.last.total: Must be a number, not a string. money.json/$defs/amount/type",
                "total: Must be at least 0. money.json/$defs/amount/minimum", "note: Must have at most 3 characters. money.json/$defs/short/maxLength",
            ])
    }

    @Test func keepsTheFirstFilesPlaces() async throws {
        let schema = try await Self.shop.collect("/s/order.json")
        let main = schema.main
        for node in 0..<main.count {
            #expect(schema.tree.range(node) == main.range(node) && schema.tree.path(node) == main.path(node) && schema.tree.key(node) == main.key(node))
        }
        for (part, file) in schema.parts.enumerated() {
            for node in 0..<file.tree.count {
                let joined = schema.node(node, inPart: part)
                #expect(schema.place(of: joined) == (part, node))
                #expect(schema.tree.text(joined) == file.tree.text(node) && schema.tree.path(joined) == file.tree.path(node))
            }
        }
    }

    @Test func describesValuesFromOtherFiles() async throws {
        let schema = try await Self.shop.collect("/s/order.json")
        let person = try #require(schema.schemas(describing: JSONPath([.key("customer")])).first)
        #expect(schema.summary(of: person).description == "Who ordered.")
        #expect(schema.otherPart(of: person)?.name == "person.json")
        // Through the outline, as deep as the files go.
        let customer = try #require(schema.outlineChildren(of: schema.outlineRoot).first)
        #expect(customer.name == "customer")
        #expect(schema.outlineChildren(of: customer).map(\.name) == ["name", "owes", "friend", "last"])
        #expect(schema.summary(of: customer.node).title == "Person")
        #expect(schema.referenceName(customer.node) == "person")
    }

    /// The `$id`s say where the files would be on the web, and here they're somewhere else.
    @Test(
        arguments: [
            // Beside each other there, so beside each other here.
            ("https://example.com/s/order.json", "address.json", "/p/address.json", nil),
            ("https://example.com/s/order.json", "../common/address.json", "/common/address.json", nil),
            ("https://example.com/s/order", "address", "/p/address.schema.json", nil),
            ("https://example.com/s/order.json", "address.json", "/p/address.json", "http://example.com/s/address.json"),
            // Only its `$id` tells.
            ("https://example.com/s/order.json", "https://other.org/address.json", "/p/address.json", "https://other.org/address.json"),
            ("https://example.com/s/order.json", "https://other.org/v1/address", "/p/lib/a.json", "https://other.org/v1/address"),
            (nil, "https://other.org/v1/address", "/p/lib/a.json", "https://other.org/v1/address#"),
            (nil, "urn:example:address", "/p/a.json", "urn:example:address"),
        ] as [(String?, String, String, String?)])
    func findsFilesByID(_ main: String?, _ reference: String, _ path: String, _ id: String?) async throws {
        let files = Files(files: [
            "/p/order.json": #"{\#(main.map { #""$id": "\#($0)", "# } ?? "")"$ref": "\#(reference)"}"#,
            path: #"{\#(id.map { #""$id": "\#($0)", "# } ?? "")"type": "string"}"#,
        ])
        let schema = try await files.collect("/p/order.json")
        #expect(schema.parts.dropFirst().map(\.file?.path) == [path])
        #expect(try await messages("1", schema).map { $0.contains("Must be a string") } == [true])
    }

    @Test func doesNotTakeAnotherFileForIt() async throws {
        let files = Files(files: [
            "/p/order.json": #"{"$id": "https://example.com/order.json", "allOf": [{"$ref": "https://other.org/address.json"}, {"$ref": "money.json"}]}"#,
            "/p/address.json": #"{"type": "string"}"#, "/p/money.json": #"{"$id": "https://elsewhere.org/money.json"}"#,
        ])
        #expect(try await files.collect("/p/order.json").parts.count == 1)
    }

    /// One file, called two things.
    @Test func readsAFileOnce() async throws {
        let files = Files(files: [
            "/p/a.json": #"{"allOf": [{"$ref": "b.json"}, {"$ref": "https://example.com/b.json#x"}, {"$ref": "b.json#x"}]}"#,
            "/p/b.json": #"{"$id": "https://example.com/b.json", "type": "string", "$defs": {"x": {"$anchor": "x", "maxLength": 2}}}"#,
        ])
        let schema = try await files.collect("/p/a.json")
        #expect(schema.parts.count == 2)
        #expect(schema.unresolvedReferences.isEmpty)
        #expect(try await messages(#""abc""#, schema) == ["\(JSONPath([]).expression): Must have at most 2 characters. b.json/$defs/x/maxLength"])
    }

    @Test func saysWhatIsMissing() async throws {
        let files = Files(
            files: [
                "/p/a.json": """
                {"properties": {
                  "a": {"$ref": "gone.json"}, "b": {"$ref": "locked.json"}, "c": {"$ref": "https://example.com/x/geo.json#/$defs/p"},
                  "d": {"$ref": "bad.json"}, "e": {"$ref": "b.json#/$defs/no"}, "f": {"$ref": "#/$defs/no"}, "g": {"$ref": "list.json"}
                }}
                """,
                "/p/locked.json": "{}", "/p/bad.json": "{", "/p/b.json": "{}", "/p/list.json": "[]",
            ], locked: ["/p/locked.json"])
        let schema = try await files.collect("/p/a.json")
        let explanations = try await SchemaValidator.check(schema).problems.map(\.message)
        #expect(
            explanations == [
                "“gone.json” can’t be found.", "Bracket doesn’t have permission to read “locked.json”.",
                "“geo.json” is on example.com, and hasn’t been downloaded.", "“bad.json” can’t be used. It isn’t valid JSON.",
                "“#/$defs/no” isn’t in “b.json”.", "“#/$defs/no” isn’t in this schema.", "“list.json” can’t be used. It isn’t a JSON Schema.",
            ])
        #expect(schema.missingParts.compactMap(\.reason).count == 5)
        // The rest still works.
        #expect(try await messages(#"{"c": 1}"#, schema).first?.hasPrefix("c: Not checked. “geo.json” hasn’t been downloaded.") == true)
    }

    @Test func leavesOutWhatDoesNotFit() async throws {
        let files = Files(files: [
            "/s/order.json": #"{"properties": {"notes": {"$ref": "long.json"}, "total": {"$ref": "short.json"}}}"#,
            "/s/long.json": #"{"description": "\#(String(repeating: "So much to say. ", count: 20))"}"#, "/s/short.json": #"{"minimum": 0}"#,
        ])
        let schema = try await files.collect("/s/order.json", sizeLimit: 200)
        #expect(schema.parts.map(\.name) == ["order.json", "short.json"])
        #expect(schema.missingParts.map(\.reason) == [.unusable(name: "long.json", reason: "With it, the schema is too big to use here.")])
    }

    @Test func usesDownloads() async throws {
        let files = Files(
            files: ["/p/a.json": #"{"$ref": "http://example.com/x/geo.json"}"#],
            downloads: ["example.com/x/geo.json": #"{"$ref": "point.json"}"#, "example.com/x/point.json": #"{"type": "array"}"#])
        let schema = try await files.collect("/p/a.json")
        #expect(schema.parts.map(\.isDownloaded) == [false, true, true])
        #expect(try await messages("1", schema).map { $0.hasSuffix("Must be an array, not a number. point.json/type") } == [true])
    }

    /// `$vocabulary` is only for schemas that name this one in `$schema`.
    @Test func ignoresVocabularies() async throws {
        let files = Files(
            files: ["/p/a.json": #"{"$ref": "https://example.com/meta"}"#],
            downloads: ["example.com/meta": #"{"$vocabulary": {"https://example.com/vocab": true}, "type": "object", "required": ["a"]}"#])
        #expect(try await messages("{}", files.collect("/p/a.json")).count == 1)
    }

    /// Everything that's downloaded is kept in one folder, so being there doesn't mean anything.
    @Test func looksForADownloadsFilesOnlyOnTheWeb() async throws {
        let files = Files(
            files: ["/downloads/1": #"{"$ref": "b"}"#, "/downloads/2": #"{"$id": "https://example.com/b"}"#],
            downloads: ["example.com/b": "{}"])
        let main = SchemaPart(
            address: try #require(URL(string: "https://example.com/a")), file: URL(filePath: "/downloads/1"), isDownloaded: true,
            tree: try JSONTree.parse(#require(files.files["/downloads/1"])))
        #expect(try await SchemaCollector.collect(main, from: files).parts.map(\.isDownloaded) == [true, true])
    }

    @Test(
        arguments: [
            ("json.example.com", "www.example.com", true), ("example.com", "EXAMPLE.com", true), ("a.b.example.com", "example.com", true),
            ("a.github.io", "b.github.io", false), ("example.com", "badexample.com", false), ("example.com", "example.org", false),
        ])
    func tellsSitesApart(_ host: String, _ other: String, _ expected: Bool) {
        #expect(SchemaLocator.isSameSite(host, other) == expected)
        #expect(SchemaLocator.isSameSite(other, host) == expected)
    }

    @Test func namesTheFileThatCannotBeUsed() async throws {
        func failure(_ other: String) async throws -> String? {
            let schema = try await Files(files: ["/p/a.json": #"{"$ref": "b.json"}"#, "/p/b.json": other]).collect("/p/a.json")
            do {
                _ = try await SchemaValidator(document: schema, checksFormats: true)
                return nil
            } catch { return error.localizedDescription }
        }
        #expect(try await failure(#"{"type": "strin"}"#) == "“b.json” has a problem to fix first.")
        #expect(
            try await failure(#"{"$schema": "http://json-schema.org/draft-07/schema#"}"#)
                == "“b.json” uses Draft 7. Bracket validates only with Draft 2020-12.")
        #expect(try await failure("true") == nil)
        // Around in a circle, through both.
        #expect(try await failure(#"{"allOf": [{"$ref": "a.json"}]}"#) != nil)
    }

    /// What's pointed out after going to a definition.
    @Test(arguments: [("/$defs/a", "\"a\""), ("", "\"Whole\""), ("/allOf/0", "\"First\""), ("/allOf/1", "{")])
    func pointsOutWhatADefinitionIsCalled(_ pointer: String, _ expected: String) throws {
        let tree = try JSONTree.parse(#"{"title": "Whole", "$defs": {"a": {"title": "A"}}, "allOf": [{"title": "First"}, {"type": "string"}]}"#)
        #expect(tree.source.string(in: tree.nameRange(try #require(tree.node(atPointer: pointer)))) == expected)
    }

    /// Choices, conditions and `contentSchema` work the same across files.
    @Test func findsWhichChoiceFits() async throws {
        let files = Files(files: [
            "/p/a.json": #"{"properties": {"pay": {"$ref": "pay.json"}, "raw": {"$ref": "pay.json#/$defs/raw"}}}"#,
            "/p/pay.json": """
            {"oneOf": [
              {"title": "Card", "required": ["card"], "properties": {"card": {"description": "Its number"}}}, {"title": "Cash", "required": ["cash"]}],
             "$defs": {"raw": {"contentMediaType": "application/json", "contentSchema": {"$ref": "#/$defs/size"}}, "size": {"type": "integer"}}}
            """,
        ])
        let schema = try await files.collect("/p/a.json")
        let tree = try JSONTree.parse(#"{"pay": {"card": 1}, "raw": "\"x\""}"#)
        let report = try await SchemaValidator(document: schema, checksFormats: true).validate(tree)
        let applying = schema.applying(at: JSONPath([.key("pay")]), choices: report.choices)
        #expect(applying.matches == ["Card"])
        let notes = try SchemaNotes(tree, schema: schema, choices: report.choices)
        let problems = try await schema.contentProblems(in: tree, notes.contents, checksFormats: true)
        #expect(problems.map(\.message) == ["In the JSON inside, the top level: Must be an integer, not a string."])
        #expect(problems.first?.rule.flatMap(schema.node(of:)).map { schema.tree.path($0).pointer } == "/$defs/size/type")
    }

    /// JSON Schema's own schema is in eight files, joined by dynamic references. Read as files, it should say
    /// what swift-json-schema's own copy does.
    @Test(
        arguments: [
            #"{"type": "strin", "minLength": -1, "properties": {"a": {"required": "b"}}}"#, #"{"$defs": {"a": {"items": 1}}, "$id": 3}"#,
            #"{"title": "Fine", "allOf": [{"if": true}], "pattern": "a"}"#, #"{"allOf": [], "not": {"enum": 1, "format": []}}"#,
        ])
    func readsJSONSchemasOwnFiles(_ text: String) async throws {
        var files: [String: String] = [:]
        for (name, tree) in StandardSchema.trees { files[name == "schema" ? "/m/schema.json" : "/m/meta/\(name).json"] = tree.source.string }
        let schema = try await Files(files: files).collect("/m/schema.json")
        #expect(schema.parts.count == 8)
        #expect(schema.unresolvedReferences.isEmpty)
        let tree = try JSONTree.parse(text)
        let ours = try await SchemaValidator(document: schema, checksFormats: false).validate(tree).problems.map { "\($0.path.pointer) \($0.message)" }
        let theirs = try await SchemaValidator.check(SchemaDocument(tree: tree)).problems.map { "\($0.path.pointer) \($0.message)" }
        #expect(ours == theirs)
    }
}
