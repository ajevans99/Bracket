import Foundation

/// Rewrites a document's whitespace, and optionally the order of its keys. Numbers, strings and
/// repeated keys stay exactly as they were written.
public struct JSONFormatter: Sendable, Hashable {
    public enum Indent: String, Sendable, Hashable, CaseIterable {
        case twoSpaces, fourSpaces, tab

        public var text: String {
            switch self {
            case .twoSpaces: "  "
            case .fourSpaces: "    "
            case .tab: "\t"
            }
        }
    }

    public enum Style: Sendable, Hashable {
        case pretty(Indent)
        case minified
    }

    public var style: Style
    public var sortsKeys: Bool

    public init(style: Style, sortsKeys: Bool = false) {
        self.style = style
        self.sortsKeys = sortsKeys
    }

    /// The whole document, keeping how its lines end and whether the last one does.
    public func format(_ tree: JSONTree) throws -> SourceText {
        var output = try format(tree, node: JSONTree.root, lineEnding: tree.source.lineEnding)
        if style != .minified, tree.source.bytes.last == JSONByte.newline { output.append(contentsOf: tree.source.lineEnding.utf8) }
        return SourceText(utf8: output)
    }

    /// One value, laid out as if it were a document.
    public func string(_ tree: JSONTree, node: JSONTree.Node) -> String {
        String(decoding: (try? format(tree, node: node, lineEnding: "\n")) ?? [], as: UTF8.self)
    }

    private func format(_ tree: JSONTree, node root: JSONTree.Node, lineEnding: String) throws -> [UInt8] {
        let indent: [UInt8]
        let newline: [UInt8]
        switch style {
        case .pretty(let unit):
            indent = Array(unit.text.utf8)
            newline = Array(lineEnding.utf8)
        case .minified:
            indent = []
            newline = []
        }
        var output: [UInt8] = []
        output.reserveCapacity(style == .minified ? tree.range(root).count : tree.range(root).count * 5 / 4)
        let bytes = tree.source.bytes

        func breakLine(_ depth: Int) {
            guard !newline.isEmpty else { return }
            output.append(contentsOf: newline)
            for _ in 0..<depth { output.append(contentsOf: indent) }
        }

        // Each frame is a container's remaining children: its place in document order, or a sorted
        // list when keys are being sorted.
        struct Frame {
            var node: Int
            var next: Int
            var sorted: [Int]?
            var position = 0
        }
        var stack: [Frame] = []
        var written = 0

        func write(_ node: Int, withKey: Bool) {
            if withKey, let key = tree.keyRange(node) {
                output.append(contentsOf: bytes[key])
                output.append(JSONByte.colon)
                if !newline.isEmpty { output.append(JSONByte.space) }
            }
            guard tree.kind(node).isContainer, tree.childCount(node) > 0 else {
                if tree.kind(node).isContainer {
                    output.append(
                        contentsOf: tree.kind(node) == .object ? [JSONByte.openBrace, JSONByte.closeBrace] : [JSONByte.openBracket, JSONByte.closeBracket])
                } else {
                    output.append(contentsOf: bytes[tree.range(node)])
                }
                return
            }
            output.append(tree.kind(node) == .object ? JSONByte.openBrace : JSONByte.openBracket)
            stack.append(Frame(node: node, next: node + 1, sorted: sortsKeys && tree.kind(node) == .object ? Self.sortedChildren(tree, node) : nil))
        }

        write(root, withKey: false)
        while var frame = stack.popLast() {
            let child: Int?
            if let sorted = frame.sorted {
                child = frame.position < sorted.count ? sorted[frame.position] : nil
            } else {
                child = frame.next < tree.end(frame.node) ? frame.next : nil
            }
            guard let child else {
                breakLine(stack.count)
                output.append(tree.kind(frame.node) == .object ? JSONByte.closeBrace : JSONByte.closeBracket)
                continue
            }
            if frame.position > 0 { output.append(JSONByte.comma) }
            frame.position += 1
            frame.next = tree.end(child)
            stack.append(frame)
            breakLine(stack.count)
            write(child, withKey: true)
            written += 1
            if written & 0xFFFF == 0 { try Task.checkCancellation() }
        }
        return output
    }

    /// Members in order of their keys' code points. Repeated keys keep their order, so the last one
    /// still wins.
    private static func sortedChildren(_ tree: JSONTree, _ node: Int) -> [Int] {
        tree.children(node).map { (key: Array((tree.key($0) ?? "").utf8), node: $0) }
            .sorted { $0.key == $1.key ? $0.node < $1.node : $0.key.lexicographicallyPrecedes($1.key) }
            .map(\.node)
    }
}
