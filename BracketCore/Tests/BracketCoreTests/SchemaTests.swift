import Foundation
import OrderedJSON
import Testing

@testable import BracketCore

struct ValidationTests {
    @Test("Keys that look alike and aren’t the same are kept apart")
    func keysThatLookAlike() async throws {
        // “é” as one character, and as a letter with an accent. An Arabic digit isn't in `\d`.
        let schema = #"{"properties": {"\u00e9": {"type": "number"}, "e\u0301": {"type": "string"}}, "patternProperties": {"^\\d$": {"type": "null"}}}"#
        #expect(try await validate("{\"\u{e9}\": 1, \"e\u{301}\": \"a\", \"\u{663}\": 1}", with: schema).isEmpty)
        let problems = try await validate(#"{"\u00e9": 1, "e\u0301": 1}"#, with: schema)
        #expect(problems.map(\.message) == ["Must be a string, not a number."])
        #expect(problems.first?.node == 2)
    }

    @Test(arguments: [
        (#"{"type": "string"}"#, "1", "Must be a string, not a number."),
        (#"{"type": ["integer", "null"]}"#, "1.5", "Must be an integer or null, not 1.5."),
        (#"{"required": ["a", "b", "c"]}"#, #"{"b": 1}"#, "Missing “a” and “c”."),
        (#"{"enum": ["x", 2, null]}"#, "3", "Must be “x”, 2, or null."),
        (#"{"const": {"a": 1}}"#, "3", #"Must be {"a": 1}."#),
        (#"{"minimum": 5}"#, "3", "Must be at least 5."),
        (#"{"minLength": 1}"#, "\"\"", "Can’t be empty."),
        (#"{"maxItems": 1}"#, "[1, 2]", "Must have at most 1 item."),
        (#"{"format": "email"}"#, #""x""#, "Must be an email address."),
        (#"{"pattern": "^a+$"}"#, #""x""#, "Must match the pattern ^a+$"),
        (#"{"dependentRequired": {"a": ["b"]}}"#, #"{"a": 1}"#, "Missing “b”, which goes with “a”."),
        (
            #"{"dependentRequired": {"a": ["b", "c"], "d": ["e"]}}"#, #"{"a": 1, "d": 1}"#,
            "Missing “b” and “c”, which go with “a”. Missing “e”, which goes with “d”."
        ),
        (#"{"properties": {"a": {}}, "additionalProperties": false}"#, #"{"a": 1, "b": 2}"#, "“b” isn’t an allowed key."),
        (#"{"prefixItems": [{}], "items": false}"#, "[1, 2]", "Has more items than allowed."),
        (#"{"uniqueItems": true}"#, "[1, 1]", "Items can’t repeat."),
        (#"{"not": {}}"#, "1", "Fits a schema it must not fit."),
        (#"{"oneOf": [{}, {}]}"#, "1", "Fits more than one of the allowed options. It must fit exactly one."),
        (#"{"anyOf": [{"type": "string"}, {"type": "null"}]}"#, "1", "Doesn’t fit any of the 2 allowed options."),
        (#"{"$ref": "other.json"}"#, "1", "Couldn’t check this value, because “other.json” is in another document."),
    ])
    func explainsProblems(_ schema: String, _ json: String, _ message: String) async throws {
        #expect(try await validate(json, with: schema).map(\.message) == [message])
    }

    @Test func pointsAtTheValueAndTheRule() async throws {
        let schemaText = """
            {"$id": "https://example.com/order", "type": "object",
             "properties": {"p a/th": {"$ref": "#/$defs/Post code"}, "lines": {"items": {"$ref": "#line"}}},
             "$defs": {"Post code": {"type": "string", "minLength": 4}, "Line": {"$anchor": "line", "required": ["sku"]}}}
            """
        let json = #"{"p a/th": "é1", "lines": [{"sku": 1}, {}]}"#
        let problems = try await validate(json, with: schemaText)
        let document = try schema(schemaText)
        #expect(problems.map(\.path.pointer) == ["/p a~1th", "/lines/1"])
        #expect(problems.compactMap(\.rule?.pointer).map { document.tree.node(atPointer: $0).map(document.tree.text) } == ["4", #"["sku"]"#])
        #expect(try tree(json).source.string(in: problems[0].range) == "\"é1\"")
        // A container is marked by its first bracket, not everything in it.
        #expect(try tree(json).source.string(in: problems[1].range) == "{")
    }

    @Test func choosesTheOptionThatWasMeant() async throws {
        let shapes = """
            {"oneOf": [
              {"properties": {"kind": {"const": "circle"}, "radius": {"type": "number"}}, "required": ["kind", "radius"]},
              {"properties": {"kind": {"const": "square"}, "side": {"type": "number"}}, "required": ["kind", "side"]}
            ]}
            """
        #expect(try await validate(#"{"kind": "square", "side": "4"}"#, with: shapes).map(\.message) == ["Must be a number, not a string."])
        let nullable = #"{"anyOf": [{"type": "null"}, {"type": "object", "required": ["a"]}]}"#
        #expect(try await validate("{}", with: nullable).map(\.message) == ["Missing “a”."])
        let none = try await validate("1", with: nullable)
        #expect(none.first?.alternatives.map(\.message) == ["Must be null, not a number.", "Must be an object, not a number."])
    }

    @Test func formatsAreOptional() async throws {
        #expect(try await validate(#""x""#, with: #"{"format": "email"}"#, checksFormats: false).isEmpty)
    }

    @Test func limitsHowManyProblemsAreListed() async throws {
        let validator = try await SchemaValidator(document: schema(#"{"items": {"type": "string"}}"#), checksFormats: true)
        let numbers = (0..<5_000).map(String.init).joined(separator: ",")
        let report = try await validator.validate(tree("[\(numbers)]"))
        #expect(report.total == 5_000)
        #expect(report.problems.count == SchemaValidator.problemLimit)
    }

    @Test func validatesTheDeepestDocuments() async throws {
        let depth = JSONTree.depthLimit
        let json = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
        #expect(try await validate(json, with: ##"{"type": "array", "items": {"$ref": "#"}}"##).isEmpty)
    }
}

struct SchemaCheckTests {
    private func check(_ json: String) async throws -> [String] {
        let document = try schema(json)
        return try await SchemaValidator.check(document).problems.map { "\($0.path.pointer) \($0.message)" }
    }

    @Test func findsMistakesInASchema() async throws {
        #expect(
            try await check(#"{"properties": {"a": {"type": "strin"}, "b": {"minimum": "1", "required": "x"}}}"#).map { $0.prefix { $0 != " " } } == [
                "/properties/a/type", "/properties/b/minimum", "/properties/b/required",
            ])
        #expect(try await check(#"{"pattern": "["}"#) == ["/pattern This isn’t a valid regular expression."])
        #expect(try await check(##"{"$ref": "#/$defs/Nope"}"##) == ["/$ref “#/$defs/Nope” isn’t in this schema."])
        #expect(try await check(#"{"$ref": "a.json"}"#) == ["/$ref “a.json” is in another document. Bracket doesn’t download schemas."])
        #expect(try await check(#"{"$ref": "https://json-schema.org/draft/2020-12/schema"}"#) == [])
    }

    /// swift-json-schema follows these until the stack runs out, which would take the app with it.
    @Test(arguments: [
        ##"{"$ref": "#"}"##, ##"{"$dynamicAnchor": "x", "$dynamicRef": "#x"}"##,
        ##"{"$ref": "#/$defs/a", "$defs": {"a": {"anyOf": [{"type": "null"}, {"$ref": "#/$defs/b"}]}, "b": {"allOf": [{"$ref": "#/$defs/a"}]}}}"##,
        ##"{"if": {"not": {"$ref": "#"}}}"##,
    ])
    func refusesSchemasThatNeverEnd(_ text: String) async throws {
        let document = try schema(text)
        #expect(document.loopingReference != nil)
        await #expect(throws: SchemaValidator.Failure.invalid(problems: 1)) { try await SchemaValidator(document: document, checksFormats: true) }
    }

    @Test(
        "Other JSON isn’t a schema that everything matches",
        arguments: [
            #"{"name": "left-pad", "type": "module", "description": "Pads", "dependencies": {}}"#,
            #"{"openapi": "3.1.0", "info": {"title": "Orders"}, "paths": {}, "components": {"schemas": {"Order": {"type": "object"}}}}"#,
            #"{"id": "A-1", "items": [{"sku": "LAMP"}], "total": 5}"#,
        ])
    func refusesOtherJSON(_ text: String) async throws {
        let document = try schema(text)
        await #expect(throws: SchemaValidator.Failure.notSchema) { try await SchemaValidator(document: document, checksFormats: true) }
    }

    @Test(
        "Schemas without rules allow anything",
        arguments: [
            "{}", "true", #"{"title": "Anything"}"#, #"{"x-owner": "me"}"#, #"{"$id": "https://example.com/a", "owner": "me"}"#,
            #"{"owner": "me", "oneOf": [{}]}"#, ##"{"owner": "me", "$ref": "#/$defs/a", "$defs": {"a": true}}"##,
            #"{"owner": "me", "type": ["string", "null"]}"#,
        ])
    func acceptsSchemasThatSayLittle(_ text: String) async throws {
        #expect(try await validate("null", with: text).isEmpty)
    }

    @Test("References go on being followed from places no keyword leads to")
    func followsReferencesAnywhere() throws {
        let document = try schema(
            ##"{"properties": {"a": {"$ref": "#/components/n"}}, "components": {"n": {"properties": {"b": {"$ref": "#/components/m"}}}, "m": {"properties": {"c": {}}}}}"##
        )
        #expect(document.schemas(describing: JSONPath([.key("a"), .key("b"), .key("c")])).isEmpty)
        #expect(
            document.applying(at: JSONPath([.key("a"), .key("b"), .key("c")])).possible.map { document.tree.path($0).pointer } == ["/components/m/properties/c"]
        )
    }

    @Test func allowsSchemasThatReferToThemselves() async throws {
        let tree = ##"{"type": "object", "properties": {"next": {"$ref": "#"}}, "$defs": {"x": {"$ref": "#"}}}"##
        #expect(try schema(tree).loopingReference == nil)
        #expect(try await validate(#"{"next": {"next": 1}}"#, with: tree).map(\.path.pointer) == ["/next/next"])
    }

    @Test(arguments: [
        ("http://json-schema.org/draft-07/schema#", "Draft 7"), ("https://json-schema.org/draft/2019-09/schema", "Draft 2019-09"),
        ("http://json-schema.org/draft-04/schema#", "Draft 4"), ("https://example.com/dialect", "https://example.com/dialect"),
    ])
    func saysWhenADraftIsNotSupported(_ uri: String, _ name: String) async throws {
        let document = try schema(#"{"$schema": "\#(uri)", "type": "string"}"#)
        #expect(document.dialect.name == name)
        await #expect(throws: SchemaValidator.Failure.unsupportedDialect(document.dialect)) {
            try await SchemaValidator(document: document, checksFormats: true)
        }
        #expect(try await SchemaValidator.check(document).problems.isEmpty)
    }

    @Test func tellsSchemasFromData() throws {
        func looks(_ json: String, _ name: String? = nil) throws -> Bool { SchemaDocument.looksLikeSchema(try tree(json), fileName: name) }
        #expect(try looks(#"{"$schema": "https://json-schema.org/draft/2020-12/schema"}"#))
        #expect(try looks(#"{"type": "object", "properties": {"a": {}}}"#))
        #expect(try looks("{}", "order.schema.json"))
        #expect(try !looks(#"{"$schema": "./order.schema.json", "id": 1}"#))
        #expect(try !looks(#"{"type": "Feature", "properties": {"name": "x"}}"#))
        #expect(try !looks(#"{"type": "string"}"#))
    }
}

struct OutlineTests {
    let document = ##"""
        {
          "title": "Order",
          "type": "object",
          "required": ["id"],
          "properties": {
            "id": {"type": "string", "description": "Unique.", "minLength": 3},
            "ship": {"$ref": "#/$defs/Address"},
            "lines": {"type": "array", "items": {"$ref": "#/$defs/Line"}, "minItems": 1},
            "parent": {"$ref": "#"},
            "state": {"enum": ["open", 2], "default": "open", "deprecated": true}
          },
          "allOf": [{"properties": {"note": {"type": ["string", "null"]}}}],
          "$defs": {
            "Address": {"title": "Postal address", "type": "object", "properties": {"city": {"type": "string"}}},
            "Line": {"properties": {"sku": {"type": "string"}}}
          }
        }
        """##

    @Test func listsWhatASchemaDescribes() throws {
        let schema = try schema(document)
        let lines = schema.outlineChildren(of: schema.outlineRoot)
        #expect(lines.map(\.name) == ["id", "ship", "lines", "parent", "state", "note", "Definitions"])
        #expect(lines.filter(\.isRequired).map(\.name) == ["id"])
        #expect(lines.prefix(6).map { schema.summary(of: $0.node).type } == ["string", "object", "array of Line", "object", "fixed values", "string or null"])
        #expect(schema.outlineChildren(of: lines[1]).map(\.name) == ["city"])
        // It refers to itself, so it can be opened forever, each time as a new line.
        let again = schema.outlineChildren(of: lines[3])
        #expect(again.map(\.name).prefix(2) == ["id", "ship"])
        #expect(Set(lines.map(\.id)).isDisjoint(with: again.map(\.id)))
    }

    @Test func summarizesARule() throws {
        let schema = try schema(document)
        let state = schema.summary(of: try #require(schema.tree.node(atPointer: "/properties/state")))
        #expect(state.allowedValues == ["“open”", "2"])
        #expect(state.defaultValue == "“open”")
        #expect(state.flags == ["Deprecated"])
        let ship = schema.summary(of: try #require(schema.tree.node(atPointer: "/properties/ship")))
        #expect(ship.title == "Postal address")
        let lines = schema.summary(of: try #require(schema.tree.node(atPointer: "/properties/lines")))
        #expect(lines.constraints == [.init(name: "Minimum items", value: "1")])
    }

    @Test func findsTheRulesForAValue() throws {
        let schema = try schema(document)
        func rules(_ path: JSONPath) -> [String] { schema.schemas(describing: path).map { schema.tree.path($0).pointer } }
        #expect(rules(JSONPath([.key("ship"), .key("city")])) == ["/$defs/Address/properties/city"])
        #expect(rules(JSONPath([.key("lines"), .index(3), .key("sku")])) == ["/$defs/Line/properties/sku"])
        #expect(rules(JSONPath([.key("note")])) == ["/allOf/0/properties/note"])
        #expect(rules(JSONPath([.key("ship")])).first == "/$defs/Address")
        #expect(rules(JSONPath([.key("none")])).isEmpty)
    }

    @Test(arguments: ["/properties/id/minLength", "/$defs/Address/properties/city", "/allOf/0/properties/note", "/$defs/Line"])
    func findsALineForARule(_ pointer: String) throws {
        let schema = try schema(document)
        let node = try #require(schema.tree.node(atPointer: pointer))
        #expect(schema.outlinePath(to: node).last?.node == schema.schema(containing: node))
    }
}

struct SchemaDraftTests {
    private let sample = #"""
        [
          {"id": 1, "when": "2026-01-02T03:04:05Z", "email": "a@b.co", "tags": [], "n": 1, "o": {"x": 1}},
          {"id": 2, "when": "2026-01-03T03:04:05Z", "email": "nope", "tags": ["x"], "n": 1.5, "o": null}
        ]
        """#

    @Test func describesASample() async throws {
        let draft = try SchemaDraft(title: "Orders").make(from: tree(sample))
        let expected = #"""
            {"$schema": "https://json-schema.org/draft/2020-12/schema", "title": "Orders", "type": "array", "items": {
              "type": "object",
              "properties": {
                "id": {"type": "integer"}, "when": {"type": "string", "format": "date-time"}, "email": {"type": "string"},
                "tags": {"type": "array", "items": {"type": "string"}}, "n": {"type": "number"},
                "o": {"type": ["object", "null"], "properties": {"x": {"type": "integer"}}, "required": ["x"]}
              },
              "required": ["id", "when", "email", "tags", "n", "o"]
            }}
            """#
        #expect(try JSONValue.parse(draft) == JSONValue.parse(expected))
        // A sample always fits the schema drafted from it.
        #expect(try await validate(sample, with: draft).isEmpty)
        #expect(try await SchemaValidator.check(schema(draft)).isValid)
    }

    @Test func requiresOnlyKeysThatAreAlwaysThere() throws {
        let draft = try tree(SchemaDraft().make(from: tree(#"[{"a": 1, "b": 1}, {"a": 2}]"#)))
        #expect(draft.node(atPointer: "/items/required").map { JSONFormatter(style: .minified).string(draft, node: $0) } == #"["a"]"#)
        var relaxed = SchemaDraft()
        relaxed.requiresKeys = false
        #expect(try !relaxed.make(from: tree(#"{"a": 1}"#)).contains("required"))
    }

    @Test func treatsKeysThatAreDataAsALookupTable() async throws {
        let members = (100..<120).map { #""\#($0)": {"name": "n"\#($0 % 2 == 0 ? #", "extra": 1"# : "")}"# }.joined(separator: ",")
        let draft = try tree(SchemaDraft().make(from: tree("{\(members)}")))
        #expect(draft.node(atPointer: "/properties") == nil)
        #expect(draft.node(atPointer: "/additionalProperties/required").map { draft.childCount($0) } == 1)
        #expect(try await validate("{\(members)}", with: draft.source.string).isEmpty)
    }
}
