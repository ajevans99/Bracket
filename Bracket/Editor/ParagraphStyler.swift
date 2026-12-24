import BracketCore
import SwiftUI

/// Colors paragraphs, and underlines what's marked in them.
final class ParagraphStyler {
    weak var model: EditorModel?
    /// Paragraph styles by what a line starts with. Lines share a few, and measuring is slow.
    private var hangingIndents: [String: NSParagraphStyle] = [:]
    private var indentFont: PlatformFont?

    /// - Parameters:
    ///   - text: One paragraph, which starts at `offset` in the document.
    func style(_ text: NSMutableAttributedString, at offset: Int) {
        if text.length <= Limits.coloredLine {
            for token in JSONHighlighter.tokens(in: text.string) {
                text.addAttribute(.foregroundColor, value: JSONPalette.color(for: token.kind), range: token.range)
            }
        }
        if let style = hangingIndent(for: text) {
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        }
        let range = NSRange(location: offset, length: text.length)
        for mark in model?.marks ?? [] {
            if mark.range.location > NSMaxRange(range) { break }
            var shared = NSIntersectionRange(mark.range, range)
            if shared.length == 0 {
                // At the end of the text there's nothing to underline but the character before.
                guard mark.range.length == 0, mark.range.location >= range.location, range.length > 0 else { continue }
                shared = NSRange(location: min(mark.range.location, NSMaxRange(range) - 1), length: 1)
            }
            shared.location -= range.location
            text.addAttributes(
                [
                    .underlineStyle: NSUnderlineStyle([.thick, .patternDot]).rawValue,
                    .underlineColor: JSONPalette.color(for: mark.severity),
                ], range: shared)
        }
    }

    /// Wrapped lines start a little past the line they continue, so the structure stays readable.
    private func hangingIndent(for text: NSAttributedString) -> NSParagraphStyle? {
        guard text.length > 0, let font = text.attribute(.font, at: 0, effectiveRange: nil) as? PlatformFont else { return nil }
        if font != indentFont {
            indentFont = font
            hangingIndents = [:]
        }
        let string = text.string as NSString
        var spaces = 0
        while spaces < min(string.length, 60), [0x20, 0x09].contains(string.character(at: spaces)) { spaces += 1 }
        let start = string.substring(to: spaces)
        if let style = hangingIndents[start] { return style }
        let style = NSMutableParagraphStyle()
        style.headIndent = (start + "    " as NSString).size(withAttributes: [.font: font]).width
        hangingIndents[start] = style
        return style
    }
}

#if os(macOS)
/// Styles each paragraph as TextKit lays it out, so a large document costs no more than what's on
/// screen. The attributes are only for display, and never part of the text.
final class EditorStyler: NSObject, NSTextContentStorageDelegate {
    let paragraphs = ParagraphStyler()

    func textContentStorage(_ textContentStorage: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        guard let storage = textContentStorage.textStorage else { return nil }
        let text = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        paragraphs.style(text, at: range.location)
        return NSTextParagraph(attributedString: text)
    }

    /// Lays out the paragraphs with old and new marks again.
    static func restyle(_ storage: NSTextStorage, marks: [EditorMark]) {
        let text = storage.string as NSString
        guard text.length > 0, !marks.isEmpty else { return }
        storage.beginEditing()
        var last = NSRange(location: NSNotFound, length: 0)
        for mark in marks {
            let location = min(mark.range.location, text.length - 1)
            let range = NSRange(location: location, length: min(mark.range.length, text.length - location))
            let paragraphs = text.paragraphRange(for: range)
            guard paragraphs != last else { continue }
            last = paragraphs
            storage.edited(.editedAttributes, range: paragraphs, changeInLength: 0)
        }
        storage.endEditing()
    }
}
#else
extension NSAttributedString.Key {
    /// Which round of styling a paragraph has had.
    fileprivate static let styling = NSAttributedString.Key("BracketStyling")
}

/// Styles the paragraphs on and near the screen, so a large document costs no more than what's on
/// screen. TextKit 1 can't style text only for display on UIKit, so the attributes are in the
/// storage. Saving and undo use only its characters.
final class EditorStyler {
    let paragraphs = ParagraphStyler()
    let plainAttributes: [NSAttributedString.Key: Any]
    /// Goes up when everything needs styling again.
    private var round = 1

    init(font: PlatformFont) { plainAttributes = [.font: font, .foregroundColor: JSONPalette.text] }

    func invalidate() { round += 1 }

    /// Takes the styling off paragraphs that changed. They get it back before they're drawn.
    func invalidate(_ range: NSRange, in storage: NSTextStorage) {
        storage.removeAttribute(.styling, range: (storage.string as NSString).paragraphRange(for: range))
    }

    /// Styles the paragraphs in `range` that aren't.
    func style(_ storage: NSTextStorage, in range: NSRange) {
        let text = storage.string as NSString
        var pending: [NSRange] = []
        storage.enumerateAttribute(.styling, in: text.paragraphRange(for: range)) { value, range, _ in
            if value as? Int != round { pending.append(text.paragraphRange(for: range)) }
        }
        guard !pending.isEmpty else { return }
        storage.beginEditing()
        for range in pending {
            var location = range.location
            while location < NSMaxRange(range) {
                let paragraph = text.paragraphRange(for: NSRange(location: location, length: 0))
                style(paragraph, of: storage)
                location = max(NSMaxRange(paragraph), location + 1)
            }
        }
        storage.endEditing()
    }

    private func style(_ paragraph: NSRange, of storage: NSTextStorage) {
        // Pending ranges can share a paragraph.
        guard !isStyled(paragraph, of: storage) else { return }
        var attributes = plainAttributes
        attributes[.styling] = round
        let text = NSMutableAttributedString(string: (storage.string as NSString).substring(with: paragraph), attributes: attributes)
        paragraphs.style(text, at: paragraph.location)
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            storage.setAttributes(attributes, range: NSRange(location: paragraph.location + range.location, length: range.length))
        }
    }

    private func isStyled(_ paragraph: NSRange, of storage: NSTextStorage) -> Bool {
        var styled = NSRange()
        let value = storage.attribute(.styling, at: paragraph.location, longestEffectiveRange: &styled, in: paragraph) as? Int
        return value == round && styled == paragraph
    }
}
#endif
