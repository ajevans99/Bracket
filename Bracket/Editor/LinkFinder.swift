import BracketCore
import Foundation

/// Finds the link someone clicked in text.
enum LinkFinder {
    static func link(in text: NSString, at location: Int) -> URL? {
        guard location < text.length else { return nil }
        let line = text.lineRange(for: NSRange(location: location, length: 0))
        guard line.length <= Limits.coloredLine else { return nil }
        let string = text.substring(with: line)
        let token = JSONHighlighter.tokens(in: string).first { $0.kind == .string && NSLocationInRange(location - line.location, $0.range) }
        guard let token, case .link(let url)? = RecognizedValue(string: JSONText.contents(ofLiteral: (string as NSString).substring(with: token.range))) else {
            return nil
        }
        return url
    }
}
