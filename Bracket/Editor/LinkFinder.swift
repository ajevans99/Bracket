import BracketCore
import Foundation

/// Text that leads somewhere when it's clicked with ⌘.
struct Clickable: Equatable {
    enum Destination: Equatable {
        /// What a reference in a schema leads to.
        case definition
        case link(URL)
    }

    /// All of the string, with its quotation marks.
    var range: NSRange
    var destination: Destination
}

/// Finds what someone pointed at in text.
enum LinkFinder {
    static func link(in text: NSString, at location: Int) -> URL? { string(in: text, at: location).flatMap { link(in: text, $0) } }

    private static func link(in text: NSString, _ string: NSRange) -> URL? {
        guard case .link(let url)? = RecognizedValue(string: JSONText.contents(ofLiteral: text.substring(with: string))) else { return nil }
        return url
    }

    /// Where the string at a place is, if it's a value.
    private static func string(in text: NSString, at location: Int) -> NSRange? {
        guard location < text.length else { return nil }
        let line = text.lineRange(for: NSRange(location: location, length: 0))
        guard line.length <= Limits.coloredLine else { return nil }
        let token = JSONHighlighter.tokens(in: text.substring(with: line)).first {
            $0.kind == .string && NSLocationInRange(location - line.location, $0.range)
        }
        return token.map { NSRange(location: line.location + $0.range.location, length: $0.range.length) }
    }

    static func clickable(in text: NSString, at location: Int, isReference: (Int) -> Bool) -> Clickable? {
        guard let string = string(in: text, at: location) else { return nil }
        if isReference(string.location) { return Clickable(range: string, destination: .definition) }
        return link(in: text, string).map { Clickable(range: string, destination: .link($0)) }
    }
}
