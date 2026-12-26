import BracketCore
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The colors of JSON, everywhere it's shown. They come from the theme, and colors for problems
/// don't.
enum JSONPalette {
    #if os(visionOS)
    // Paler than the system colors, which are hard to read on glass.
    static let error = PlatformColor(red: 1, green: 0.55, blue: 0.5, alpha: 1)
    static let warning = PlatformColor(red: 1, green: 0.85, blue: 0.4, alpha: 1)
    #else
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

    static func part(for kind: JSONTokenKind) -> ColorTheme.Part? {
        switch kind {
        case .key: .key
        case .string: .string
        case .escape: .escape
        case .number: .number
        case .boolean: .boolean
        case .null: .null
        case .punctuation: .punctuation
        case .invalid: nil
        }
    }

    static func part(for kind: JSONKind) -> ColorTheme.Part {
        switch kind {
        case .string: .string
        case .number: .number
        case .boolean: .boolean
        case .null: .null
        case .object, .array: .punctuation
        }
    }

    static func color(_ part: ColorTheme.Part) -> Color { Color(Appearance.shared.color(for: part)) }

    static func color(for severity: Issue.Severity) -> PlatformColor { severity == .error ? error : warning }

    /// JSON colored for showing in a label.
    static func highlighted(_ json: String) -> AttributedString {
        guard json.utf16.count < 50_000 else { return AttributedString(json) }
        return highlighted(json, showing: NSRange(location: 0, length: json.utf16.count), startsInString: false)
    }

    /// The part of `json` in `range`, colored with what's around it taken into account.
    static func highlighted(_ json: String, showing range: NSRange, startsInString: Bool) -> AttributedString {
        let appearance = Appearance.shared
        let whole = NSMutableAttributedString(string: json, attributes: [.foregroundColor: text])
        for token in JSONHighlighter.tokens(in: json, startsInString: startsInString) {
            guard let part = part(for: token.kind) else { continue }
            whole.addAttribute(.foregroundColor, value: appearance.color(for: part), range: token.range)
            let style = appearance.theme[part]
            var intent: InlinePresentationIntent = []
            if style.bold { intent.insert(.stronglyEmphasized) }
            if style.italic { intent.insert(.emphasized) }
            if !intent.isEmpty { whole.addAttribute(.inlinePresentationIntent, value: intent.rawValue, range: token.range) }
        }
        let result = whole.attributedSubstring(from: range)
        #if os(macOS)
        return (try? AttributedString(result, including: \.appKit)) ?? AttributedString(result.string)
        #else
        return (try? AttributedString(result, including: \.uiKit)) ?? AttributedString(result.string)
        #endif
    }
}

/// A text font's bold and italic versions.
struct FontFamily {
    let regular: PlatformFont
    private let styled: [PlatformFont]

    init(_ font: PlatformFont) {
        regular = font
        // Semibold, which is a little less than the bold an emphasis trait would give.
        let bold = PlatformFont.monospacedSystemFont(ofSize: font.pointSize, weight: .semibold)
        styled = [Self.italic(font), bold, Self.italic(bold)]
    }

    func font(bold: Bool, italic: Bool) -> PlatformFont {
        guard bold || italic else { return regular }
        return styled[(bold ? 2 : 0) + (italic ? 1 : 0) - 1]
    }

    private static func italic(_ font: PlatformFont) -> PlatformFont {
        #if os(macOS)
        NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic)), size: font.pointSize) ?? font
        #else
        font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitItalic)).map { UIFont(descriptor: $0, size: 0) } ?? font
        #endif
    }
}
