import Foundation

/// An object or array whose inside is hidden in the editor. Places are in UTF-16 units.
///
/// Only whole lines are hidden: those after the one with the opening bracket and before the one with the
/// closing bracket. Those two stay, so what's left still reads as JSON.
public struct Fold: Sendable, Hashable {
    /// The opening bracket.
    public var opening: Int
    public var hidden: NSRange
    /// How many values are in it.
    public var count: Int
    public var isObject: Bool
}

/// Finds what can be folded, from the text alone. It doesn't have to be valid JSON.
public enum Folding {
    /// The bracket that a line opens and doesn't close, which the lines after it are inside of. The last, if
    /// there are more.
    ///
    /// - Returns: Its place in the line.
    public static func opening(inLine line: NSString) -> Int? {
        guard line.length <= JSONTyping.lineLimit else { return nil }
        var open: [Int] = []
        var isInString = false
        var index = 0
        while index < line.length {
            switch line.character(at: index) {
            case 0x5C where isInString: index += 1
            case 0x22: isInString.toggle()
            case 0x7B where !isInString, 0x5B where !isInString: open.append(index)
            case 0x7D where !isInString, 0x5D where !isInString: _ = open.popLast()
            default: break
            }
            index += 1
        }
        return open.last
    }

    /// The fold for a bracket, or `nil` if there are no lines between it and the one that closes it.
    public static func fold(in text: NSString, at opening: Int) -> Fold? {
        var scanner = FoldScanner(text: text, start: opening, limit: 1)
        return scanner.scan(stopsAtFirst: true).first
    }

    /// Every fold there is inside of the outermost object or array, in order. If there are more than
    /// `limit`, only the outer ones.
    public static func all(in text: NSString, limit: Int = 20_000) -> [Fold] {
        var scanner = FoldScanner(text: text, start: 0, limit: limit)
        return scanner.scan(stopsAtFirst: false)
    }
}

private struct FoldScanner {
    private struct Frame {
        var opening: Int
        var isObject: Bool
        var commas = 0
        var hasContent = false
        /// Where the line after the opening bracket's starts.
        var nextLine: Int?
    }

    let text: NSString
    let start: Int
    let limit: Int

    mutating func scan(stopsAtFirst: Bool) -> [Fold] {
        var stack: [Frame] = []
        var folds: [(fold: Fold, depth: Int)] = []
        // A line has one fold, for the last bracket it opens.
        var foldedLines: Set<Int> = []
        var isInString = false
        var isEscaped = false
        var lineStart = start
        var buffer = [unichar](repeating: 0, count: 16_384)
        var location = start
        while location < text.length {
            let count = min(buffer.count, text.length - location)
            text.getCharacters(&buffer, range: NSRange(location: location, length: count))
            for offset in 0..<count {
                let unit = buffer[offset]
                let index = location + offset
                if unit == 0x0A {
                    // Strings end with their line, so a missing mark doesn't take the rest of the text along.
                    (isInString, isEscaped) = (false, false)
                    lineStart = index + 1
                    // Those opened on earlier lines have theirs.
                    var frame = stack.count - 1
                    while frame >= 0, stack[frame].nextLine == nil {
                        stack[frame].nextLine = lineStart
                        frame -= 1
                    }
                    continue
                }
                if isInString {
                    if isEscaped { isEscaped = false } else if unit == 0x5C { isEscaped = true } else if unit == 0x22 { isInString = false }
                    continue
                }
                switch unit {
                case 0x20, 0x09, 0x0D: continue
                case 0x7B, 0x5B:
                    if !stack.isEmpty { stack[stack.count - 1].hasContent = true }
                    stack.append(Frame(opening: index, isObject: unit == 0x7B))
                case 0x7D, 0x5D:
                    guard let frame = stack.popLast() else { continue }
                    if let nextLine = frame.nextLine, nextLine < lineStart, stopsAtFirst ? stack.isEmpty : !stack.isEmpty, foldedLines.insert(nextLine).inserted
                    {
                        let fold = Fold(
                            opening: frame.opening, hidden: NSRange(location: nextLine, length: lineStart - nextLine),
                            count: frame.hasContent ? frame.commas + 1 : 0, isObject: frame.isObject)
                        folds.append((fold, stack.count))
                    }
                    if stopsAtFirst, stack.isEmpty { return folds.map(\.fold) }
                case 0x2C: if !stack.isEmpty { stack[stack.count - 1].commas += 1 }
                case 0x22:
                    isInString = true
                    fallthrough
                default: if !stack.isEmpty { stack[stack.count - 1].hasContent = true }
                }
            }
            location += count
        }
        if folds.count > limit {
            var perDepth: [Int: Int] = [:]
            for fold in folds { perDepth[fold.depth, default: 0] += 1 }
            var (depth, total) = (1, perDepth[1] ?? 0)
            while let next = perDepth[depth + 1], total + next <= limit { (depth, total) = (depth + 1, total + next) }
            folds.removeAll { $0.depth > depth }
        }
        return folds.map(\.fold).sorted { $0.opening < $1.opening }
    }
}

