import Foundation

/// A change to text being typed, and what's selected after it. In UTF-16 units, like text views.
public struct TypedEdit: Sendable, Hashable {
    public var range: NSRange
    public var text: String
    public var selection: NSRange

    public init(range: NSRange, text: String, selection: NSRange) {
        self.range = range
        self.text = text
        self.selection = selection
    }

    /// - Parameter caret: Where the insertion point goes, from the start of `text`.
    init(range: NSRange, text: String, caret: Int) {
        self.init(range: range, text: text, selection: NSRange(location: range.location + caret, length: 0))
    }
}

/// What the keys of JSON do beyond putting themselves in the text: close brackets and quotation marks,
/// pass the ones that are already there, and add the comma that a new value needs.
///
/// Everything is decided from the text nearby, because text that's being typed is rarely valid JSON.
public enum JSONTyping {
    /// The longest line that's looked at. Finding out whether a place is in a string starts at the line's
    /// beginning.
    static let lineLimit = 10_000

    /// What typing `character` does, or `nil` if it only puts itself in the text.
    public static func typing(_ character: String, in text: NSString, at range: NSRange) -> TypedEdit? {
        guard character.utf16.count == 1, let unit = character.utf16.first, let place = Place(text, range.location) else { return nil }
        let next = range.length == 0 && range.location < text.length ? text.character(at: range.location) : 0

        if place.isInString {
            guard unit == .quote, next == .quote, range.length == 0 else { return nil }
            return pass(range)
        }
        if range.length > 0 { return wrap(text, range, in: unit) }

        switch unit {
        case .closeBrace, .closeBracket, .comma: return next == unit ? pass(range) : nil
        case .colon:
            guard next == .colon else { return nil }
            let hasSpace = range.location + 1 < text.length && text.character(at: range.location + 1) == .space
            return TypedEdit(range: range, text: "", caret: hasSpace ? 2 : 1)
        case .quote, .openBrace, .openBracket:
            let closing: String = unit == .quote ? "\"" : unit == .openBrace ? "}" : "]"
            let closes = hasRoom(text, range.location)
            return addingComma(to: character + (closes ? closing : ""), caret: 1, in: text, at: range)
                ?? (closes ? TypedEdit(range: range, text: character + closing, caret: 1) : nil)
        case _ where UInt16.startsScalar(unit): return addingComma(to: character, caret: 1, in: text, at: range)
        default: return nil
        }
    }

    /// What Delete does between an opening character and the closing one that came with it.
    public static func deletingBackward(in text: NSString, at range: NSRange) -> TypedEdit? {
        let location = range.location
        guard range.length == 0, location > 0, location < text.length else { return nil }
        let (before, after) = (text.character(at: location - 1), text.character(at: location))
        switch (before, after) {
        case (.openBrace, .closeBrace), (.openBracket, .closeBracket):
            guard Place(text, location)?.isInString == false else { return nil }
        case (.quote, .quote):
            // Between the marks of an empty string, rather than after one string and before another.
            guard let place = Place(text, location), place.isInString else { return nil }
        default: return nil
        }
        return TypedEdit(range: NSRange(location: location - 1, length: 2), text: "", caret: 0)
    }

    /// What Return does: keep the indentation, and open a pair of brackets up.
    public static func newline(in text: NSString, at range: NSRange, unit: String) -> TypedEdit {
        let line = text.lineRange(for: NSRange(location: range.location, length: 0))
        func isSpace(_ index: Int) -> Bool { [.space, .tab].contains(text.character(at: index)) }
        var end = line.location
        while end < range.location, isSpace(end) { end += 1 }
        let indent = text.substring(with: NSRange(location: line.location, length: end - line.location))
        var before = range.location - 1
        while before >= line.location, isSpace(before) { before -= 1 }
        guard before >= line.location, [.openBrace, .openBracket].contains(text.character(at: before)) else {
            return TypedEdit(range: range, text: "\n" + indent, caret: 1 + indent.utf16.count)
        }
        var after = NSMaxRange(range)
        while after < text.length, isSpace(after) { after += 1 }
        // A closing bracket's code is two past its opening one's.
        let closes = after < text.length && text.character(at: after) == text.character(at: before) + 2
        let inner = "\n" + indent + unit
        // Between brackets, the closing one gets a line of its own.
        return TypedEdit(range: range, text: closes ? inner + "\n" + indent : inner, caret: inner.utf16.count)
    }

    // MARK: Pieces

    private static func pass(_ range: NSRange) -> TypedEdit { TypedEdit(range: range, text: "", caret: 1) }

