import Foundation

/// The kinds of text in JSON an editor colors.
public enum JSONTokenKind: Sendable, Hashable {
    case key, string, number, boolean, null, punctuation, invalid
    /// A backslash and what it escapes. Follows the key or string it's in.
    case escape
}

public struct JSONToken: Sendable, Hashable {
    public var kind: JSONTokenKind
    /// In UTF-16 units from the start of the text.
    public var range: NSRange
}

/// Finds what to color in a line of JSON. A line never depends on the ones before it, because JSON
/// strings can't span lines, so an editor colors only the lines it shows.
public enum JSONHighlighter {
    /// - Parameter startsInString: Whether `line` is the rest of a line that was split inside a string.
    public static func tokens(in line: String, startsInString: Bool = false) -> [JSONToken] {
        let units = Array(line.utf16)
        var tokens: [JSONToken] = []
        var index = 0
        func isWord(_ unit: UInt16) -> Bool {
            (0x30...0x39).contains(unit) || (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit) || unit == 0x2B || unit == 0x2D || unit == 0x2E
                || unit == 0x5F || unit >= 0x80
        }
        while index < units.count {
            let start = index
            let unit = units[index]
            switch unit {
            case _ where unit == 0x22 || (startsInString && start == 0):
                if start > 0 || !startsInString { index += 1 }
                var escapes: [NSRange] = []
                while index < units.count, units[index] != 0x22, units[index] != 0x0A {
                    guard units[index] == 0x5C else {
                        index += 1
                        continue
                    }
                    let length = min(index + 1 < units.count && units[index + 1] == 0x75 ? 6 : 2, units.count - index)
                    escapes.append(NSRange(location: index, length: length))
                    index += 2
                }
                index = min(index + 1, units.count)
                var next = index
                while next < units.count, units[next] == 0x20 || units[next] == 0x09 { next += 1 }
                let isKey = next < units.count && units[next] == 0x3A
                tokens.append(JSONToken(kind: isKey ? .key : .string, range: NSRange(location: start, length: index - start)))
                for range in escapes where NSMaxRange(range) <= index { tokens.append(JSONToken(kind: .escape, range: range)) }
            case 0x7B, 0x7D, 0x5B, 0x5D, 0x2C, 0x3A:
                index += 1
                tokens.append(JSONToken(kind: .punctuation, range: NSRange(location: start, length: 1)))
            case _ where isWord(unit):
                while index < units.count, isWord(units[index]) { index += 1 }
                let word = String(decoding: units[start..<index], as: UTF16.self)
                let kind: JSONTokenKind =
                    switch word {
                    case "true", "false": .boolean
                    case "null": .null
                    default: (0x30...0x39).contains(unit) || unit == 0x2D ? .number : .invalid
                    }
                tokens.append(JSONToken(kind: kind, range: NSRange(location: start, length: index - start)))
            default: index += 1
            }
        }
        return tokens
    }

    /// Values in a line along with their keys. A value that starts in the line and isn't text, a
    /// number, or the like has only its key here.
    public static func members(of tokens: [JSONToken], in line: String) -> [JSONLineMember] {
        let text = line as NSString
        var members: [JSONLineMember] = []
        var key: JSONToken?
        for token in tokens {
            switch token.kind {
            case .escape: continue
            case .key:
                if let key { members.append(JSONLineMember(key: key.range)) }
                key = token
            case .string, .number, .boolean, .null:
                members.append(JSONLineMember(key: key?.range, value: token.range, kind: token.kind))
                key = nil
            case .invalid, .punctuation:
                guard let current = key, text.character(at: token.range.location) != 0x3A else { continue }
                members.append(JSONLineMember(key: current.range))
                key = nil
            }
        }
        if let key { members.append(JSONLineMember(key: key.range)) }
        return members
    }
}

/// A key, a value, or both, in a line.
public struct JSONLineMember: Sendable, Hashable {
    public var key: NSRange?
    public var value: NSRange?
    public var kind: JSONTokenKind?
}

/// Where each line of an editor's text begins, in UTF-16 units, kept up to date as it's edited.
public struct LineIndex: Sendable {
    public private(set) var starts: [Int] = [0]

    public init(_ text: NSString = "") {
        reset(text)
    }

    public var count: Int { starts.count }

    public mutating func reset(_ text: NSString) {
        starts = [0] + Self.breaks(in: text, range: NSRange(location: 0, length: text.length))
    }

    /// The line, from 1, that contains `offset`.
    public func line(at offset: Int) -> Int { max(starts.partitioningIndex { $0 > offset }, 1) }

    /// Updates for an edit that left `range` of `text` new and changed its length by `delta`.
    public mutating func update(_ text: NSString, edited range: NSRange, delta: Int) {
        let oldEnd = NSMaxRange(range) - delta
        // A line that starts at the edit's start isn't changed by it.
        let first = starts.partitioningIndex { $0 > range.location }
        let last = starts.partitioningIndex { $0 > oldEnd }
        if delta != 0 {
            for index in last..<starts.count { starts[index] += delta }
        }
        starts.replaceSubrange(first..<last, with: Self.breaks(in: text, range: range))
    }

    /// The starts of the lines that follow each line break in `range`.
    private static func breaks(in text: NSString, range: NSRange) -> [Int] {
        var result: [Int] = []
        let chunk = 16_384
        var buffer = [unichar](repeating: 0, count: min(chunk, max(range.length, 1)))
        var location = range.location
        while location < NSMaxRange(range) {
            let length = min(chunk, NSMaxRange(range) - location)
            text.getCharacters(&buffer, range: NSRange(location: location, length: length))
            for offset in 0..<length where buffer[offset] == 0x0A { result.append(location + offset + 1) }
            location += length
        }
        return result
    }
}
