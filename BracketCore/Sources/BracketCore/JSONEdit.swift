import Foundation

/// A change to a document's text that replaces some of its bytes.
public struct TextEdit: Sendable, Hashable {
    public var range: Range<Int>
    public var replacement: String

    public init(range: Range<Int>, replacement: String) {
        self.range = range
        self.replacement = replacement
    }
}

/// Changes to a tree, made as small changes to its text so everything else stays as it was written.
extension JSONTree {
    public func replacingValue(_ node: Node, with json: String) -> TextEdit {
        TextEdit(range: range(node), replacement: json)
    }

    /// `nil` if the value has no key.
    public func renamingKey(_ node: Node, to key: String) -> TextEdit? {
        keyRange(node).map { TextEdit(range: $0, replacement: JSONText.quoted(key)) }
    }

    /// Removes a value with its key and the comma that goes with it. `nil` for the root.
    public func removing(_ node: Node) -> TextEdit? {
        guard let parent = parent(node) else { return nil }
        let member = memberRange(node)
        if end(node) < end(parent) {
            return TextEdit(range: member.lowerBound..<memberRange(end(node)).lowerBound, replacement: "")
        }
        if let previous = previousSibling(node) {
            return TextEdit(range: range(previous).upperBound..<member.upperBound, replacement: "")
        }
        let container = range(parent)
        return TextEdit(range: container.lowerBound + 1..<container.upperBound - 1, replacement: "")
    }

    /// Adds a value at the end of a container, laid out like the values already there.
    public func appending(_ json: String, key: String? = nil, to container: Node, indent: JSONFormatter.Indent = .twoSpaces) -> TextEdit {
        appending(texts: [(key.map { JSONText.quoted($0) + ": " } ?? "") + json], to: container, indent: indent)
    }

    /// Adds keys and their values at the end of an object, laid out like the ones already there.
    func appending(_ members: [(key: String, json: String)], to object: Node, indent: JSONFormatter.Indent) -> TextEdit {
        appending(texts: members.map { JSONText.quoted($0.key) + ": " + $0.json }, to: object, indent: indent)
    }

    private func appending(texts: [String], to container: Node, indent: JSONFormatter.Indent) -> TextEdit {
        let range = range(container)
        if let last = lastChild(container) {
            let end = self.range(last).upperBound
            let separator = "," + separator(in: container)
            return TextEdit(range: end..<end, replacement: texts.map { separator + $0 }.joined())
        }
        let outer = lineIndent(at: range.lowerBound)
        let newline = source.lineEnding
        let line = newline + outer + indent.text
        return TextEdit(range: range.lowerBound + 1..<range.upperBound - 1, replacement: line + texts.joined(separator: "," + line) + newline + outer)
    }

    /// Adds a copy of a value after it. A key gets a number so it doesn't repeat. `nil` for the root.
    public func duplicating(_ node: Node) -> TextEdit? {
        guard let parent = parent(node) else { return nil }
        let end = range(node).upperBound
        var copy = text(node)
        if let key = key(node) { copy = JSONText.quoted(unusedKey(like: key, in: parent)) + ": " + copy }
        return TextEdit(range: end..<end, replacement: "," + separator(in: parent) + copy)
    }

    /// A key that `object` doesn't have: `key`, or `key 2` and so on.
    public func unusedKey(like key: String, in object: Node) -> String {
        guard child(object, key: key) != nil else { return key }
        var number = 2
        while child(object, key: "\(key) \(number)") != nil { number += 1 }
        return "\(key) \(number)"
    }

    private func previousSibling(_ node: Node) -> Node? {
        guard let parent = parent(node), ordinal(node) > 0 else { return nil }
        // The node just before is in the previous sibling, or is it.
        var previous = node - 1
        while let above = self.parent(previous), above != parent { previous = above }
        return previous
    }

    private func lastChild(_ container: Node) -> Node? {
        guard childCount(container) > 0 else { return nil }
        var last = end(container) - 1
        while let above = parent(last), above != container { last = above }
        return last
    }

    /// The whitespace between a container's values: what's before its second, or else its first.
    private func separator(in container: Node) -> String {
        let first = container + 1
        if childCount(container) > 1 { return whitespace(before: memberRange(end(first)).lowerBound) }
        let space = whitespace(before: memberRange(first).lowerBound)
        return space.isEmpty ? " " : space
    }

    private func whitespace(before offset: Int) -> String {
        var start = offset
        while start > 0, JSONByte.isWhitespace(source.bytes[start - 1]) { start -= 1 }
        return source.string(in: start..<offset)
    }

    private func lineIndent(at offset: Int) -> String {
        var start = offset
        while start > 0, source.bytes[start - 1] != JSONByte.newline { start -= 1 }
        var end = start
        while end < offset, source.bytes[end] == JSONByte.space || source.bytes[end] == JSONByte.tab { end += 1 }
        return source.string(in: start..<end)
    }
}