    private static func wrap(_ text: NSString, _ range: NSRange, in unit: UInt16) -> TypedEdit? {
        let selected = text.substring(with: range)
        let closing: String
        switch unit {
        case .openBrace: closing = "}"
        case .openBracket: closing = "]"
        case .quote where !selected.contains(where: { $0 == "\"" || $0.isNewline }): closing = "\""
        default: return nil
        }
        return TypedEdit(
            range: range, text: String(utf16CodeUnits: [unit], count: 1) + selected + closing,
            selection: NSRange(location: range.location + 1, length: range.length))
    }

    /// Whether what follows can come after a new value, so a closing character belongs here.
    private static func hasRoom(_ text: NSString, _ location: Int) -> Bool {
        guard location < text.length else { return true }
        let next = text.character(at: location)
        return UInt16.isWhitespace(next) || [.comma, .closeBrace, .closeBracket].contains(next)
    }

    private static func addingComma(to typed: String, caret: Int, in text: NSString, at range: NSRange) -> TypedEdit? {
        guard let end = endOfPreviousValue(in: text, before: range.location) else { return nil }
        let between = text.substring(with: NSRange(location: end, length: range.location - end))
        return TypedEdit(
            range: NSRange(location: end, length: NSMaxRange(range) - end), text: "," + between + typed, caret: 1 + between.utf16.count + caret)
    }

    /// Where the value on a line before `location` ends, if one does and no comma follows it.
    static func endOfPreviousValue(in text: NSString, before location: Int) -> Int? {
        var end = location
        while end > 0, location - end < lineLimit, UInt16.isWhitespace(text.character(at: end - 1)) { end -= 1 }
        guard end > 0, end < location else { return nil }
        // On one line, it can be a key that's still missing its colon.
        guard text.rangeOfCharacter(from: .newlines, range: NSRange(location: end, length: location - end)).location != NSNotFound else { return nil }
        let last = text.character(at: end - 1)
        guard [.quote, .closeBrace, .closeBracket].contains(last) || UInt16.isScalar(last) else { return nil }
        // At the top level there's only ever one value.
        return hasContainer(text, before: end) ? end : nil
    }

    /// Whether a place is inside an object or array. Only looks so far back, and past that assumes it is.
    private static func hasContainer(_ text: NSString, before end: Int) -> Bool {
        var depth = 0
        var index = end - 1
        var isInString = false
        while index >= 0, end - index < lineLimit {
            let unit = text.character(at: index)
            if unit == .quote, !isEscaped(text, index) {
                isInString.toggle()
            } else if !isInString {
                if unit == .closeBrace || unit == .closeBracket { depth += 1 }
                if unit == .openBrace || unit == .openBracket {
                    if depth == 0 { return true }
                    depth -= 1
                }
            }
            index -= 1
        }
        return index >= 0
    }

    private static func isEscaped(_ text: NSString, _ index: Int) -> Bool {
        var start = index
        while start > 0, text.character(at: start - 1) == .backslash { start -= 1 }
        return (index - start) % 2 == 1
    }

    /// Whether a place is inside a string. JSON's strings don't go past the end of a line.
    private struct Place {
        var isInString = false

        /// `nil` for a line that's too long to look at for each key.
        init?(_ text: NSString, _ location: Int) {
            guard location <= text.length else { return nil }
            var start = location
            while start > 0, !UInt16.isNewline(text.character(at: start - 1)) {
                start -= 1
                if location - start > JSONTyping.lineLimit { return nil }
            }
            var index = start
            while index < location {
                let unit = text.character(at: index)
                if unit == .backslash, isInString { index += 1 } else if unit == .quote { isInString.toggle() }
                index += 1
            }
        }
    }
}

extension UInt16 {
    fileprivate static let quote: UInt16 = 0x22
    fileprivate static let backslash: UInt16 = 0x5C
    fileprivate static let openBrace: UInt16 = 0x7B
    fileprivate static let closeBrace: UInt16 = 0x7D
    fileprivate static let openBracket: UInt16 = 0x5B
    fileprivate static let closeBracket: UInt16 = 0x5D
    fileprivate static let comma: UInt16 = 0x2C
    fileprivate static let colon: UInt16 = 0x3A
    fileprivate static let space: UInt16 = 0x20
    fileprivate static let tab: UInt16 = 0x09

    fileprivate static func isNewline(_ unit: UInt16) -> Bool { unit == 0x0A || unit == 0x0D }
    fileprivate static func isWhitespace(_ unit: UInt16) -> Bool { unit == space || unit == tab || isNewline(unit) }
    /// Whether a number, `true`, `false` or `null` can start with this.
    fileprivate static func startsScalar(_ unit: UInt16) -> Bool { (0x30...0x39).contains(unit) || [0x2D, 0x74, 0x66, 0x6E].contains(unit) }
    /// Whether one can have this in it.
    fileprivate static func isScalar(_ unit: UInt16) -> Bool { (0x30...0x39).contains(unit) || (0x61...0x7A).contains(unit) || unit == 0x45 }
}
