import BracketCore
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The colors of JSON, in the editor and the tree.
enum JSONPalette {
    #if os(visionOS)
    // Paler than the system colors, which are hard to read on glass.
    static let string = PlatformColor(red: 1, green: 0.79, blue: 0.62, alpha: 1)
    static let number = PlatformColor(red: 0.72, green: 0.85, blue: 1, alpha: 1)
    static let literal = PlatformColor(red: 1, green: 0.68, blue: 0.84, alpha: 1)
    static let error = PlatformColor(red: 1, green: 0.55, blue: 0.5, alpha: 1)
    static let warning = PlatformColor(red: 1, green: 0.85, blue: 0.4, alpha: 1)
    #else
    static let string = PlatformColor.systemRed
    static let number = PlatformColor.systemBlue
    static let literal = PlatformColor.systemPink
    static let error = PlatformColor.systemRed
    static let warning = PlatformColor.systemOrange
    #endif

    #if os(macOS)
    static let text = NSColor.textColor
    static let secondary = NSColor.secondaryLabelColor
    static let tertiary = NSColor.tertiaryLabelColor
    #else
    static let text = UIColor.label
    static let secondary = UIColor.secondaryLabel
    static let tertiary = UIColor.tertiaryLabel
    #endif

    static func color(for kind: JSONTokenKind) -> PlatformColor {
        switch kind {
        case .key, .invalid: text
        case .string: string
        case .number: number
        case .literal: literal
        case .punctuation: secondary
        }
    }

    static func color(for kind: JSONKind) -> Color {
        switch kind {
        case .string: Color(string)
        case .number: Color(number)
        case .boolean, .null: Color(literal)
        case .object, .array: .secondary
        }
    }

    static func color(for severity: Issue.Severity) -> PlatformColor { severity == .error ? error : warning }

    /// JSON colored for showing in a label.
    static func highlighted(_ json: String) -> AttributedString {
        guard json.utf16.count < 50_000 else { return AttributedString(json) }
        return highlighted(json, showing: NSRange(location: 0, length: json.utf16.count), startsInString: false)
    }

    /// The part of `json` in `range`, colored with what's around it taken into account.
    static func highlighted(_ json: String, showing range: NSRange, startsInString: Bool) -> AttributedString {
        let whole = NSMutableAttributedString(string: json, attributes: [.foregroundColor: text])
        for token in JSONHighlighter.tokens(in: json, startsInString: startsInString) {
            whole.addAttribute(.foregroundColor, value: color(for: token.kind), range: token.range)
        }
        let result = whole.attributedSubstring(from: range)
        #if os(macOS)
        return (try? AttributedString(result, including: \.appKit)) ?? AttributedString(result.string)
        #else
        return (try? AttributedString(result, including: \.uiKit)) ?? AttributedString(result.string)
        #endif
    }
}
