import BracketCore
import SwiftUI

/// Draws line numbers beside the lines on screen, and a mark on those with something to fix.
struct EditorGutter {
    static let margin: CGFloat = 8

    let model: EditorModel
    let textFont: PlatformFont
    /// The gutter's area.
    let bounds: CGRect
    /// What to add to a line's position to get where it's drawn.
    let offset: CGFloat
    private let font: PlatformFont
    private var marks: [Int: Issue.Severity] = [:]

    static func font(for textFont: PlatformFont) -> PlatformFont {
        .monospacedDigitSystemFont(ofSize: (textFont.pointSize * 0.82).rounded(), weight: .regular)
    }

    /// Wide enough for the last line's number and a mark.
    static func width(lines: Int, font: PlatformFont) -> CGFloat {
        let digits = max(String(lines).count, 2)
        let digit = ("0" as NSString).size(withAttributes: [.font: font]).width
        return (digit * CGFloat(digits) + margin * 2 + font.pointSize).rounded(.up)
    }

    init(model: EditorModel, textFont: PlatformFont, bounds: CGRect, offset: CGFloat) {
        self.model = model
        self.textFont = textFont
        self.bounds = bounds
        self.offset = offset
        font = Self.font(for: textFont)
        for mark in model.marks {
            let line = model.lines.line(at: mark.range.location)
            if marks[line] != .error { marks[line] = mark.severity }
        }
    }

    private func draw(line: Int, y: CGFloat, height: CGFloat) {
        let isCurrent = line == model.line && model.isFocused
        let text = String(line) as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: isCurrent ? JSONPalette.text : JSONPalette.tertiary,
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(
            at: CGPoint(x: bounds.maxX - Self.margin - size.width, y: y + offset + (height - size.height) / 2), withAttributes: attributes)
        guard let severity = marks[line] else { return }
        let side = (font.pointSize * 0.6).rounded()
        let dot = CGRect(x: bounds.minX + Self.margin - 2, y: y + offset + (height - side) / 2, width: side, height: side)
        JSONPalette.color(for: severity).setFill()
        #if os(macOS)
        NSBezierPath(ovalIn: dot).fill()
        #else
        UIBezierPath(ovalIn: dot).fill()
        #endif
    }

    #if os(macOS)
    func draw(_ layoutManager: NSTextLayoutManager) {
        guard let content = layoutManager.textContentManager else { return }
        let lineHeight = (textFont.ascender - textFont.descender + textFont.leading).rounded(.up)
        guard model.length > 0, let start = layoutManager.textViewportLayoutController.viewportRange?.location else {
            draw(line: 1, y: 0, height: lineHeight)
            return
        }
        layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let y = fragment.layoutFragmentFrame.minY
            guard y + offset < bounds.maxY else { return false }
            let line = model.lines.line(at: content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location))
            draw(line: line, y: y, height: fragment.textLineFragments.first?.typographicBounds.height ?? lineHeight)
            // An empty last line is part of the paragraph before it.
            if fragment.textLineFragments.count > 1, let last = fragment.textLineFragments.last, last.characterRange.length == 0 {
                draw(line: line + 1, y: y + last.typographicBounds.minY, height: last.typographicBounds.height)
            }
            return true
        }
    }
    #else
    func draw(_ layoutManager: NSLayoutManager) {
        guard model.length > 0, let container = layoutManager.textContainers.first else {
            draw(line: 1, y: 0, height: textFont.lineHeight)
            return
        }
        let visible = CGRect(x: 0, y: -offset, width: container.size.width, height: bounds.height)
        let glyphs = layoutManager.glyphRange(forBoundingRect: visible, in: container)
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, glyphs, _ in
            let location = layoutManager.characterIndexForGlyph(at: glyphs.location)
            let line = model.lines.line(at: location)
            // Only where a line starts, not where it wraps.
            guard model.lines.starts[line - 1] == location else { return }
            draw(line: line, y: rect.minY, height: rect.height)
        }
        // An empty last line has no glyphs.
        let last = layoutManager.extraLineFragmentRect
        if last.height > 0, last.minY + offset < bounds.maxY { draw(line: model.lines.count, y: last.minY, height: last.height) }
    }
    #endif
}
