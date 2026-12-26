import Foundation
import Testing

@testable import BracketCore

/// Text with `|` at the insertion point, or `[[` and `]]` around a selection.
private struct Typed {
    var text: String
    var selection: NSRange

    init(_ marked: String) {
        if let start = marked.range(of: "⟦"), let end = marked.range(of: "⟧") {
            let location = marked[..<start.lowerBound].utf16.count
            selection = NSRange(location: location, length: marked[start.upperBound..<end.lowerBound].utf16.count)
            text = marked.replacing("⟦", with: "").replacing("⟧", with: "")
        } else {
            selection = NSRange(location: marked.split(separator: "|", omittingEmptySubsequences: false)[0].utf16.count, length: 0)
            text = marked.replacing("|", with: "")
        }
    }

    func applying(_ edit: TypedEdit?) -> String? {
        guard let edit else { return nil }
        let result = NSMutableString(string: (text as NSString).replacingCharacters(in: edit.range, with: edit.text))
        if edit.selection.length > 0 { result.insert("⟧", at: NSMaxRange(edit.selection)) }
        result.insert(edit.selection.length > 0 ? "⟦" : "|", at: edit.selection.location)
        return result as String
    }
}

@Suite("Typing JSON")
struct JSONTypingTests {
    private func type(_ character: String, _ marked: String) -> String? {
        let typed = Typed(marked)
        return typed.applying(JSONTyping.typing(character, in: typed.text as NSString, at: typed.selection))
    }

