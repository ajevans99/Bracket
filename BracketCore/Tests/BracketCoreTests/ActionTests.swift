import Foundation
import Testing

@testable import BracketCore

@Suite("Shortcuts actions")
struct ActionTests {
    private let order = #"{ "id": "a1", "items": [{ "price": 10 }, { "price": 2.50 }], "note": null }"#

    @Test func validates() async throws {
        #expect(try await JSONActions.validate(order, schema: nil).isValid)
        let broken = try await JSONActions.validate("{ \"a\": }", schema: nil)
        #expect(broken.total == 1)
        #expect(broken.problems.first?.message == "Line 1, column 3: This key has no value.")
        let schema = #"{ "properties": { "items": { "items": { "properties": { "price": { "maximum": 5 } } } } } }"#
        let report = try await JSONActions.validate(order, schema: schema)
        #expect(report.problems.map(\.path) == ["items[0].price"])
        #expect(!report.isValid)
    }

    @Test("A schema that can’t be used is an error, not a verdict")
    func badSchemas() async {
        await #expect(throws: JSONActions.Failure.self) { try await JSONActions.validate("{}", schema: "{") }
        await #expect(throws: SchemaValidator.Failure.self) { try await JSONActions.validate("{}", schema: #"{ "type": "nope" }"#) }
        await #expect(throws: SchemaValidator.Failure.self) {
            try await JSONActions.validate("{}", schema: ##"{ "$schema": "http://json-schema.org/draft-07/schema#" }"##)
        }
    }

    @Test(arguments: [
        ("id", "a1"), ("items[1].price", "2.50"), ("/items/0/price", "10"), ("$.items[0].price", "10"), ("note", "null"), ("items[0]", "{\n  \"price\": 10\n}"),
        ("items[5]", nil), ("id.x", nil),
    ])
    func getsValues(path: String, expected: String?) throws { #expect(try JSONActions.value(in: order, at: path) == expected) }

    @Test func getsTheWholeThing() throws { #expect(try JSONActions.value(in: "[1]", at: "") == "[\n  1\n]") }

    @Test(arguments: [
        ("items[5].price", "Nothing is at “items[5].price”. “items” has 2 items."),
        ("total", "Nothing is at “total”. The top level doesn’t have the key “total”."),
        ("id.x", "Nothing is at “id.x”. “id” has no values inside it."),
    ])
    func saysWhatIsMissing(path: String, message: String) { #expect(JSONActions.missing(path, in: order).message == message) }

    @Test func compares() throws {
        let result = try JSONActions.compare(order, #"{ "id": "a1", "items": [{ "price": 12 }, { "price": 2.5 }], "tax": 1 }"#)
        #expect(result == .init(changed: ["items[0].price: 10 → 12"], added: ["tax: 1"], removed: ["note: null"], total: 3))
        #expect(try JSONActions.compare(order, order).total == 0)
        let error = #expect(throws: JSONActions.Failure.self) { try JSONActions.compare("{}", "[") }
        #expect(error?.message.hasPrefix("The second JSON isn’t valid JSON.") == true)
    }

    @Test(
        "Setting a value leaves the rest as it was",
        arguments: [
            ("a", "2", "{ \"a\": 2,\n\t\"b\" : [1,2] }"), ("a", "two", "{ \"a\": \"two\",\n\t\"b\" : [1,2] }"),
            ("b[1]", "{\"c\": 3}", "{ \"a\": 1.0,\n\t\"b\" : [1,{\"c\": 3}] }"),
            ("b[2]", "3", "{ \"a\": 1.0,\n\t\"b\" : [1,2,3] }"), ("c", "true", "{ \"a\": 1.0,\n\t\"b\" : [1,2],\n\t\"c\": true }"),
        ])
    func sets(path: String, value: String, expected: String) throws {
        #expect(try JSONActions.set(value, in: "{ \"a\": 1.0,\n\t\"b\" : [1,2] }", at: path) == expected)
    }

    @Test func setsAsTextOrJSON() throws {
        #expect(try JSONActions.set("007", as: .text, in: "[1]", at: "[0]") == #"["007"]"#)
        #expect(throws: JSONActions.Failure.self) { try JSONActions.set("two", as: .json, in: "[1]", at: "[0]") }
        #expect(throws: JSONActions.Failure.self) { try JSONActions.set("1", in: "[1]", at: "[4]") }
        #expect(throws: JSONActions.Failure.self) { try JSONActions.set("1", in: "{}", at: "a.b") }
    }
}
