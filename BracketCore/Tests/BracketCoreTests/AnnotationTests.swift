import Foundation
import Testing

@testable import BracketCore

@Suite("What a schema says about values that fit it")
struct AnnotationTests {
    private static let payments = ##"""
        {
          "properties": {
            "pay": {
              "description": "How it was paid.",
              "oneOf": [
                { "$ref": "#/$defs/card" },
                { "title": "Bank", "x-fee": 0.5, "properties": { "kind": { "const": "bank" }, "iban": { "description": "The account.", "deprecated": true } } },
                { "properties": { "kind": { "const": "cash" }, "tip": { "default": 0 } } }
              ]
            },
            "list": { "items": { "$ref": "#/properties/pay" } },
            "code": { "anyOf": [{ "type": "string" }, { "type": "number", "title": "Number" }] }
          },
          "$defs": { "card": { "title": "Card", "x-fee": 2, "properties": { "kind": { "const": "card" }, "iban": { "description": "Not used." } } } }
        }
        """##

    private func choices(_ json: String, _ schemaText: String) async throws -> (JSONTree, SchemaDocument, AppliedChoices?) {
        let (tree, schema) = (try tree(json), try schema(schemaText))
        return (tree, schema, try await SchemaValidator(document: schema, checksFormats: true).validate(tree).choices)
    }

    private func description(_ path: String, _ found: (JSONTree, SchemaDocument, AppliedChoices?)) throws -> SchemaSummary {
        let (tree, schema, choices) = found
        let applying = schema.applying(at: tree.path(try #require(tree.node(atTokens: path.split(separator: ".").map(String.init)))), choices: choices)
        return schema.summary(of: try #require(schema.described(applying).first), with: applying.certain)
    }

    @Test func theChoiceThatFitsDescribesTheValue() async throws {
        let found = try await choices(#"{ "pay": { "kind": "bank", "iban": "x" }, "code": "a" }"#, Self.payments)
        #expect(try description("pay.iban", found).description == "The account.")
        // Without validating, the first choice is as good a guess as any.
        #expect(try description("pay.iban", (found.0, found.1, nil)).description == "Not used.")
        let pay = try description("pay", found)
        #expect(pay.description == "How it was paid." && pay.title == nil)
        #expect(pay.custom.map(\.name) == ["x-fee"] && pay.custom.map(\.value) == ["0.5"])
        #expect(found.1.applying(at: JSONPath([.key("pay")]), choices: found.2).matches == ["Bank"])
        // The choice that fits says nothing, and the other's title isn't used instead.
        #expect(try description("code", found).title == nil)
    }

    @Test("A mistake in one value leaves what's known about the others")
    func partlyInvalid() async throws {
        let found = try await choices(#"{ "list": [{ "kind": "bank", "iban": 1 }, { "kind": "wire", "iban": 1 }], "pay": { "kind": "card" } }"#, Self.payments)
        #expect(try description("list.0.iban", found).description == "The account.")
        #expect(try description("list.1.iban", found).description == "Not used.")
        #expect(found.1.applying(at: JSONPath([.key("pay")]), choices: found.2).matches == ["Card"])
    }

    @Test func notesFromTheChoiceThatFits() async throws {
        let (tree, schema, choices) = try await choices(
            #"{ "list": [{ "kind": "bank", "iban": 1 }, { "kind": "card", "iban": 1 }, { "kind": "cash", "tip": 0, "iban": 1 }] }"#, Self.payments)
        let notes = try SchemaNotes(tree, schema: schema, choices: choices)
        #expect(
            Dictionary(uniqueKeysWithValues: notes.nodes.map { (tree.path($0.node).expression, $0.notes) }) == [
                "list[0].iban": .isDeprecated, "list[2].tip": .isDefault, "list[2].iban": .isUnknown,
            ])
    }

    @Test(
        "Conditions",
        arguments: [
            (#"{ "a": 1 }"#, #", "else": { "description": "ELSE" }"#, String?.some("THEN")), (#"{ "a": 2 }"#, #", "else": { "description": "ELSE" }"#, "ELSE"),
            (#"{ "a": 1 }"#, "", "THEN"), (#"{ "a": 2 }"#, "", nil),
        ])
    func conditions(json: String, otherwise: String, expected: String?) async throws {
        let text = #"{ "if": { "properties": { "a": { "const": 1 } } }, "then": { "description": "THEN" }\#(otherwise) }"#
        let (_, schema, choices) = try await choices(json, text)
        let applying = schema.applying(at: JSONPath([]), choices: choices)
        #expect(schema.described(applying).first.flatMap { schema.summary(of: $0).description } == expected)
    }

    @Test func markersDontChangeWhatsWrong() async throws {
        let problems = try await validate(
            #"{ "pay": { "kind": "bank", "iban": 1, "z": 1 } }"#,
            with:
                ##"{ "properties": { "pay": { "oneOf": [{ "properties": { "kind": { "const": "bank" }, "iban": { "type": "string" } } }, { "type": "string" }] } } }"##
        )
        #expect(problems.map(\.message) == ["Must be a string, not a number."])
        #expect(problems.first?.rule?.pointer == "/properties/pay/oneOf/0/properties/iban/type")
    }

    // MARK: Lists

    @Test func listsAnnotations() async throws {
        let result = try await JSONActions.validate(#"{ "list": [], "pay": { "iban": "x", "kind": "bank" } }"#, schema: Self.payments)
        #expect(
            result.annotations.map { "\($0.path.expression) \($0.keyword) \($0.value)" } == [
                "pay description How it was paid.", "pay title Bank", "pay x-fee 0.5", "pay.iban description The account.", "pay.iban deprecated true",
            ])
        #expect(try await JSONActions.validate("{}", schema: nil).annotations.isEmpty)
    }

    // MARK: Content

    private static let content = ##"""
        {
          "$defs": { "amount": { "type": "number" } },
          "properties": {
            "json": { "contentMediaType": "application/json", "contentSchema": { "required": ["n"], "properties": { "n": { "$ref": "#/$defs/amount" } } } },
            "encoded": { "contentMediaType": "application/vnd.a+json; charset=utf-8", "contentEncoding": "base64", "contentSchema": { "properties": { "n": { "$ref": "#/$defs/amount" } } } },
            "file": { "contentEncoding": "base64" },
            "quoted": { "contentEncoding": "quoted-printable" }
          }
        }
        """##

    private func problems(_ json: String, _ text: String = content) async throws -> [Problem] {
        let (tree, schema) = (try tree(json), try schema(text))
        return try await schema.contentProblems(in: tree, SchemaNotes(tree, schema: schema).contents, checksFormats: true)
    }

    @Test(
        "Content",
        arguments: [
            (#"{ "json": "{\"n\": 1}" }"#, String?.none), (#"{ "json": "{\"n\": \"a\"}" }"#, "In the JSON inside, n: Must be a number, not a string."),
            (#"{ "json": "{}" }"#, "In the JSON inside, the top level: Missing “n”."),
            (#"{ "json": "{" }"#, "The JSON inside isn’t valid. Line 1, column 1: This object has no closing brace."),
            (#"{ "encoded": "eyJuIjogMX0=" }"#, nil), (#"{ "encoded": "eyJuIjogImEifQ==" }"#, "In the JSON inside, n: Must be a number, not a string."),
            (#"{ "file": "AAEC" }"#, nil), (#"{ "file": "A*" }"#, "This isn’t valid Base64."), (#"{ "quoted": "=" }"#, nil), (#"{ "json": 4 }"#, nil),
        ])
    func content(json: String, message: String?) async throws {
        #expect(try await problems(json).map(\.message) == [message].compactMap(\.self))
    }

    @Test("Rules inside content are found in the schema", arguments: ["", #""$id": "https://example.com/a.json","#, #""$id": "a.json","#])
    func contentRules(id: String) async throws {
        let text = Self.content.replacing("{\n  \"$defs\"", with: "{ \(id) \"$defs\"")
        #expect(id.isEmpty || text.contains(id))
        let found = try await problems(#"{ "json": "{\"n\": \"a\"}" }"#, text)
        #expect(found.first?.rule?.pointer == "/$defs/amount/type")
    }

    @Test("Encodings", arguments: [("base64url", "Pz8_Pg"), ("base32", "H47T6PQ="), ("base16", "3f3F3F3e"), ("8bit", "???>")])
    func encodings(encoding: String, text: String) throws {
        let content = try EmbeddedContent(text, rule: ContentRule(encoding: encoding, node: 0))
        guard case .text(let decoded) = content.value else {
            Issue.record("Not text")
            return
        }
        #expect(decoded == "???>")
    }
}
