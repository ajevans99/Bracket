import Foundation
import OrderedJSON
import Testing

@testable import BracketCore

struct ParserTests {
    @Test func keepsPositionsOfEveryValue() throws {
        let tree = try tree(#"{ "a": [1, {"b\n": "x"}], "ç": true }"#)
        #expect(tree.count == 6)
        #expect(tree.text(0) == tree.source.string)
        let b = try #require(tree.node(at: JSONPath([.key("a"), .index(1), .key("b\n")])))
        #expect(tree.text(b) == #""x""#)
        #expect(tree.keyRange(b).map(tree.source.string(in:)) == #""b\n""#)
        #expect(tree.path(b).pointer == "/a/1/b\n")
        #expect(tree.path(b).expression == #"a[1]["b\n"]"#)
        #expect(tree.node(atPointer: "/ç").flatMap(tree.boolean) == true)
        #expect(tree.depth == 3)
    }

    @Test func findsTheInnermostValueAtAnOffset() throws {
        let tree = try tree(#"{"a": [10, 20], "b": {}}"#)
        func value(at text: String) -> String {
            let offset = tree.source.string.utf8Offset(of: text)
            return tree.path(tree.node(containing: offset)).pointer
        }
        #expect(value(at: "a") == "/a")
        #expect(value(at: "20") == "/a/1")
        #expect(value(at: "{}") == "/b")
        #expect(tree.node(containing: 0) == JSONTree.root)
        #expect(tree.node(containing: 1_000) == JSONTree.root)
    }

    @Test(arguments: [
        ("[1,]", "Remove the comma after the last item.", 1, 3),
        (#"{"a": 1 "b": 2}"#, "Add a comma before this key.", 1, 9),
        ("{a: 1}", "Put double quotes around this key.", 1, 2),
        ("{'a': 1}", "Use double quotes around keys.", 1, 2),
        ("[\n  1,\n  // no\n  2]", "JSON doesn’t allow comments.", 3, 3),
        ("[NaN]", "JSON has no NaN or infinity.", 1, 2),
        ("[True]", "Write true in lowercase.", 1, 2),
        ("[01]", "Numbers can’t start with a zero.", 1, 2),
        (#"["a]"#, "This string has no closing quotation mark.", 1, 2),
        (#"["\x"]"#, "JSON has no such escape. To write a backslash, use \\\\.", 1, 3),
        (#"{"a"}"#, "Add a colon and a value after this key.", 1, 2),
        (#"{"a":}"#, "This key has no value.", 1, 2),
        ("[1", "This array has no closing bracket.", 1, 1),
        ("{} {}", "There’s more text after the end of the JSON.", 1, 4),
        ("", "The document is empty.", 1, 1),
        ("[1}", "Close this array with a bracket.", 1, 3),
        ("[tru]", "Put double quotes around text.", 1, 2),
    ])
    func explainsSyntaxErrors(_ json: String, _ message: String, _ line: Int, _ column: Int) throws {
        let error = #expect(throws: JSONSyntaxError.self) { try tree(json) }
        #expect(error?.message == message)
        #expect(error?.line == line)
        #expect(error?.column == column)
    }

    @Test func findsRepeatedKeys() throws {
        let small = try tree(#"{"a": 1, "b": {"a": 2}, "\u0061": 3}"#)
        #expect(small.duplicateKeys.map { small.path($0).pointer + small.text($0) } == ["/a3"])
        #expect(small.child(0, key: "a").map(small.text) == "3")
        let members = (0..<40).map { "\"k\($0 % 39)\": \($0)" }.joined(separator: ",")
        let large = try tree("{\(members)}")
        #expect(large.duplicateKeys.map(large.text) == ["39"])
    }

    @Test func limitsNesting() throws {
        let deepest = String(repeating: "[", count: JSONTree.depthLimit) + String(repeating: "]", count: JSONTree.depthLimit)
        #expect(try tree(deepest).depth == JSONTree.depthLimit)
        #expect(throws: JSONSyntaxError.self) { try tree("[" + deepest + "]") }
    }

    /// Bracket's parser must accept exactly what swift-json-schema's does, and read the same values.
    @Test func agreesWithSwiftJSONSchema() throws {
        let seeds = [
            #"{"a": [1, -2.5e+3, "x\u00e9\ud83d\ude00\n", true, false, null], "b": {"c": {}, "d": []}, "é": "日本"}"#,
            "[0, 0.1, 1E5, \"\\\\\\/\\b\\f\\r\\t\"]", " \"scalar\" ", "-0", "\r\n[ ]\t",
        ]
        let pieces = ["{", "}", "[", "]", ",", ":", "\"", "\\", "0", "1", "-", ".", "e", "+", "t", "true", "null", " ", "\n", "u", "\\u12", "é", "\u{1}", "/"]
        var random = SeededGenerator(state: 7)
        var accepted = 0
        for _ in 0..<60_000 {
            var text = Array(seeds.randomElement(using: &random)!)
            for _ in 0..<Int.random(in: 0...3, using: &random) {
                let place = Int.random(in: 0...text.count, using: &random)
                if Bool.random(using: &random), place < text.count {
                    text.remove(at: place)
                } else {
                    text.insert(contentsOf: pieces.randomElement(using: &random)!, at: place)
                }
            }
            let json = String(text)
            let expected = try? JSONValue.parse(json)
            let actual = (try? tree(json))?.jsonValue()
            guard expected != actual else {
                accepted += expected == nil ? 0 : 1
                continue
            }
            Issue.record("Disagrees about \(json.debugDescription): \(String(describing: expected)) or \(String(describing: actual))")
            return
        }
        #expect(accepted > 5_000)
    }

    @Test func convertsOffsetsBetweenEncodings() {
        let string = String(repeating: "aé日😀\n", count: 700)
        let text = SourceText(string)
        let utf16 = Array(string.utf16)
        var byte = 0
        var unit = 0
        for character in string.unicodeScalars {
            #expect(text.utf16Offset(ofByte: byte) == unit)
            #expect(text.byteOffset(ofUTF16: unit) == byte)
            byte += UTF8.width(character)
            unit += UTF16.width(character)
        }
        #expect(text.utf16Offset(ofByte: text.count) == utf16.count)
        #expect(text.byteOffset(ofUTF16: utf16.count) == text.count)
        #expect(text.position(ofByte: text.count).line == 701)
    }

    @Test func keepsAFilesEncoding() throws {
        let text = SourceText("{\"é\": \"😀\"}")
        for encoding in [FileEncoding.utf8, .utf8WithBOM, .utf16LittleEndian, .utf16BigEndian] {
            let decoded = try #require(FileEncoding.decode(encoding.encode(text)))
            #expect(decoded.text == text)
            #expect(decoded.encoding == encoding)
        }
        #expect(FileEncoding.decode(Data([0x22, 0xC3, 0x22])) == nil)
    }

    @Test(arguments: [
        ("/orders/0/a~1b", ["orders", "0", "a/b"]), ("orders[0].total", ["orders", "0", "total"]), ("$.a[\"b c\"].0", ["a", "b c", "0"]), ("a.b", ["a", "b"]),
    ])
    func readsTypedPaths(_ text: String, _ tokens: [String]) {
        #expect(JSONPath.typedTokens(text) == tokens)
    }
}

extension String {
    func utf8Offset(of text: String) -> Int { utf8.distance(from: startIndex, to: range(of: text)!.lowerBound) }
}
