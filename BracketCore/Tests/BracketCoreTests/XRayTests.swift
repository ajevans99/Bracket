import Foundation
import Testing

@testable import BracketCore

@Suite("Seeing a schema through a document")
struct XRayTests {
    private static let order = ##"""
        {
          "type": "object",
          "required": ["id", "status", "customer", "ref"],
          "properties": {
            "id": { "description": "Never reused.", "type": "string", "pattern": "^ord_" },
            "status": { "enum": ["placed", "shipped"], "default": "placed" },
            "customer": { "$ref": "#/$defs/Customer" },
            "items": { "type": "array", "items": { "$ref": "#/$defs/Item" }, "minItems": 1 },
            "gift": { "type": "boolean", "default": false },
            "old": { "deprecated": true },
            "never": false
          },
          "$defs": {
            "Customer": { "type": "object", "properties": { "name": { "type": "string" }, "email": { "type": "string", "format": "email" } }, "additionalProperties": false },
            "Item": { "type": "object", "required": ["name"], "properties": { "name": { "type": "string", "minLength": 1 }, "size": { "type": "integer" } } }
          }
        }
        """##

    // MARK: What's allowed

    @Test(
        "In words",
        arguments: [
            (#"{ "type": "number", "minimum": 0 }"#, "number, 0 or more"), (#"{ "type": "integer", "minimum": 1, "maximum": 10 }"#, "integer, 1 to 10"),
            (#"{ "type": "number", "exclusiveMinimum": 0, "maximum": 5 }"#, "number, more than 0, up to 5"),
            (#"{ "type": "number", "multipleOf": 0.5 }"#, "number, a multiple of 0.5"),
            (#"{ "type": "boolean", "default": false }"#, "true or false, default false"),
            (#"{ "type": "string", "minLength": 1 }"#, "string, not empty"), (#"{ "type": "string", "maxLength": 1 }"#, "string, up to 1 character"),
            (#"{ "type": ["string", "null"], "maxLength": 200 }"#, "string or null, up to 200 characters"),
            (#"{ "type": "string", "pattern": "^a+$" }"#, "string matching ^a+$"), (#"{ "type": "string", "format": "email" }"#, "string, email address"),
            (#"{ "type": "array", "items": { "type": "string" }, "minItems": 0, "maxItems": 3, "uniqueItems": true }"#, "array of string, up to 3, no repeats"),
            (#"{ "title": "Lamp", "type": "object", "additionalProperties": false }"#, "Lamp, no other keys"),
            (#"{ "enum": ["a", "b c", 1, null, ""], "default": "a" }"#, #"a, b c, 1, null, or "", default a"#), (#"{ "const": true }"#, "true"),
            ("{}", "any value"),
            (#"{ "anyOf": [{ "enum": ["a", "b"] }, { "type": "string" }, { "type": "null" }] }"#, "string or null"),
            (#"{ "oneOf": [{ "required": ["a"] }, { "required": ["b"] }] }"#, "one of 2 options"),
        ])
    func words(schemaText: String, expected: String) throws {
        #expect(try schema(schemaText).allowance(of: JSONTree.root).sentence == expected)
    }

    @Test func marksTheValueThatsThereNow() throws {
        let short = try schema(#"{ "enum": ["1", 1, 2.0] }"#)
        let document = try tree(#"[1.0, "2"]"#)
        #expect(short.allowance(of: 0, for: (document, 1)).choices.map(\.isCurrent) == [false, true, false])
        #expect(short.allowance(of: 0, for: (document, 2)).choices.map(\.isCurrent) == [false, false, false])
        let long = try schema("{ \"enum\": [\((0..<40).map(String.init).joined(separator: ","))] }").allowance(of: 0)
        #expect(long.choices.count == 12 && long.otherChoices == 28)
    }

    @Test func namesWhatAReferenceLeadsTo() throws {
        let schema = try schema(Self.order)
        func allowed(_ key: String) throws -> String {
            let applying = schema.applying(at: JSONPath([.key(key)]))
            return schema.allowance(of: try #require(applying.certain.first), with: applying.certain).sentence
        }
        #expect(try allowed("customer") == "Customer, no other keys")
        #expect(try allowed("items") == "array of Item, 1 or more")
    }

    @Test func aChoiceIsNamedOnlyOnceItsKnownToFit() async throws {
        let schema = try schema(
            ##"""
            { "properties": { "payment": { "oneOf": [{ "$ref": "#/$defs/Card" }, { "$ref": "#/$defs/Bank" }] } },
              "$defs": { "Card": { "title": "Card", "type": "object", "required": ["number"] }, "Bank": { "title": "Bank", "type": "object", "required": ["iban"] } } }
            """##)
        let tree = try tree(#"{ "payment": { "iban": "x" } }"#)
        let path = JSONPath([.key("payment")])
        #expect(schema.allowance(where: schema.applying(at: path))?.sentence == "Card or Bank")
        let choices = try await SchemaValidator(document: schema, checksFormats: true).validate(tree).choices
        #expect(schema.allowance(where: schema.applying(at: path, choices: choices))?.sentence == "Bank")
    }

    // MARK: Keys that aren't there

    @Test func findsKeysThatCouldBeSet() throws {
        let tree = try tree(#"{ "id": "ord_1", "customer": { "email": "a" }, "items": [{ "size": 1 }, { "name": "a", "size": 2 }], "other": { "x": {} } }"#)
        let unset = try UnsetKeys(tree, schema: schema(Self.order))
        func names(_ pointer: String) throws -> [String] {
            unset[try #require(tree.node(atPointer: pointer))].map { $0.name + ($0.isRequired ? "!" : "") + ($0.schema == nil ? "?" : "") }
        }
        // Not the deprecated one, or the one that isn't allowed. The last is required and not described.
        #expect(try names("") == ["status!", "gift", "ref!?"])
        #expect(try names("/customer") == ["name"])
        #expect(try names("/items/0") == ["name!"])
        #expect(try names("/items/1") == [] && names("/other") == [] && names("/other/x") == [])
    }

    @Test func keysCanComeFromAnotherFile() throws {
        func part(_ name: String, _ json: String) throws -> SchemaPart {
            let file = URL(filePath: "/s/\(name)")
            return SchemaPart(address: file, file: file, tree: try tree(json))
        }
        let schema = SchemaDocument(
            try part("order.json", #"{ "properties": { "customer": { "$ref": "person.json" }, "total": { "$ref": "money.json" } } }"#),
            others: [
                try part(
                    "person.json", #"{ "type": "object", "required": ["name"], "properties": { "name": { "type": "string" }, "age": { "type": "integer" } } }"#)
            ])
        let unset = try UnsetKeys(JSONTree.parse(#"{ "customer": { "age": 4 } }"#), schema: schema)
        // `money.json` isn't there, so nothing is known about it.
        #expect(try unset[0].map { schema.allowance(of: try #require($0.schema)).sentence } == ["another schema"])
        #expect(unset[1].map(\.name) == ["name"] && unset[1].map(\.isRequired) == [true])
        #expect(schema.allowance(where: schema.applying(at: JSONPath([.key("customer")])))?.sentence == "person")
    }

    @Test func onlyTheChoiceThatFitsHasKeysToSet() async throws {
        let schema = try schema(
            #"{ "oneOf": [{ "properties": { "kind": { "const": "a" }, "one": {} } }, { "properties": { "kind": { "const": "b" }, "two": {} } }] }"#)
        let tree = try tree(#"{ "kind": "b" }"#)
        // Until it's validated, either could be the one.
        #expect(try UnsetKeys(tree, schema: schema)[0].isEmpty)
        let choices = try await SchemaValidator(document: schema, checksFormats: true).validate(tree).choices
        #expect(try UnsetKeys(tree, schema: schema, choices: choices)[0].map(\.name) == ["two"])
    }

    @Test(
        "What a new key starts as",
        arguments: [
            (#"{ "default": 5, "type": "string" }"#, "5"), (#"{ "enum": ["a", "b"] }"#, #""a""#), (#"{ "const": { "x": [1, 2] } }"#, #"{"x":[1,2]}"#),
            (#"{ "type": ["null", "string"] }"#, "null"), (#"{ "type": "integer", "minimum": 3 }"#, "3"), (#"{ "type": "boolean" }"#, "false"),
            (#"{ "properties": {} }"#, "{}"), (#"{ "type": "array" }"#, "[]"), ("{}", #""""#),
        ])
    func startingValues(schemaText: String, expected: String) throws {
        #expect(try schema(schemaText).startingValue(of: JSONTree.root) == expected)
    }

    // MARK: Rows

    private func describe(_ rows: XRayRows) -> [String] {
        (0..<rows.count).map { index in
            switch rows[index] {
            case .value(let node): rows.rows.tree.path(node).pointer
            case .unset(let key, let object): "\(rows.rows.tree.path(object).pointer) + \(key.name)"
            case .more(let count, let object): "\(rows.rows.tree.path(object).pointer) + \(count) more"
            }
        }
    }

    @Test func rowsForKeysFollowTheOpenObject() throws {
        let tree = try tree(#"{ "id": "ord_1", "status": "placed", "ref": 1, "gift": true, "items": [{ "size": 1 }], "customer": {} }"#)
        let unset = try UnsetKeys(tree, schema: schema(Self.order))
        var rows = TreeRows(tree: tree, showing: 0)
        // `customer` is empty, so there's nothing to open.
        #expect(describe(XRayRows(rows, unset)) == ["", "/id", "/status", "/ref", "/gift", "/items", "/customer", "/customer + name", "/customer + email"])
        rows.expandAll()
        let shown = XRayRows(rows, unset)
        #expect(
            describe(shown) == [
                "", "/id", "/status", "/ref", "/gift", "/items", "/items/0", "/items/0/size", "/items/0 + name", "/customer", "/customer + name",
                "/customer + email",
            ])
        #expect(shown.addedIndexes == IndexSet([8, 10, 11]))
        for row in 0..<rows.count {
            #expect(shown[shown.index(ofRow: row)] == .value(rows[row]))
            #expect(shown.treeRow(at: shown.index(ofRow: row)) == row)
        }
        #expect(shown.treeRow(at: 8) == nil)
        rows.setFilter([1])
        #expect(XRayRows(rows, unset).addedIndexes.isEmpty)
    }

    @Test func whereObjectsEndTogetherTheInnermostComesFirst() throws {
        let nested = try schema(##"{ "$defs": {}, "properties": { "in": { "$ref": "#" }, "a": {} } }"##)
        let tree = try tree(#"{ "in": { "in": { "a": 1 } } }"#)
        var rows = TreeRows(tree: tree, showing: 0)
        rows.expandAll()
        #expect(describe(XRayRows(rows, try UnsetKeys(tree, schema: nested))) == ["", "/in", "/in/in", "/in/in/a", "/in/in + in", "/in + a", " + a"])
    }

    @Test func rowsMatchAListingMadeTheSimpleWay() throws {
        let names = ["a", "b", "c"]
        let schema = try schema(##"{ "items": { "$ref": "#" }, "properties": { "a": { "$ref": "#" }, "b": { "$ref": "#" }, "c": {} } }"##)
        var random = SeededGenerator(state: 5)
        func value(_ depth: Int) -> String {
            guard depth < 5, Int.random(in: 0..<4, using: &random) > 0 else { return "1" }
            let inside = names.filter { _ in Bool.random(using: &random) }.map { ($0, value(depth + 1)) }
            return Bool.random(using: &random)
                ? "[" + inside.map(\.1).joined(separator: ",") + "]" : "{" + inside.map { "\"\($0)\": \($1)" }.joined(separator: ",") + "}"
        }
        for _ in 0..<300 {
            let tree = try tree(value(0))
            let unset = try UnsetKeys(tree, schema: schema)
            var rows = TreeRows(tree: tree, showing: 0)
            rows.expandAll()
            for _ in 0..<Int.random(in: 0..<4, using: &random) { rows.toggle(row: Int.random(in: 0..<rows.count, using: &random)) }
            func listing(_ node: JSONTree.Node) -> [XRayRows.Row] {
                guard rows.isExpanded(node) || !rows.isExpandable(node) else { return [.value(node)] }
                return [.value(node)] + tree.children(node).flatMap(listing) + unset[node].map { .unset($0, in: node) }
            }
            let shown = XRayRows(rows, unset)
            let expected = listing(JSONTree.root)
            #expect((0..<shown.count).map { shown[$0] } == expected)
            #expect(shown.addedIndexes == IndexSet(expected.indices.filter { shown.treeRow(at: $0) == nil }))
            for row in 0..<rows.count { #expect(shown.treeRow(at: shown.index(ofRow: row)) == row && expected[shown.index(ofRow: row)] == .value(rows[row])) }
        }
    }

    @Test func listsRequiredKeysHoweverManyThereAre() throws {
        let properties = (0..<30).map { "\"k\($0)\": {}" }.joined(separator: ",")
        let tree = try tree("{}")
        let unset = try UnsetKeys(tree, schema: schema("{ \"required\": [\"k28\"], \"properties\": { \(properties) } }"))
        let shown = describe(XRayRows(TreeRows(tree: tree), unset))
        #expect(shown.count == 1 + 12 + 1 + 1)
        #expect(shown.suffix(2) == [" + k28", " + 17 more"])
        #expect(describe(XRayRows(TreeRows(tree: tree), unset, full: [0])).suffix(3) == [" + k27", " + k28", " + k29"])
    }
}