    @Test(
        "Brackets and quotation marks close",
        arguments: [
            ("{", "|", "{|}"), ("[", #"{"a": |}"#, #"{"a": [|]}"#), ("\"", "[|]", #"["|"]"#), ("\"", #"{"a": |, "b": 1}"#, #"{"a": "|", "b": 1}"#),
            // Not in front of a value, which is being put in brackets, and not in a string.
            ("[", #"{"a": |1}"#, nil), ("{", #"["a|b"]"#, nil), ("\"", #"["a|b"]"#, nil), ("[", #"["\"|"]"#, nil),
        ] as [(String, String, String?)])
    func closes(_ character: String, _ text: String, _ expected: String?) { #expect(type(character, text) == expected) }

    @Test(
        "What's already there is passed",
        arguments: [
            ("}", "{|}", "{}|"), ("]", "[1|]", "[1]|"), ("\"", #"["a|"]"#, #"["a"|]"#), (",", "[1|, 2]", "[1,| 2]"), (":", #"{"a"|: 1}"#, #"{"a": |1}"#),
            ("\"", #"["a\|"]"#, #"["a\"|]"#), ("}", "{|", nil), ("}", #"["|}"]"#, nil),
        ] as [(String, String, String?)])
    func passes(_ character: String, _ text: String, _ expected: String?) {
        // An escaped mark doesn't end the string, so typing after a backslash still only passes a real end.
        #expect(type(character, text) == expected)
    }

    @Test func wrapsWhatIsSelected() {
        #expect(type("[", #"{"a": ⟦1⟧}"#) == #"{"a": [⟦1⟧]}"#)
        #expect(type("\"", "[⟦one⟧]") == #"["⟦one⟧"]"#)
        #expect(type("\"", #"[⟦"a"⟧]"#) == nil)
        #expect(type("x", "[⟦1⟧]") == nil)
    }

    @Test(
        "A value on a new line gets the comma before it",
        arguments: [
            ("\"", "{\n  \"a\": 1\n  |\n}", "{\n  \"a\": 1,\n  \"|\"\n}"), ("{", "[\n  {}\n  |]", "[\n  {},\n  {|}]"),
            ("2", "[\n  1\n  |\n]", "[\n  1,\n  2|\n]"),
            ("t", "[\n  \"}\"\n  |\n]", "[\n  \"}\",\n  t|\n]"),
            // One's there, nothing came before, it's the value of a key, or it's the same line.
            ("2", "[\n  1,\n  |\n]", nil), ("2", "[\n  |\n]", nil), ("2", "{\"a\":\n  |}", nil), ("2", "[1 |]", nil),
            // Outside of anything there's only one value.
            ("2", "1\n|", nil), ("{", "{}\n|", "{}\n{|}"),
        ] as [(String, String, String?)])
    func addsCommas(_ character: String, _ text: String, _ expected: String?) { #expect(type(character, text) == expected) }

    @Test(
        arguments: [("{|}", "|"), (#"["|"]"#, "[|]"), ("[1, [|]]", "[1, |]"), (#"["a"|"b"]"#, nil), ("[1|]", nil), (#"["{|}"]"#, nil)] as [(String, String?)])
    func deletesBothOfAnEmptyPair(_ text: String, _ expected: String?) {
        let typed = Typed(text)
        #expect(typed.applying(JSONTyping.deletingBackward(in: typed.text as NSString, at: typed.selection)) == expected)
    }

    @Test(arguments: [("{|}", "{\n  |\n}"), ("  \"a\": 1|", "  \"a\": 1\n  |"), ("  [|1", "  [\n    |1")])
    func newlinesKeepTheIndentation(_ text: String, _ expected: String) {
        let typed = Typed(text)
        #expect(typed.applying(JSONTyping.newline(in: typed.text as NSString, at: typed.selection, unit: "  ")) == expected)
    }

    @Test func leavesVeryLongLinesAlone() {
        let text = "[" + String(repeating: "1,", count: JSONTyping.lineLimit) as NSString
        #expect(JSONTyping.typing("[", in: text, at: NSRange(location: text.length, length: 0)) == nil)
    }
}

@Suite("Where the insertion point is")
struct TypingContextTests {
    private func context(_ marked: String) -> TypingContext? {
        let typed = Typed(marked)
        let source = SourceText(typed.text)
        return TypingContext(in: source, at: source.byteOffset(ofUTF16: typed.selection.location))
    }

    @Test(
        arguments: [
            (#"{"|"}"#, "key ", ""), (#"{"cu|"}"#, "key ", "cu"), (#"{"a": {"b": [1, {"x|"#, "key /a/b/1", "x"), (#"{"a": "sh|"}"#, "value /a", "sh"),
            (#"{"a": |}"#, "value /a", ""), (#"{"a": tr|}"#, "value /a", "tr"), (#"[1, 2, |]"#, "value /2", ""), ("|", "value ", ""), ("tr|", "value ", "tr"),
            ("[\n1\n|]", "value /1", ""), ("{\"a\": 1\n|}", "key ", ""), (#"{"é\"x": {"ü|"}}"#, #"key /é"x"#, "ü"),
            // Broken earlier on, which doesn't matter here.
            ("{\"a\": \"open\n \"b\": {\"c|\"}}", "key /b", "c"),
        ])
    func finds(_ text: String, _ expected: String, _ typed: String) throws {
        let context = try #require(context(text))
        #expect("\(context.role == .key ? "key" : "value") \(context.path.pointer)" == expected)
        #expect(context.typed == typed)
    }

    @Test(arguments: [#"{"a" |}"#, #"{"a": 1|}x"#.replacing("|", with: "") + "|", "{} |"])
    func findsNothingWhereNothingGoes(_ text: String) { #expect(context(text) == nil) }

    @Test func knowsWhatsAround() throws {
        let context = try #require(context("{\n  \"a\": \"x\",\n  \"b\": {\"n\": 1}\n  \"c|\"\n  \"d\": [{\"e\": 1}], \"f\": 2\n}"))
        #expect(context.siblings.map(\.key) == ["a", "b", "d", "f"])
        #expect(context.siblings.first?.literal == "\"x\"")
        #expect(context.missingCommaBefore != nil)
        #expect(context.needsCommaAfter)
        #expect(!context.hasColon)
        #expect(try #require(self.context(#"{"a|": 1}"#)).hasColon)
    }
}

@Suite("Suggestions from a schema")
struct SuggestionTests {
    private static let order = #"""
        { "type": "object", "required": ["customer", "status"],
          "properties": {
            "id": { "type": "string", "description": "The order number." },
            "status": { "enum": ["pending", "shipped", "delivered"], "default": "pending" },
            "customer": { "$ref": "#/$defs/customer" },
            "gift": { "type": "boolean" },
            "total": { "type": ["number", "null"] },
            "old": { "deprecated": true },
            "version": { "const": 2 },
            "tags": { "type": "array", "items": { "examples": ["new", "sale"] } },
            "pay": { "oneOf": [
              { "properties": { "kind": { "const": "card" }, "number": { "type": "string" } } },
              { "properties": { "kind": { "const": "bank" }, "iban": { "type": "string" } } } ] } },
          "$defs": { "customer": { "type": "object", "properties": { "name": {}, "email": { "type": "string" } } } } }
        """#

    private func suggest(_ marked: String, schema: String = order) throws -> (Suggestions?, SourceText) {
        let typed = Typed(marked)
        let source = SourceText(typed.text)
        let document = SchemaDocument(tree: try JSONTree.parse(schema))
        return (document.suggestions(in: source, at: source.byteOffset(ofUTF16: typed.selection.location)), source)
    }

    @Test(
        arguments: [
            // Required first, deprecated last, and none that's already there.
            (#"{"id": 1, "|"}"#, "status customer gift total version tags pay old"), (#"{"cu|"}"#, "customer"), (#"{"customer": {"|"}}"#, "name email"),
            (#"{"status": "|"}"#, "pending shipped delivered"), (#"{"status": "sh|"}"#, "shipped"), (#"{"gift": |}"#, "true false"),
            (#"{"total": n|}"#, "null"),
            (#"{"tags": ["|"]}"#, "new sale"), (#"{"id": "|"}"#, ""), (#"{"zz|"}"#, ""),
            // Only what goes with the kind it already is.
            (#"{"pay": {"kind": "bank", "|"}}"#, "iban"), (#"{"pay": {"|"}}"#, "kind number iban"), (#"{"pay": {"kind": "|"}}"#, "card bank"),
            (#"{"pay": {"iban": "", "kind": "|"}}"#, "card bank"),
        ])
    func suggests(_ text: String, _ expected: String) throws {
        #expect(try suggest(text).0?.items.map(\.label).joined(separator: " ") ?? "" == expected)
    }

    @Test(
        "Taking one adds what goes around it",
        arguments: [
            (#"{"cu|"}"#, #"{"customer": {|}}"#), (#"{"sta|"}"#, #"{"status": "|"}"#), (#"{"gi|"}"#, #"{"gift": |}"#), (#"{"ver|"}"#, #"{"version": 2|}"#),
            (#"{"ta|": 1}"#, #"{"tags"|: 1}"#), (#"{"status": "sh|"}"#, #"{"status": "shipped"|}"#), (#"{"gift": t|}"#, #"{"gift": true|}"#),
            ("{\n  \"id\": 1\n  \"gi|\"\n  \"x\": 1\n}", "{\n  \"id\": 1,\n  \"gift\": |,\n  \"x\": 1\n}"),
        ])
    func takes(_ text: String, _ expected: String) throws {
        let (suggestions, source) = try suggest(text)
        let found = try #require(suggestions)
        let edit = found.edit(for: found.items[0], in: source)
        var result = (source.string as NSString).replacingCharacters(in: edit.range, with: edit.text)
        result.insert("|", at: String.Index(utf16Offset: edit.selection.location, in: result))
        #expect(result == expected)
    }

    @Test func showsTheRestOnlyWhenThereIsOne() throws {
        #expect(try suggest(#"{"cu|"}"#).0?.completion == "stomer")
        #expect(try suggest(#"{"|"}"#).0?.completion == nil)
        #expect(try suggest(#"{"CU|"}"#).0?.completion == nil)
        // Already typed in full.
        #expect(try suggest(#"{"status": "shipped|"}"#).0 == nil)
    }

    @Test("JSON Schema's own eight files suggest while a schema is written")
    func suggestsInSchemas() throws {
        let standard = try #require(StandardSchema.document)
        #expect(standard.unresolvedReferences.isEmpty)
        #expect(standard.loopingReference == nil)
        func labels(_ marked: String) -> [String] {
            let typed = Typed(marked)
            let source = SourceText(typed.text)
            return standard.suggestions(in: source, at: source.byteOffset(ofUTF16: typed.selection.location))?.items.map(\.label) ?? []
        }
        #expect(labels(#"{"properties": {"a": {"minL|"}}}"#).first == "minLength")
        #expect(labels(#"{"properties": {"a": {"items": {"type": "str|"}}}}"#) == ["string"])
        #expect(Set(["$ref", "allOf", "title", "format", "unevaluatedProperties", "contentSchema"]).isSubset(of: labels(#"{"$defs": {"x": {"not": {"|"}}}}"#)))
    }
}

@Suite("Fixes")
struct FixTests {
    private static let schema = #"""
        { "required": ["customer", "date"], "additionalProperties": false, "$defs": { "who": { "type": "object" } },
          "properties": {
            "customer": { "$ref": "#/$defs/who" }, "date": { "type": "string", "default": "2026-01-01" },
            "status": { "enum": ["pending", "shipped", "delivered", "returned", "lost"] }, "kind": { "const": "order" },
            "count": { "type": "integer" }, "code": { "type": "string" }, "gift": { "type": "boolean" }, "tags": { "type": "array" } },
          "dependentRequired": { "gift": ["code"] } }
        """#

    /// Fixes what's wrong with `member` in an order that's otherwise right.
    private func fixes(_ member: String) async throws -> [Fix] {
        let text = "{ \"customer\": {}, \"date\": \"\", \(member) }"
        return try await fixes(in: text)
    }

    /// Every fix has to leave valid JSON without the problem it's for.
    private func fixes(in text: String) async throws -> [Fix] {
        let document = SchemaDocument(tree: try JSONTree.parse(Self.schema))
        let validator = try await SchemaValidator(document: document, checksFormats: true)
        let tree = try JSONTree.parse(text)
        let problems = try await validator.validate(tree).problems
        let problem = try #require(problems.first)
        let fixes = Fixer.fixes(for: problem, in: tree, schema: document)
        for fix in fixes {
            let fixed = try JSONTree.parse(tree.source.replacing(fix.edit.range, with: fix.edit.replacement))
            let left = try await validator.validate(fixed).problems
            #expect(!left.contains { $0.message == problem.message && $0.path == problem.path }, "\(fix.title)")
        }
        return fixes
    }

    @Test(
        arguments: [
            (#""status": "shiped""#, ["Change to “shipped”", "Change to “pending”", "Change to “delivered”", "Change to “returned”"]),
            (#""kind": 1"#, ["Change to “order”"]), (#""count": "7""#, ["Change to 7"]), (#""count": 7.5"#, []),
            (#""count": "one""#, []), (#""code": 7"#, [#"Change to "7""#]), (#""gift": "True", "code": """#, ["Change to true"]),
            (#""tags": "a""#, ["Put in an Array"]),
            (#""cuont": 1"#, ["Rename to “count”", "Remove “cuont”"]), (#""zebra": 1"#, ["Remove “zebra”"]), (#""gift": true"#, ["Add “code”"]),
        ] as [(String, [String])])
    func offers(_ member: String, _ expected: [String]) async throws {
        #expect(try await fixes(member).map(\.title) == expected)
    }

    @Test func addsMissingKeysInTheSameLayout() async throws {
        let text = "{\n  \"count\": 1\n}"
        let fix = try #require(try await fixes(in: text).first)
        #expect(fix.title == "Add “customer” and “date”")
        #expect(
            SourceText(text).replacing(fix.edit.range, with: fix.edit.replacement).string
                == "{\n  \"count\": 1,\n  \"customer\": {},\n  \"date\": \"2026-01-01\"\n}")
        #expect(try await fixes(in: "{}").first?.edit.replacement == "\n  \"customer\": {},\n  \"date\": \"2026-01-01\"\n")
    }

    @Test("A schema's own mistakes, by JSON Schema's rules")
    func fixesSchemas() async throws {
        let tree = try JSONTree.parse(#"{"properties": {"a": {"type": "strin"}, "b": {"minLength": "3"}}}"#)
        let problems = try await SchemaValidator.check(SchemaDocument(tree: tree)).problems
        let titles = problems.map { Fixer.fixes(for: $0, in: tree, schema: nil).first?.title }
        #expect(titles.contains("Change to 3"))
        #expect(titles.contains("Change to “string”"))
    }

    @Test(
        "Mistakes in the JSON itself",
        arguments: [
            ("[1, 2,]", "[1, 2]"), ("[1 2]", "[1, 2]"), ("{\"a\": 1\n \"b\": 2}", "{\"a\": 1,\n \"b\": 2}"), ("{'a': 1}", #"{"a": 1}"#),
            ("{a: 1}", #"{"a": 1}"#),
            ("['it \"is\"']", #"["it \"is\""]"#), ("[True]", "[true]"), ("[None]", "[null]"), ("[yes]", #"["yes"]"#), ("[007]", "[7]"), ("[-00.5]", "[-0.5]"),
            ("[1, , 2]", "[1,  2]"), ("[1 // one\n]", "[1 \n]"), ("[\"open]", nil), ("{\"a\"}", nil),
        ] as [(String, String?)])
    func fixesSyntax(_ text: String, _ expected: String?) throws {
        do {
            _ = try JSONTree.parse(text)
            Issue.record("Should not parse")
        } catch let error as JSONSyntaxError {
            #expect(error.fix.map { SourceText(text).replacing($0.edit.range, with: $0.edit.replacement).string } == expected)
        }
    }
}
