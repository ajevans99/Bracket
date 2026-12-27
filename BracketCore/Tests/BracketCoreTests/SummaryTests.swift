import Foundation
import Testing

@testable import BracketCore

@Suite("Laying the items of arrays on top of each other")
struct SummaryTests {
    private func summary(_ json: String) throws -> DocumentSummary { try DocumentSummary(tree(json)) }

    private func paths(_ summary: DocumentSummary) -> [String] { summary.places.indices.map(summary.path) }

    private func place(_ path: String, _ summary: DocumentSummary) throws -> DocumentSummary.Place {
        summary.places[try #require(paths(summary).firstIndex(of: path))]
    }

    /// An array of objects, made from each number up to `count`.
    private func items(_ count: Int, _ make: (Int) -> String) -> String { "[" + (0..<count).map(make).joined(separator: ",") + "]" }

    @Test func onePlaceForTheSameKeyInEveryItem() throws {
        let summary = try summary(#"{"orders": [{"id": 1, "tags": ["a"]}, {"id": 2, "note": "x", "tags": []}, {"note": null, "a b": {}}], "n": 1}"#)
        // A key that only later items have is listed where they have it.
        #expect(
            paths(summary) == ["", "orders", "orders[]", "orders[].id", "orders[].note", #"orders[]["a b"]"#, "orders[].tags", "orders[].tags[]", "n"])
        let id = try place("orders[].id", summary)
        #expect(id.present == 2 && id.holders == 3 && !id.isAlwaysPresent)
        #expect(try place("orders[].note", summary).kinds.map(\.kind) == [.string, .null])
        #expect(try place("orders[].tags", summary).lengths == 0...1)
        #expect(try place("orders", summary).lengths == 3...3)
        #expect(summary.isComplete)
    }

    @Test func aRepeatedKeyIsInOneObject() throws {
        let place = try place("[].a", summary(#"[{"a": 1, "a": 2}, {}]"#))
        #expect(place.count == 2 && place.present == 1 && place.holders == 2)
    }

    @Test func findsThePlaceOfAValue() throws {
        let tree = try tree(#"{"a": [{"b": 1}, {"b": [2]}]}"#)
        let summary = try DocumentSummary(tree)
        for (pointer, path) in [("", ""), ("/a", "a"), ("/a/1", "a[]"), ("/a/1/b", "a[].b"), ("/a/1/b/0", "a[].b[]")] {
            #expect(summary.path(summary.place(of: try #require(tree.node(atPointer: pointer)))) == path)
        }
    }

    @Test func leavesPlacesOutPastTheLimit() throws {
        let summary = try DocumentSummary(tree(#"[{"a": {"b": 1}, "c": 2}, {"a": {"b": 3}}]"#), limit: 3)
        #expect(paths(summary) == ["", "[]", "[].a"])
        #expect(!summary.isComplete)
    }

    @Test("As deep as a document can be", arguments: [("[", "]"), (#"{"a":"#, "}")])
    func readsTheDeepestDocuments(open: String, close: String) async throws {
        let depth = JSONTree.depthLimit
        let tree = try tree(String(repeating: open, count: depth) + "1" + String(repeating: close, count: depth))
        // On a thread for tasks, whose stack is small.
        let places = try await Task.detached { try DocumentSummary(tree).places.count }.value
        #expect(places == depth + 1)
    }

    // MARK: Lookup tables

    @Test func keysThatAreDataAreOnePlace() throws {
        let users = (0..<30).map { #""u\#($0)": {"name": "a", "age": \#($0)}"# }.joined(separator: ",")
        #expect(try paths(summary("{\(users)}")) == ["", "*", "*.name", "*.age"])
        // Each has a few of many names, as a package's dependencies do.
        let packages = items(40) { #"{"needs": {"p\#($0)": "1", "p\#($0 + 1)": "2"}}"# }
        #expect(try paths(summary(packages)) == ["", "[]", "[].needs", "[].needs.*"])
    }

    @Test func recordsAreNotTables() throws {
        // Many optional keys, and some that all of them have.
        let sparse = items(100) { #"{"id": 1, "name": "a", "kind": "b", "extra\#($0 % 40)": true}"# }
        #expect(try paths(summary(sparse)).count == 45)
        // So many columns that the first is looked at before they're all listed.
        let row = "{" + (0..<300).map { "\"c\($0)\": \"v\"" }.joined(separator: ",") + "}"
        #expect(try paths(summary("[\(row), \(row)]")).count == 302)
        #expect(try paths(summary("[\(row)]")) == ["", "[]", "[].*"])
    }

    // MARK: Values

    @Test func countsValuesByWhatTheyMean() throws {
        let values = try #require(try place("[]", summary(#"[1, 1.0, 10e-1, 2, "caf\u00e9", "café", null, null, true]"#)).values)
        #expect(values.count == 7 && values.distinct == 4)
        #expect(values.common.map(\.count) == [3, 2, 1, 1])
        // Only nulls leaves nothing to say.
        #expect(try place("[]", summary("[null, null]")).values == nil)
    }

    @Test func numbersSpreadOut() throws {
        let spread = try #require(try place("[]", summary("[0, 0, 0, 0, 1, 1, 4, null]")).values?.spread)
        #expect(spread.low == 0 && spread.high == 4 && spread.median == 0 && !spread.isDate)
        #expect(spread.bars == [1, 0.5, 0, 0, 0.25])
        let fractions = try #require(try place("[]", summary("[0.5, 99.5]")).values?.spread)
        #expect(fractions.bars.count == 24 && fractions.bars.first == 1 && fractions.bars.last == 1)
        #expect(try place("[]", summary("[7, 7]")).values?.spread == nil)
    }

    @Test(
        "Numbers that are too big to measure",
        arguments: [
            ("[1, 2, 1e400]", 1.0, 2.0), ("[-1e308, 0, 1e308]", -1e308, 1e308), ("[1e-9223372036854775808, 3, 4]", 0, 4),
        ])
    func numbersOutOfRange(json: String, low: Double, high: Double) throws {
        let spread = try #require(try place("[]", summary(json)).values?.spread)
        #expect(spread.low == low && spread.high == high)
        #expect(spread.bars.allSatisfy { (0...1).contains($0) } && spread.bars.first ?? 0 > 0 && spread.bars.last ?? 0 > 0)
    }

    @Test(
        "Where numbers are only names, or are times",
        arguments: [("id", Bool?.none), ("userID", nil), ("order_id", nil), ("paid", false), ("created_at", true)])
    func numbersNamedByTheirKey(key: String, isDate: Bool?) throws {
        let place = try place("[].\(key)", summary(#"[{"\#(key)": 1773480413}, {"\#(key)": 1773480999}]"#))
        #expect(place.values?.spread?.isDate == isDate)
    }

    @Test func datesSpreadOut() throws {
        let days = #"["2026-03-14", "2026-01-31", "2026-12-01"]"#
        let spread = try #require(try place("[]", summary(days)).values?.spread)
        #expect(spread.isDate && spread.high - spread.low == 304 * 86_400)
        #expect(try place("[]", summary(days.dropLast() + #", "soon"]"#)).values?.spread == nil)
    }

    @Test func samplesComeFromAllOverALongArray() throws {
        let summary = try summary("[" + (0..<9_000).map(String.init).joined(separator: ",") + "]")
        let values = try #require(try place("[]", summary).values)
        #expect(values.distinct == 9_000 && !values.isDistinctCapped)
        #expect(values.samples.count == DocumentSummary.sampleLimit)
        #expect((values.samples.last ?? 0) > 7_000)
        let spread = try #require(values.spread)
        #expect(spread.bars.allSatisfy { $0 > 0.9 } && abs(spread.median - 4_500) < 10)
        // Not only the first dozen when there are a few more.
        let few = try #require(try place("[]", self.summary(items(20) { "\"v\($0)\"" })).values)
        #expect(few.samples.count == DocumentSummary.sampleLimit && few.samples.first == 1 && few.samples.last == 20)
    }

    @Test func readsNumbersLikeFoundation() throws {
        var random = SeededGenerator(state: 11)
        for _ in 0..<20_000 {
            let digits = String((0..<Int.random(in: 1...22, using: &random)).map { _ in "0123456789".randomElement(using: &random)! })
            var text = String(digits.drop { $0 == "0" })
            if text.isEmpty { text = "0" }
            if Bool.random(using: &random) {
                text += "." + String((0..<Int.random(in: 1...6, using: &random)).map { _ in "0005".randomElement(using: &random)! })
            }
            if Bool.random(using: &random) { text += ["e", "E+", "e-"].randomElement(using: &random)! + String(Int.random(in: 0...30, using: &random)) }
            if Bool.random(using: &random) { text = "-" + text }
            #expect(try tree(text).plainValue(0).number == Double(text), "\(text)")
        }
        for (first, second) in [("100", "1e2"), ("0.50", "5E-1"), ("-0", "0"), ("1000000000000000000000000", "1e24")] {
            #expect(try tree(first).plainValue(0).hash == tree(second).plainValue(0).hash)
        }
        // A `Double` can't tell these apart.
        #expect(try tree("9007199254740993").plainValue(0).hash != tree("9007199254740992").plainValue(0).hash)
        #expect(try tree("-1").plainValue(0).hash != tree("1").plainValue(0).hash)
    }

    // MARK: What's unusual

    private func unusual(_ json: String) throws -> [String] {
        let summary = try summary(json)
        return summary.oddities.map { "\(summary.tree.path($0.node).expression): \(summary.message($0))" }
    }

    @Test func pointsOutTheOneThatIsnTLikeTheOthers() throws {
        let orders = items(40) { index in
            #"{"id": \#(index), "total": \#(index == 7 ? "\"9\"" : "9.\(index)"), "paid": \#(index != 12), "ref": \#(index == 9 ? "\"r\"" : "null")\#(index == 3 ? "" : #", "note": """#)\#(index == 5 ? #", "gift": 1"# : "")}"#
        }
        #expect(
            try unusual(orders) == [
                "[3]: No “note”. The other 39 have it.", "[5].gift: Has “gift”, and the other 39 don’t.",
                "[7].total: “total” is a string. The other 39 are numbers.", "[9].ref: “ref” is “r”. The other 39 are null.",
                "[12].paid: “paid” is false. It’s true in the other 39.",
            ])
        // With so few, nothing's usual yet.
        #expect(try unusual(#"[{"a": 1, "b": 1}, {"a": "x"}, {"a": 1, "b": 1}]"#) == [])
    }

    @Test func saysHowManyAndGroupsKeysThatGoTogether() throws {
        let rows = items(100) { #"{"a": \#($0 < 2 ? 5 : 0), "b": \#($0 < 2 ? 6 : 0), "c": \#($0 == 50 ? 1 : $0 == 60 ? 2 : 0)}"# }
        #expect(
            try unusual(rows) == [
                "[50].c: “c” is 1. It’s 0 in 98 of 100.", "[60].c: “c” is 2. It’s 0 in 98 of 100.",
                "[0].a: “a” is 5 in 2 of 100. It’s 0 in the rest. One more key is unusual there.",
            ])
    }

    @Test func theOthersIncludeNulls() throws {
        let rows = items(40) { #"{"ok": \#($0 == 0 ? "false" : $0 <= 20 ? "true" : "null")}"# }
        #expect(try unusual(rows) == ["[0].ok: “ok” is false. It’s true in 20 of 40."])
    }

    @Test func pointsOutLikelyTypingMistakes() throws {
        let states = Array(repeating: "\"shipped\"", count: 6) + Array(repeating: "\"packed\"", count: 5) + ["\"shiped\""]
        #expect(try unusual("[\(states.joined(separator: ","))]") == ["[11]: An item is “shiped”. It’s “shipped” in 6."])
    }

    @Test(
        "Text that looks like other text",
        arguments: [
            ("shiped", "shipped", true), ("Shipped", "shipped", true), ("shipped ", "shipped", true), ("shippde", "shipped", true),
            ("shipqed", "shipped", true),
            ("open", "opens", false), ("north", "south", false), ("release 1", "release 2", false), ("en-US", "en-GB", false), ("same", "same", false),
        ])
    func lookalikes(first: String, second: String, expected: Bool) { #expect(DocumentSurvey.isLookalike(first, second) == expected) }

    // MARK: Rows

    private func names(_ rows: SummaryRows) -> [String] { rows.rows.map { String(repeating: "-", count: $0.depth) + rows.summary.path($0.place) } }

    @Test func anArrayAndItsItemsShareARow() throws {
        let summary = try summary(#"{"orders": [{"id": 1, "in": {"a": 1}}], "grid": [[1], [2]], "tags": ["x"]}"#)
        var rows = SummaryRows(summary)
        #expect(names(rows) == ["", "-orders", "--orders[].id", "--orders[].in", "---orders[].in.a", "-grid", "--grid[]", "-tags"])
        // `tags` has nothing to open, though its items have a place.
        #expect(rows.rows.map { rows.isExpandable($0) } == [true, true, false, true, false, true, false, false])
        #expect(rows.index(of: try #require(paths(summary).firstIndex(of: "tags[]"))) == 7)
        #expect(rows.toggle(1) == 2..<5)
        #expect(names(rows) == ["", "-orders", "-grid", "--grid[]", "-tags"])
        #expect(rows.toggle(1) == 2..<5)
        // One with nothing in it is never open, even after this.
        rows.expandAll()
        #expect(rows.rows.map { rows.isExpanded($0) } == rows.rows.map { rows.isExpandable($0) })
        rows.collapseAll()
        let inner = try #require(paths(summary).firstIndex(of: "orders[].in.a"))
        let index = rows.reveal(inner)
        #expect(rows[index].place == inner)
        // Closed again, and still so after an edit.
        rows.toggle(1)
        let edited = rows.carried(to: try self.summary(#"{"new": 1, "orders": [{"id": 1}], "grid": [[1, 2]]}"#))
        #expect(names(edited) == ["", "-new", "-orders", "-grid"])
    }

    @Test func opensOnlyWhatFits() throws {
        let summary = try summary(#"{"a": {"b": {"c": 1, "d": 2}}, "e": {"f": 1}}"#)
        #expect(names(SummaryRows(summary, showing: 5)) == ["", "-a", "--a.b", "-e", "--e.f"])
    }

    // MARK: Finding values

    @Test func findsTheItemsThatAreLikeAnOddity() throws {
        let json = #"{"orders": [{"items": [{"n": {"v": 1}}, {"n": {"v": "1"}}]}, {"items": [{"n": {}}, {"n": {"v": 1.0}}]}], "top": 1}"#
        let summary = try summary(json)
        let place = try #require(paths(summary).firstIndex(of: "orders[].items[].n.v"))
        func found(_ filter: DocumentSummary.Filter, in tree: JSONTree? = nil) throws -> [String] {
            let tree = tree ?? summary.tree
            return try tree.items(matching: filter).map { tree.path($0).expression }
        }
        let first = summary.places[place].first
        #expect(try found(summary.filter(place, like: first)) == ["orders[0].items[0]", "orders[1].items[1]"])
        #expect(try found(summary.filter(place, kind: .string)) == ["orders[0].items[1]"])
        #expect(try found(summary.filter(lacking: place)) == ["orders[1].items[0]"])
        // A repeated key was counted each time.
        let repeated = try self.summary(#"[{"a": "x", "a": 1}, {"a": 2}]"#)
        let key = try #require(paths(repeated).firstIndex(of: "[].a"))
        #expect(try found(repeated.filter(key, kind: .string), in: repeated.tree) == ["[0]"])
        #expect(try found(repeated.filter(key), in: repeated.tree) == ["[0]", "[1]"])
        // After an edit, the same search finds what's there now.
        let edited = try tree(json.replacing(#""v": "1""#, with: #""v": 1"#))
        #expect(try found(summary.filter(place, like: first), in: edited).count == 3)
        // Outside of arrays, it's the value itself.
        #expect(try found(summary.filter(try #require(paths(summary).firstIndex(of: "top")))) == ["top"])
    }
}
