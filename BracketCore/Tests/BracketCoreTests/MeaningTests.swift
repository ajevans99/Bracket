import Foundation
import Testing

@testable import BracketCore

@Suite("What values mean")
struct MeaningTests {
    @Test("Colors", arguments: [("#29ADB3", 0x29ADB3, 1.0), ("#fff", 0xFFFFFF, 1), ("#11223380", 0x112233, 128.0 / 255)])
    func colors(text: String, hex: Int, opacity: Double) {
        #expect(RecognizedValue(string: text) == .color(ThemeColor(UInt32(hex)), opacity: opacity))
    }

    @Test("Dates", arguments: ["2026-03-14T09:26:53Z", "2026-03-14T09:26:53.000Z", "2026-03-14T05:26:53-04:00", "2026-03-14t09:26:53z"])
    func dates(text: String) {
        #expect(RecognizedValue(string: text) == .date(Date(timeIntervalSince1970: 1_773_480_413), hasTime: true))
    }

    @Test func dayWithoutATime() {
        #expect(RecognizedValue(string: "2026-03-14") == .date(Date(timeIntervalSince1970: 1_773_446_400), hasTime: false))
    }

    @Test("Links", arguments: ["https://example.com/a?b=c", "http://localhost:8080", "mailto:ava@example.com"])
    func links(text: String) { #expect(RecognizedValue(string: text) == .link(URL(string: text)!)) }

    @Test(
        "Text that only looks like something",
        arguments: [
            "", "#", "#12", "#ggg", "#1234567", "2026", "2026-13-45", "2026-02-31", "2026-03-14 to 2026-03-15", "2026-03-14T09:26:53", "1-800-555-0100",
            "https://", "https://a b", "http", "mailto:", "javascript:alert(1)", "file:///etc/passwd", "hello",
        ])
    func nothing(text: String) { #expect(RecognizedValue(string: text) == nil) }

    @Test("A number is a date only when its key says so")
    func timestamps() {
        let date = RecognizedValue.date(Date(timeIntervalSince1970: 1_773_480_413), hasTime: true)
        for key in ["created_at", "expiresAt", "timestamp", "exp", "updated", "lastSeenOn"] {
            #expect(RecognizedValue(number: "1773480413", key: key) == date, "\(key)")
        }
        #expect(RecognizedValue(number: "1773480413000", key: "time") == date)
        for key in ["id", "format", "population", "chat", "phone", "seat"] { #expect(RecognizedValue(number: "1773480413", key: key) == nil, "\(key)") }
        #expect(RecognizedValue(number: "12", key: "time") == nil)
        #expect(RecognizedValue(number: "1773480413", key: nil) == nil)
    }

    @Test func escapesAreFoundInsideStrings() {
        let line = #"{"a\n": "caf\u00e9 \"x\""}"#
        let text = line as NSString
        let escapes = JSONHighlighter.tokens(in: line).filter { $0.kind == .escape }.map { text.substring(with: $0.range) }
        #expect(escapes == [#"\n"#, #"\u00e9"#, #"\""#, #"\""#])
    }

    @Test func pairsKeysWithValuesInALine() {
        let line = #""a": 1, "b": { "c": null }, "d": [ "x" ], "e":"#
        let text = line as NSString
        let members = JSONHighlighter.members(of: JSONHighlighter.tokens(in: line), in: line).map {
            ($0.key.map(text.substring) ?? "") + "=" + ($0.value.map(text.substring) ?? "")
        }
        #expect(members == [#""a"=1"#, #""b"="#, #""c"=null"#, #""d"="#, #"="x""#, #""e"="#])
    }

    // MARK: Notes

    private static let settings = """
        {
          "properties": {
            "port": { "type": "integer", "default": 80 },
            "mode": { "$ref": "#/$defs/mode" },
            "old": { "deprecated": true },
            "tags": { "default": ["a", "b"] },
            "open": { "properties": { "x": {} }, "additionalProperties": true },
            "either": { "anyOf": [{ "properties": { "one": {} } }, { "properties": { "two": { "deprecated": true } } }] },
            "list": { "items": { "properties": { "on": { "default": true } } } }
          },
          "patternProperties": { "^x-": {} },
          "$defs": { "mode": { "default": "fast" } }
        }
        """

    private func notes(_ json: String) throws -> [String: ValueNotes] {
        let tree = try tree(json)
        let notes = try SchemaNotes(tree, schema: schema(Self.settings))
        return Dictionary(uniqueKeysWithValues: notes.nodes.map { (tree.path($0.node).expression, $0.notes) })
    }

    @Test func notesFromASchema() throws {
        let found = try notes(
            """
            { "port": 80.0, "mode": "slow", "old": 1, "tags": ["a", "b"], "extra": 1, "x-extra": 1, "$schema": "s",
              "open": { "y": 1 }, "either": { "one": 1, "two": 2, "three": 3 }, "list": [{ "on": true }, { "on": false, "off": 1 }], "deep": { "a": { "b": 1 } } }
            """)
        #expect(
            found == [
                "port": .isDefault, "mode": .differsFromDefault, "old": .isDeprecated, "tags": .isDefault, "extra": .isUnknown,
                // Which choice applies isn't known, so its `deprecated` doesn't count.
                "either.three": .isUnknown, "list[0].on": .isDefault, "list[1].on": .differsFromDefault, "list[1].off": .isUnknown,
                // What's inside something unknown isn't mentioned again.
                "deep": .isUnknown,
            ])
    }

    @Test func aSchemaThatRefersToItselfEnds() throws {
        let recursive = try schema(##"{ "properties": { "next": { "$ref": "#" }, "v": { "default": 1 } } }"##)
        let deep = String(repeating: #"{ "v": 1, "next": "#, count: 100) + "{}" + String(repeating: " }", count: 100)
        #expect(try SchemaNotes(tree(deep), schema: recursive).nodes.count == 100)
    }

    // MARK: Rules

    private func effect(_ rules: [HighlightRule], _ json: String) throws -> HighlightRule.Effect? {
        let tree = try tree(json)
        return HighlightMatcher(rules).effect(for: 1, in: tree, notes: [])
    }

    @Test(
        "Starter sets",
        arguments: [
            (HighlightRule.Starter.logs, #"{ "level": "ERROR" }"#, HighlightRule.Effect?.some(.red)), (.logs, #"{ "severity": "warning" }"#, .orange),
            (.logs, #"{ "level": "debug" }"#, .dim), (.logs, #"{ "message": "error" }"#, nil), (.responses, #"{ "userId": 4 }"#, .teal),
            (.responses, #"{ "order_id": 4 }"#, .teal), (.responses, #"{ "paid": true }"#, nil), (.responses, #"{ "note": null }"#, .dim),
            (.translations, #"{ "title": "" }"#, .pink), (.translations, #"{ "title": "todo: ask" }"#, .yellow),
        ])
    func starters(set: HighlightRule.Starter, json: String, expected: HighlightRule.Effect?) throws {
        #expect(try effect(set.rules, json) == expected)
    }

    @Test func rulesInOrderAndTurnedOff() throws {
        let first = HighlightRule(keys: "a", effect: .red)
        #expect(try effect([first, HighlightRule(keys: "a", effect: .blue)], #"{ "a": 1 }"#) == .red)
        var off = first
        off.isEnabled = false
        #expect(try effect([off, HighlightRule(keys: "a", effect: .blue)], #"{ "a": 1 }"#) == .blue)
        // A rule that's still being written doesn't mark everything.
        #expect(try effect([HighlightRule(effect: .red)], #"{ "a": 1 }"#) == nil)
        #expect(try effect([HighlightRule(keys: "", .contains, "", effect: .red)], #"{ "a": "b" }"#) == nil)
    }

    @Test func rulesForNumbersAndPatterns() throws {
        let failed = [HighlightRule(keys: "status", .greaterThan, "499", effect: .red)]
        #expect(try effect(failed, #"{ "status": 503 }"#) == .red)
        #expect(try effect(failed, #"{ "status": 200 }"#) == nil)
        #expect(try effect(failed, #"{ "status": "503" }"#) == nil)
        let pattern = [HighlightRule(keys: "a*b*c", effect: .red)]
        #expect(try effect(pattern, #"{ "a-b-c": 1 }"#) == .red)
        #expect(try effect(pattern, #"{ "a-c-b": 1 }"#) == nil)
    }
}