/// What's folded in a text that goes on changing.
public struct Folds: Sendable, Hashable {
    /// In order. One can be inside another, to still be folded when that one opens.
    public private(set) var all: [Fold] = []
    /// What's hidden by the outermost ones, in order.
    public private(set) var hidden: [NSRange] = []

    public init(_ folds: [Fold] = []) {
        all = folds.sorted { $0.opening < $1.opening }
        findHidden()
    }

    public var isEmpty: Bool { all.isEmpty }

    /// The hidden lines that a place is in.
    public func hiding(_ location: Int) -> NSRange? {
        let next = hidden.partitioningIndex { $0.location > location }
        guard next > 0, NSLocationInRange(location, hidden[next - 1]) else { return nil }
        return hidden[next - 1]
    }

    /// The parts of a range that aren't hidden.
    public func visible(in range: NSRange) -> [NSRange] {
        var result: [NSRange] = []
        var start = range.location
        var index = max(hidden.partitioningIndex { $0.location > start } - 1, 0)
        while index < hidden.count, hidden[index].location < NSMaxRange(range) {
            if hidden[index].location > start { result.append(NSRange(location: start, length: hidden[index].location - start)) }
            start = max(start, NSMaxRange(hidden[index]))
            index += 1
        }
        if start < NSMaxRange(range) { result.append(NSRange(location: start, length: NSMaxRange(range) - start)) }
        return result
    }

    /// The fold that starts on a line, given the line's range.
    public func fold(onLine line: NSRange) -> Fold? {
        let first = all.partitioningIndex { $0.opening >= line.location }
        return first < all.count && all[first].opening < NSMaxRange(line) ? all[first] : nil
    }

    public mutating func insert(_ fold: Fold) {
        all.removeAll { $0.opening == fold.opening }
        all.insert(fold, at: all.partitioningIndex { $0.opening > fold.opening })
        findHidden()
    }

    public mutating func remove(_ fold: Fold) {
        all.removeAll { $0.opening == fold.opening }
        findHidden()
    }

    /// Opens every fold that hides part of a range. Returns whether any did.
    public mutating func reveal(_ range: NSRange) -> Bool {
        let count = all.count
        all.removeAll { NSLocationInRange(range.location, $0.hidden) || NSIntersectionRange($0.hidden, range).length > 0 }
        guard all.count != count else { return false }
        findHidden()
        return true
    }

    /// Moves along with an edit that left `range` new and changed the text's length by `delta`. A fold that's
    /// edited opens. Returns whether any did.
    public mutating func update(edited range: NSRange, delta: Int) -> Bool {
        guard !all.isEmpty else { return false }
        let oldEnd = NSMaxRange(range) - delta
        let count = all.count
        all = all.compactMap { fold in
            if fold.opening >= oldEnd {
                var fold = fold
                fold.opening += delta
                fold.hidden.location += delta
                return fold
            }
            // Before its opening bracket, on the same line or an earlier one, was the case above.
            return NSMaxRange(fold.hidden) <= range.location ? fold : nil
        }
        findHidden()
        return all.count != count
    }

    private mutating func findHidden() {
        hidden = all.reduce(into: []) { result, fold in
            if let last = result.last, fold.hidden.location < NSMaxRange(last) { return }
            result.append(fold.hidden)
        }
    }
}

/// A line that stays at the top of the editor, because what's under it is inside of what it opens.
public struct PinnedLine: Sendable, Hashable {
    /// Where its key starts, in bytes.
    public var offset: Int
    /// For an array, which of its values is under it, from 1, and out of how many. Outermost first, for arrays
    /// directly inside of arrays.
    public var positions: [Position]

    public struct Position: Sendable, Hashable {
        public var index: Int
        public var count: Int
    }
}

extension JSONTree {
    /// The keys that lead to a place in the text, for those that are on lines before it.
    ///
    /// A bracket by itself doesn't say anything, so an array's values aren't here. Which one it is goes with
    /// the array.
    ///
    /// - Parameter lineStart: Where the line at the top starts, in bytes.
    public func pinnedLines(over lineStart: Int) -> [PinnedLine] {
        var place = lineStart
        while place < source.count, JSONByte.isWhitespace(source.bytes[place]) { place += 1 }
        guard place < source.count else { return [] }
        // From the top of the document to the value the line starts with.
        var path: [Node] = []
        var current: Node? = node(containing: place)
        while let node = current {
            path.insert(node, at: 0)
            current = parent(node)
        }
        var result: [PinnedLine] = []
        for (index, node) in path.enumerated() {
            let range = range(node)
            // Not one that starts here, or whose closing bracket this is.
            guard kind(node).isContainer, range.lowerBound < lineStart, place + 1 < range.upperBound else { break }
            var position: PinnedLine.Position?
            if kind(node) == .array, index + 1 < path.count { position = .init(index: ordinal(path[index + 1]) + 1, count: childCount(node)) }
            if let key = keyRange(node) {
                result.append(PinnedLine(offset: key.lowerBound, positions: position.map { [$0] } ?? []))
            } else if let position, !result.isEmpty {
                result[result.count - 1].positions.append(position)
            }
        }
        return result
    }
}
