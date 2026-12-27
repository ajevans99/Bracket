import Foundation
import Testing

@testable import BracketCore

@Suite("Folding")
struct FoldingTests {
    private static let order = """
        {
          "id": "A [1",
          "items": [
            { "sku": "x" },
            {
              "sku": "y"
            }
          ],
          "customer": {
            "name": "Maya"
          }, "tags": [
            1
          ],
          "none": [
          ]
        }
        """

    /// The text with what's hidden left out.
    private func visible(_ text: String, _ folds: Folds) -> String {
        let result = NSMutableString(string: text)
        for range in folds.hidden.reversed() { result.deleteCharacters(in: range) }
        return result as String
    }

    @Test(
        arguments: [
            (#"  "a": ["#, 7), (#"  "a": [{"#, 8), (#"  }, "b": {"#, 10), (#"  "a": [1, 2],"#, nil), (#"  "a": "[","#, nil), (#"  "a\"[": {"#, 10),
            ("  }", nil), ("", nil),
            ("[ {}, [", 6),
        ] as [(String, Int?)])
    func findsWhatALineOpens(_ line: String, _ expected: Int?) { #expect(Folding.opening(inLine: line as NSString) == expected) }

    @Test func hidesTheLinesBetween() throws {
        let text = Self.order as NSString
        let fold = try #require(Folding.fold(in: text, at: text.range(of: "[\n    {").location))
        #expect(fold.count == 2)
        #expect(!fold.isObject)
        #expect(visible(Self.order, Folds([fold])).contains("\"items\": [\n  ],\n  \"customer\""))
        // Nothing's between these, or nothing closes it.
        #expect(Folding.fold(in: text, at: text.range(of: "[\n  ]").location) == nil)
        #expect(Folding.fold(in: "[\n1,\n2" as NSString, at: 0) == nil)
        #expect(Folding.fold(in: "[\r\n1\r\n]" as NSString, at: 0)?.hidden == NSRange(location: 3, length: 3))
    }

    @Test func findsWhatIsVisibleInARange() {
        let folds = Folds([10, 30].map { Fold(opening: $0 - 2, hidden: NSRange(location: $0, length: 10), count: 1, isObject: true) })
        func visible(_ start: Int, _ end: Int) -> [Range<Int>] {
            folds.visible(in: NSRange(location: start, length: end - start)).compactMap(Range.init)
        }
        #expect(visible(0, 50) == [0..<10, 20..<30, 40..<50])
        #expect(visible(12, 35) == [20..<30])
        #expect(visible(20, 30) == [20..<30])
        #expect(visible(12, 18).isEmpty)
        #expect(Folds().visible(in: NSRange(location: 3, length: 4)) == [NSRange(location: 3, length: 4)])
    }

    @Test func foldsEverythingButTheOutside() {
        let folds = Folds(Folding.all(in: Self.order as NSString))
        #expect(
            visible(Self.order, folds) == """
                {
                  "id": "A [1",
                  "items": [
                  ],
                  "customer": {
                  }, "tags": [
                  ],
                  "none": [
                  ]
                }
                """)
        #expect(folds.all.count == 4)
        #expect(folds.hidden.count == 3)
        // With too many, the inner ones stay open.
        #expect(Folding.all(in: Self.order as NSString, limit: 3).count == 3)
    }

    @Test("A string that isn't closed doesn't take the rest of the text with it")
    func survivesMistakes() {
        #expect(Folding.all(in: "{\n\"a\": \"x,\n\"b\": [\n1\n]\n}" as NSString).count == 1)
        #expect(Folding.all(in: "]]}\n[\n{\n1\n}\n]" as NSString).count == 1)
    }

    @Test func movesAlongWithEdits() throws {
        var text = Self.order as NSString
        let original = Folds(Folding.all(in: text))
        let shown = visible(text as String, original)
        func edit(_ target: String, _ replacement: String) -> (folds: Folds, didOpen: Bool) {
            text = Self.order as NSString
            let range = text.range(of: target)
            text = text.replacingCharacters(in: range, with: replacement) as NSString
            var folds = original
            let length = (replacement as NSString).length
            let didOpen = folds.update(edited: NSRange(location: range.location, length: length), delta: length - range.length)
            return (folds, didOpen)
        }
        // On an earlier line, and on the line of the opening bracket before it.
        for (target, replacement) in [("A [1", "B"), ("items", "all items"), ("\"tags\"", "\n\"tags\"")] {
            let (folds, didOpen) = edit(target, replacement)
            #expect(!didOpen)
            #expect(visible(text as String, folds) == shown.replacing(target, with: replacement))
        }
        // Inside of one, only that one opens, and what's inside it stays.
        let (folds, didOpen) = edit("\"x\"", "\"long\"")
        #expect(didOpen)
        #expect(folds.all.count == 3)
        #expect(visible(text as String, folds).contains("{ \"sku\": \"long\" },\n    {\n    }\n  ],"))
        #expect(edit(Self.order, "{}").folds.isEmpty)
    }

    @Test func opensWhatHidesAPlace() {
        var folds = Folds(Folding.all(in: Self.order as NSString))
        let place = (Self.order as NSString).range(of: "\"y\"")
        #expect(folds.hiding(place.location) != nil)
        let didReveal = folds.reveal(place)
        #expect(didReveal)
        #expect(folds.hiding(place.location) == nil)
        #expect(folds.all.count == 2)
        let revealsAgain = folds.reveal(place)
        #expect(!revealsAgain)
        #expect(folds.hiding(0) == nil)
    }
}

@Suite("Pinned lines")
struct PinnedLineTests {
    private static let text = """
        {
          "shop": { "name": "a",
            "orders": [
              { "id": 1 },
              {
                "id": 2,
                "lines": [
                  [
                    7,
                    8
                  ]
                ]
              }
            ]
          },
          "end": 1
        }
        """

    /// What's pinned when the line with `target` is at the top.
    private func pinned(_ target: String) throws -> String {
        let tree = try JSONTree.parse(Self.text)
        let text = Self.text as NSString
        let line = text.lineRange(for: text.range(of: target)).location
        return tree.pinnedLines(over: tree.source.byteOffset(ofUTF16: line)).map { pinned in
            let key = tree.source.string(in: pinned.offset..<tree.source.count).dropFirst().prefix { $0 != "\"" }
            return ([String(key)] + pinned.positions.map { "\($0.index)/\($0.count)" }).joined(separator: " ")
        }.joined(separator: ", ")
    }

    @Test(
        arguments: [
            // Nothing over the start, and nothing for a line's own values.
            ("\"shop\"", ""), ("\"orders\"", "shop"), ("\"id\": 1", "shop, orders 1/2"), ("\"id\": 2", "shop, orders 2/2"),
            // An array in an array has no key, so its place goes with the one that has.
            ("7,", "shop, orders 2/2, lines 1/1 1/2"), ("8", "shop, orders 2/2, lines 1/1 2/2"),
            // At its closing bracket it's done.
            ("  },\n  \"end\"", ""), ("    ]\n  },", "shop"), ("\"end\"", ""),
        ])
    func pins(_ target: String, _ expected: String) throws { #expect(try pinned(target) == expected) }
}
