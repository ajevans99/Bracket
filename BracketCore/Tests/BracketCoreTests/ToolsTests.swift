import Foundation
import Testing

@testable import BracketCore

struct FormatterTests {
    let source = "{\"b\":[1.0,{ },[ ]],  \"a\" : \"\\u00e9 x\",\"b2\":{\"z\":null,\"y\":1e2}}"

    @Test func laysOutWithoutChangingValues() throws {
        let pretty = try JSONFormatter(style: .pretty(.twoSpaces)).format(tree(source)).string
        #expect(
            pretty == """
                {
                  "b": [
                    1.0,
                    {},
                    []
                  ],
                  "a": "\\u00e9 x",
                  "b2": {
                    "z": null,
                    "y": 1e2
                  }
                }
                """)
        let minified = try JSONFormatter(style: .minified).format(tree(pretty)).string
        #expect(minified == #"{"b":[1.0,{},[]],"a":"\u00e9 x","b2":{"z":null,"y":1e2}}"#)
    }

    @Test func sortsKeysAndKeepsRepeatedOnesInOrder() throws {
        let sorted = try JSONFormatter(style: .minified, sortsKeys: true).format(tree(#"{"b":1,"a":{"d":1,"c":2},"B":0,"a":3}"#)).string
        #expect(sorted == #"{"B":0,"a":{"c":2,"d":1},"a":3,"b":1}"#)
    }

    @Test func keepsLineEndingsAndTheLastNewline() throws {
        let formatted = try JSONFormatter(style: .pretty(.tab)).format(tree("[1,\r\n2]\r\n")).string
        #expect(formatted == "[\r\n\t1,\r\n\t2\r\n]\r\n")
    }
}

struct EditTests {
    let document = """
        {
          "a": 1,
          "list": [
            1,
            2
          ],
          "empty": {}
        }
        """

    private func node(_ pointer: String, _ tree: JSONTree) throws -> JSONTree.Node { try #require(tree.node(atPointer: pointer)) }

    @Test(arguments: ["/a", "/list", "/empty", "/list/0", "/list/1"])
    func removesAValueAndItsComma(_ pointer: String) throws {
        let tree = try tree(document)
        let result = try BracketCore.JSONTree.parse(tree.applying(tree.removing(node(pointer, tree))))
        #expect(result.count == tree.count - (tree.end(try node(pointer, tree)) - (try node(pointer, tree))))
        // What's left is still laid out as it was.
        #expect(try JSONFormatter(style: .pretty(.twoSpaces)).format(result).string == result.source.string)
    }

    @Test func removingTheOnlyValueEmptiesTheContainer() throws {
        let tree = try tree("[\n  1\n]")
        #expect(try tree.applying(tree.removing(1)) == "[]")
        #expect(tree.removing(0) == nil)
    }

    @Test func addsValuesLaidOutLikeTheRest() throws {
        let tree = try tree(document)
        #expect(try tree.applying(tree.appending("3", to: node("/list", tree))).contains("    2,\n    3\n  ]"))
        #expect(try tree.applying(tree.appending("null", key: "k", to: node("/empty", tree))).contains("\"empty\": {\n    \"k\": null\n  }"))
        let compact = try BracketCore.JSONTree.parse("[1,2]")
        #expect(try compact.applying(compact.appending("3", to: 0)) == "[1,2,3]")
    }

    @Test func duplicatesWithAnUnusedKey() throws {
        let tree = try tree(#"{"a": 1, "a 2": 2}"#)
        #expect(try tree.applying(tree.duplicating(1)) == #"{"a": 1, "a 3": 1, "a 2": 2}"#)
    }

    @Test func renamesAndReplaces() throws {
        let tree = try tree(#"{"a": 1}"#)
        #expect(try tree.applying(tree.renamingKey(1, to: "x\"y")) == #"{"x\"y": 1}"#)
        #expect(try tree.applying(tree.replacingValue(1, with: "[]")) == #"{"a": []}"#)
    }
}

struct RowsTests {
    let document = #"{"a": {"b": [1, 2, {"c": 3}]}, "d": [{"e": 4}, {"e": 5}], "f": 6}"#

    private func pointers(_ rows: TreeRows) -> [String] { (0..<rows.count).map { rows.tree.path(rows[$0]).pointer } }

    @Test func opensAndClosesContainers() throws {
        var rows = TreeRows(tree: try tree(document), showing: 0)
        #expect(pointers(rows) == ["", "/a", "/d", "/f"])
        #expect(rows.toggle(row: 1) == 2..<3)
        #expect(rows.toggle(row: 2) == 3..<6)
        #expect(pointers(rows) == ["", "/a", "/a/b", "/a/b/0", "/a/b/1", "/a/b/2", "/d", "/f"])
        // Closing the outer one and opening it again brings back what was open inside.
        #expect(rows.toggle(row: 1) == 2..<6)
        #expect(rows.toggle(row: 1) == 2..<6)
        rows.expandAll()
        #expect(rows.count == rows.tree.count)
        rows.collapseAll()
        #expect(pointers(rows) == ["", "/a", "/d", "/f"])
    }

    @Test func revealsAValue() throws {
        let tree = try tree(document)
        var rows = TreeRows(tree: tree, showing: 0)
        let node = try #require(tree.node(atPointer: "/a/b/2/c"))
        #expect(rows.row(of: node) == nil)
        let row = rows.reveal(node)
        #expect(rows[row] == node)
    }

    @Test func showsMatchesWithWhatLeadsToThem() throws {
        let tree = try tree(document)
        var rows = TreeRows(tree: tree, showing: 0)
        rows.setFilter(try tree.search("e").nodes)
        #expect(pointers(rows) == ["", "/d", "/d/0", "/d/0/e", "/d/1", "/d/1/e"])
        rows.setFilter(try tree.search("a").nodes)
        #expect(pointers(rows) == ["", "/a"])
        // A match can be opened to see what's in it.
        rows.toggle(row: 1)
        #expect(pointers(rows) == ["", "/a", "/a/b"])
        rows.setFilter(nil)
        #expect(pointers(rows) == ["", "/a", "/d", "/f"])
    }

    @Test func staysOpenWhenTheDocumentChanges() throws {
        var rows = TreeRows(tree: try tree(document), showing: 0)
        rows.reveal(try #require(rows.tree.node(atPointer: "/a/b/0")))
        rows.reveal(try #require(rows.tree.node(atPointer: "/d/1/e")))
        let changed = rows.carried(to: try tree(#"{"new": {}, "d": [0, {"e": 5, "g": 1}], "a": {"b": [1]}}"#))
        #expect(pointers(changed) == ["", "/new", "/d", "/d/0", "/d/1", "/d/1/e", "/d/1/g", "/a", "/a/b", "/a/b/0"])
    }
}

struct SearchTests {
    @Test func ignoresCaseAndReadsEscapes() throws {
        let tree = try tree(#"{"Total": "caf\u00e9", "x": "SubTOTAL", "n": 1234, "t": true, "u": "Été"}"#)
        func found(_ text: String) throws -> [String] { try tree.search(text).nodes.map { tree.path($0).pointer } }
        #expect(try found("total") == ["/Total", "/x"])
        #expect(try found("CAFÉ") == ["/Total"])
        #expect(try found("été") == ["/u"])
        #expect(try found("23") == ["/n"])
        #expect(try found("tru") == ["/t"])
        #expect(try found("") == [])
    }
}

struct ComparisonTests {
    private func changes(_ before: String, _ after: String) throws -> [String] {
        try JSONComparison(before: tree(before), after: tree(after)).changes.map { "\($0.kind) \($0.path.pointer)" }
    }

    @Test func ignoresHowValuesAreWritten() throws {
        #expect(try changes(#"{"a": 1.0, "b": "é", "c": [100]}"#, #"{ "c": [1e2], "b": "\u00e9", "a": 1 }"#) == [])
        #expect(try changes("[-1, 1, 10]", "[1, 1, 100]") != [])
    }

    @Test func findsChangedAddedAndRemovedKeys() throws {
        #expect(
            try changes(#"{"a": 1, "b": {"c": 2, "d": 3}}"#, #"{"b": {"c": 9, "e": 3}, "f": null}"#) == [
                "removed /a", "removed /b/d", "changed /b/c", "added /b/e", "added /f",
            ])
        #expect(try changes(#"{"a": 1}"#, #"{"a": [1]}"#) == ["changed /a"])
    }

    @Test func matchesArrayItemsThatMoved() throws {
        #expect(try changes("[1, 2, 3, 4]", "[0, 1, 2, 4]") == ["added /0", "removed /2"])
        #expect(
            try changes(#"[{"id": 1, "v": 1}, {"id": 2, "v": 2}]"#, #"[{"id": 2, "v": 3}, {"id": 3, "v": 1}]"#) == ["removed /0", "changed /0/v", "added /1"])
    }

    @Test func matchesLongArrays() throws {
        let before = (0..<3_000).map { "\"item \($0)\"" }
        var after = before
        after.remove(at: 1_500)
        after.insert("\"new\"", at: 10)
        after.swapAt(2_990, 2_991)
        let comparison = try JSONComparison(
            before: tree("[\(before.joined(separator: ","))]"), after: tree("[\(after.joined(separator: ","))]"))
        #expect(comparison.added + comparison.removed + comparison.changed <= 4)
    }
}

struct EditorSupportTests {
    @Test func colorsALine() {
        let line = #"  "a\"b" : "x", 12.5e3 true nope"#
        let tokens = JSONHighlighter.tokens(in: line).filter { $0.kind != .punctuation }
        #expect(tokens.map(\.kind) == [.key, .escape, .string, .number, .boolean, .invalid])
        #expect((line as NSString).substring(with: tokens[0].range) == #""a\"b""#)
    }

    @Test(arguments: [(#"c\"d": "x", 1"#, [JSONTokenKind.key, .escape, .string, .number]), (#"", true"#, [.string, .boolean]), ("no end", [.string])])
    func colorsTheRestOfALineSplitInAString(rest: String, kinds: [JSONTokenKind]) {
        let tokens = JSONHighlighter.tokens(in: rest, startsInString: true).filter { $0.kind != .punctuation }
        #expect(tokens.map(\.kind) == kinds)
        #expect(tokens.first?.range.location == 0)
    }

    @Test func keepsLineStartsWhileEditing() {
        var random = SeededGenerator(state: 3)
        let text = NSMutableString(string: "a\nbc\n\nd")
        var index = LineIndex(text)
        for _ in 0..<2_000 {
            let start = Int.random(in: 0...text.length, using: &random)
            let length = Int.random(in: 0...min(4, text.length - start), using: &random)
            let replacement = String((0..<Int.random(in: 0...4, using: &random)).map { _ in "x\ny\n".randomElement(using: &random)! })
            text.replaceCharacters(in: NSRange(location: start, length: length), with: replacement)
            let new = (replacement as NSString).length
            index.update(text, edited: NSRange(location: start, length: new), delta: new - length)
            #expect(index.starts == LineIndex(text).starts)
        }
        #expect(index.line(at: 0) == 1)
        #expect(index.line(at: text.length) == index.count)
    }

    @Test func listsPlacesOncePerArray() throws {
        let tree = try tree(#"{"orders": [{"id": 1}, {"id": 2, "a b": []}], "n": 1}"#)
        let places = try tree.places()
        #expect(places.map(\.path) == ["orders", "orders[]", "orders[].id", "orders[][\"a b\"]", "n"])
        #expect(places[2].count == 2)
    }
}
