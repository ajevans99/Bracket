import BracketCore
import SwiftUI
import Synchronization

extension NSAttributedString.Key {
    /// A ``LineExtras``, on the whole of the paragraph it's for.
    nonisolated static let lineExtras = NSAttributedString.Key("BracketLineExtras")
    #if !os(macOS)
    /// Which round of styling a paragraph has had.
    fileprivate static let styling = NSAttributedString.Key("BracketStyling")
    #endif
}

/// What's drawn with a paragraph of the editor besides its text. Places are in UTF-16 units from the
/// paragraph's start.
final class LineExtras: NSObject {
    struct Swatch {
        /// The quotation mark it comes after, which has room added after it.
        var location: Int
        var color: PlatformColor
    }

    /// Where a guide goes for each level the line is indented by, outermost first.
    var guides: [Int] = []
    var swatches: [Swatch] = []
    /// What the line's dates are, in words, for after its end.
    var note: String?

    var isEmpty: Bool { guides.isEmpty && swatches.isEmpty && note == nil }
}

/// Colors paragraphs, and underlines what's marked in them.
final class ParagraphStyler {
    weak var model: EditorModel?
    /// Paragraph styles by what a line starts with. Lines share a few, and measuring is slow.
    private var hangingIndents: [String: NSParagraphStyle] = [:]
    private var fonts: FontFamily?

    /// - Parameters:
    ///   - text: One paragraph, which starts at `offset` in the document.
    func style(_ text: NSMutableAttributedString, at offset: Int) {
        guard text.length > 0, let font = text.attribute(.font, at: 0, effectiveRange: nil) as? PlatformFont else { return }
        if font != fonts?.regular {
            fonts = FontFamily(font)
            hangingIndents = [:]
        }
        let range = NSRange(location: offset, length: text.length)
        if let style = hangingIndent(for: text, font) {
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        }
        if text.length <= Limits.coloredLine, let fonts { color(text, range, fonts) }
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

    private func color(_ text: NSMutableAttributedString, _ range: NSRange, _ fonts: FontFamily) {
        let appearance = Appearance.shared
        let line = text.string
        let string = line as NSString
        let tokens = JSONHighlighter.tokens(in: line)
        let unit = max(model?.indentWidth ?? 2, 1)
        var indent = 0
        while indent < string.length, [0x20, 0x09].contains(string.character(at: indent)) { indent += 1 }
        let level = indent / unit
        let extras = LineExtras()
        if appearance.shows(.guides) { extras.guides = (0..<min(level, 40)).map { $0 * unit } }

        var depth = level
        for token in tokens {
            guard let part = JSONPalette.part(for: token.kind) else { continue }
            var color = appearance.color(for: part)
            if token.kind == .punctuation, appearance.shows(.depth) {
                switch string.character(at: token.range.location) {
                case 0x7B, 0x5B:
                    color = Self.depthColor(depth)
                    depth += 1
                case 0x7D, 0x5D:
                    // One that starts a line is as deep as the line is indented.
                    if token.range.location > indent { depth -= 1 }
                    color = Self.depthColor(depth)
                default: break
                }
            }
            let style = appearance.theme[part]
            text.addAttribute(.foregroundColor, value: color, range: token.range)
            if style.bold || style.italic { text.addAttribute(.font, value: fonts.font(bold: style.bold, italic: style.italic), range: token.range) }
        }
        for location in model?.pair ?? [] where NSLocationInRange(location, range) {
            text.addAttributes(
                [.foregroundColor: JSONPalette.text, .font: fonts.font(bold: true, italic: false)],
                range: NSRange(location: location - range.location, length: 1))
        }

        let notes = appearance.shows(.notes) || model?.matcher.isEmpty == false ? model?.notes(in: range) ?? [] : []
        var dates: [String] = []
        for member in JSONHighlighter.members(of: tokens, in: line) {
            guard let start = member.key ?? member.value else { continue }
            let whole = member.value.map { NSUnionRange(start, $0) } ?? start
            let note = notes.first { $0.location == start.location + range.location }?.notes ?? []
            if appearance.shows(.notes) { show(note, on: text, member, whole, fonts) }
            let content = member.value.map { range in
                member.kind == .string ? JSONText.contents(ofLiteral: string.substring(with: range)) : string.substring(with: range)
            }
            let key = member.key.map { JSONText.contents(ofLiteral: string.substring(with: $0)) }
            if let model, !model.matcher.isEmpty, let effect = model.matcher.effect(key: key, kind: member.kind?.value, text: content, notes: note) {
                show(effect, on: text, whole, fonts)
            }
            guard let content, let value = member.value else { continue }
            switch member.kind {
            case .string: recognize(RecognizedValue(string: content), value, text, extras, &dates)
            case .number: recognize(RecognizedValue(number: content, key: key), value, text, extras, &dates)
            default: break
            }
        }
        // More than two would be a line that isn't laid out, where it's not clear which is which.
        if (1...2).contains(dates.count) { extras.note = dates.joined(separator: ", ") }
        if !extras.isEmpty { text.addAttribute(.lineExtras, value: extras, range: NSRange(location: 0, length: text.length)) }
    }

    private func recognize(_ meaning: RecognizedValue?, _ value: NSRange, _ text: NSMutableAttributedString, _ extras: LineExtras, _ dates: inout [String]) {
        switch meaning {
        case .color(let color, let opacity)? where Appearance.shared.shows(.swatches):
            guard let fonts else { return }
            // Room for it, after the quotation mark.
            text.addAttribute(.kern, value: Self.swatchSide(fonts.regular) + 5, range: NSRange(location: value.location, length: 1))
            extras.swatches.append(.init(location: value.location, color: PlatformColor(color, opacity: opacity)))
        case .date(let date, let hasTime)? where Appearance.shared.shows(.dates): dates.append(ReadableDate.text(date, hasTime: hasTime))
        case .link?:
            let inside = NSRange(location: value.location + 1, length: max(value.length - 2, 0))
            text.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: inside)
        default: break
        }
    }

    private func show(_ notes: ValueNotes, on text: NSMutableAttributedString, _ member: JSONLineMember, _ whole: NSRange, _ fonts: FontFamily) {
        if notes.contains(.isDefault) { text.addAttribute(.foregroundColor, value: Appearance.shared.color(for: .punctuation), range: whole) }
        guard let key = member.key else { return }
        if notes.contains(.isDeprecated) { text.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: key) }
        if notes.contains(.isUnknown) {
            text.addAttributes(
                [
                    .font: fonts.font(bold: Appearance.shared.theme[.key].bold, italic: true),
                    .underlineStyle: NSUnderlineStyle([.single, .patternDash]).rawValue, .underlineColor: JSONPalette.secondary,
                ], range: key)
        }
    }

    private func show(_ effect: HighlightRule.Effect, on text: NSMutableAttributedString, _ range: NSRange, _ fonts: FontFamily) {
        switch effect {
        case .dim: text.addAttribute(.foregroundColor, value: Appearance.shared.color(for: .punctuation), range: range)
        case .bold: text.addAttribute(.font, value: fonts.font(bold: true, italic: false), range: range)
        default: if let background = effect.background { text.addAttribute(.backgroundColor, value: background, range: range) }
        }
    }

    static func depthColor(_ depth: Int) -> PlatformColor { Appearance.depthColors[max(depth, 0) % Appearance.depthColors.count] }

    static func swatchSide(_ font: PlatformFont) -> CGFloat { (font.pointSize * 0.8).rounded() }

    /// Wrapped lines start a little past the line they continue, so the structure stays readable.
    private func hangingIndent(for text: NSAttributedString, _ font: PlatformFont) -> NSParagraphStyle? {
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

extension JSONTokenKind {
    /// The kind of value a token is.
    fileprivate var value: JSONKind? {
        switch self {
        case .string: .string
        case .number: .number
        case .boolean: .boolean
        case .null: .null
        default: nil
        }
    }
}

/// Dates in JSON, as people write them.
enum ReadableDate {
    private static let day: Date.FormatStyle = {
        // A day without a time is the same day everywhere.
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted).weekday(.abbreviated)
        style.timeZone = .gmt
        return style
    }()

    static func text(_ date: Date, hasTime: Bool) -> String { hasTime ? date.formatted(date: .abbreviated, time: .shortened) : date.formatted(day) }
}

/// What's after a line that starts something folded, and opens it.
struct FoldBadge {
    private let text: NSAttributedString
    private let font: PlatformFont

    init(text: String, font: PlatformFont) {
        self.font = font
        self.text = NSAttributedString(
            string: text,
            attributes: [.font: PlatformFont.systemFont(ofSize: (font.pointSize * 0.85).rounded(), weight: .medium), .foregroundColor: JSONPalette.secondary])
    }

    static func text(for fold: Fold) -> String {
        "⋯ " + (fold.isObject ? String(localized: "\(fold.count) keys") : String(localized: "\(fold.count) items"))
    }

    func rect(after textEnd: CGFloat, line: CGRect) -> CGRect {
        let size = text.size()
        return CGRect(x: textEnd + 6, y: line.midY - size.height / 2, width: size.width + 10, height: size.height)
    }

    func draw(in rect: CGRect) { text.draw(at: CGPoint(x: rect.minX + 5, y: rect.minY)) }
}

/// Draws a paragraph's ``LineExtras``, one line of it at a time.
struct ExtrasRenderer {
    var extras: LineExtras
    /// What the line starts, if that's folded. It changes without the text, so it isn't one of the extras.
    var fold: Fold?
    var font: PlatformFont

    /// - Parameters:
    ///   - line: The line's area, and `textEnd` where its text stops.
    ///   - isLast: Whether it's the paragraph's last.
    ///   - x: Where a character of the paragraph starts, or `nil` if it's on another line.
    func draw(line: CGRect, textEnd: CGFloat, maxX: CGFloat, isLast: Bool, x: (Int) -> CGFloat?, firstLineX: (Int) -> CGFloat?) {
        let character = ("0" as NSString).size(withAttributes: [.font: font]).width
        let colorsDepth = Appearance.shared.shows(.depth)
        for (depth, location) in extras.guides.enumerated() {
            guard let x = firstLineX(location) else { continue }
            (colorsDepth ? ParagraphStyler.depthColor(depth).withAlphaComponent(0.45) : JSONPalette.tertiary.withAlphaComponent(0.35)).setFill()
            fill(CGRect(x: (x + character / 2).rounded(), y: line.minY, width: 1, height: line.height))
        }
        let side = ParagraphStyler.swatchSide(font)
        for swatch in extras.swatches {
            guard let x = x(swatch.location) else { continue }
            let rect = CGRect(x: x + character + 2, y: line.midY - side / 2, width: side, height: side)
            let path = path(rect)
            swatch.color.setFill()
            path.fill()
            // So that it shows on a background of its own color.
            JSONPalette.secondary.setStroke()
            path.lineWidth = 0.5
            path.stroke()
        }
        if isLast, let fold {
            let badge = FoldBadge(text: FoldBadge.text(for: fold), font: font)
            let rect = badge.rect(after: textEnd, line: line)
            JSONPalette.tertiary.withAlphaComponent(0.25).setFill()
            path(rect).fill()
            badge.draw(in: rect)
        } else if isLast, let note = extras.note {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: PlatformFont.systemFont(ofSize: (font.pointSize * 0.88).rounded()), .foregroundColor: JSONPalette.secondary,
            ]
            let size = (note as NSString).size(withAttributes: attributes)
            let start = textEnd + character * 2
            // Only where there's room. The tree and the inspector have it too.
            guard start + size.width <= maxX else { return }
            (note as NSString).draw(at: CGPoint(x: start, y: line.midY - size.height / 2), withAttributes: attributes)
        }
    }

    #if os(macOS)
    private func fill(_ rect: CGRect) { NSBezierPath(rect: rect).fill() }
    private func path(_ rect: CGRect) -> NSBezierPath { NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3) }
    #else
    private func fill(_ rect: CGRect) { UIRectFillUsingBlendMode(rect, .normal) }
    private func path(_ rect: CGRect) -> UIBezierPath { UIBezierPath(roundedRect: rect, cornerRadius: 3) }
    #endif
}

#if os(macOS)
/// What's folded, for TextKit to read from any thread.
nonisolated final class FoldStore: Sendable {
    private let folds = Mutex(Folds())

    var value: Folds {
        get { folds.withLock { $0 } }
        set { folds.withLock { $0 = newValue } }
    }
}

/// Leaves out the lines that are folded.
///
/// The delegate can do that too, but it's asked about every hidden paragraph, which takes seconds when there
/// are hundreds of thousands. This goes straight to the end of each fold.
nonisolated final class FoldingContentStorage: NSTextContentStorage {
    /// The model's. TextKit doesn't promise to ask on the main thread.
    private let folds: FoldStore

    init(folds: FoldStore) {
        self.folds = folds
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override func enumerateTextElements(
        from textLocation: (any NSTextLocation)?, options: NSTextContentManager.EnumerationOptions = [], using block: (NSTextElement) -> Bool
    ) -> (any NSTextLocation)? {
        let folds = self.folds.value
        guard !folds.isEmpty else {
            return super.enumerateTextElements(from: textLocation, options: options, using: block)
        }
        let isReverse = options.contains(.reverse)
        func offset(_ location: any NSTextLocation) -> Int { self.offset(from: documentRange.location, to: location) }
        func end(of hidden: NSRange) -> (any NSTextLocation)? {
            location(documentRange.location, offsetBy: isReverse ? hidden.location : NSMaxRange(hidden))
        }
        var start = textLocation ?? (isReverse ? documentRange.endLocation : documentRange.location)
        while true {
            if let hidden = folds.hiding(isReverse ? offset(start) - 1 : offset(start)), let end = end(of: hidden) { start = end }
            var next: (any NSTextLocation)?
            let last = super.enumerateTextElements(from: start, options: options) { element in
                if let range = element.elementRange, let hidden = folds.hiding(offset(range.location)) {
                    next = end(of: hidden)
                    return false
                }
                return block(element)
            }
            guard let next else { return last }
            start = next
        }
    }
}

/// Styles each paragraph as TextKit lays it out, so a large document costs no more than what's on
/// screen. The attributes are only for display, and never part of the text.
final class EditorStyler: NSObject, NSTextContentStorageDelegate, NSTextLayoutManagerDelegate {
    let paragraphs = ParagraphStyler()

    func textContentStorage(_ textContentStorage: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        guard let storage = textContentStorage.textStorage else { return nil }
        let text = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        paragraphs.style(text, at: range.location)
        return NSTextParagraph(attributedString: text)
    }

    func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation, in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        let fragment = ParagraphFragment(textElement: textElement, range: textElement.elementRange)
        fragment.folds = paragraphs.model?.foldStore
        return fragment
    }

    /// Lays out the paragraphs with `ranges` in them again.
    static func restyle(_ storage: NSTextStorage, _ ranges: [NSRange]) {
        let text = storage.string as NSString
        guard text.length > 0, !ranges.isEmpty else { return }
        storage.beginEditing()
        var last = NSRange(location: NSNotFound, length: 0)
        for range in ranges {
            let location = min(range.location, text.length - 1)
            let paragraphs = text.paragraphRange(for: NSRange(location: location, length: min(range.length, text.length - location)))
            guard paragraphs != last else { continue }
            last = paragraphs
            storage.edited(.editedAttributes, range: paragraphs, changeInLength: 0)
        }
        storage.endEditing()
    }
}

/// A paragraph that draws its ``LineExtras`` too.
nonisolated final class ParagraphFragment: NSTextLayoutFragment {
    var folds: FoldStore?

    /// Looked up each time, because TextKit keeps fragments when what's folded changes.
    var fold: Fold? {
        guard let folds = folds?.value, !folds.isEmpty, let content = textLayoutManager?.textContentManager else { return nil }
        let start = content.offset(from: content.documentRange.location, to: rangeInElement.location)
        return folds.fold(onLine: NSRange(location: start, length: content.offset(from: rangeInElement.location, to: rangeInElement.endLocation)))
    }

    private var extras: LineExtras? {
        guard let text = (textElement as? NSTextParagraph)?.attributedString, text.length > 0 else { return nil }
        return text.attribute(.lineExtras, at: 0, effectiveRange: nil) as? LineExtras
    }

    private var width: CGFloat { textLayoutManager?.textContainer?.size.width ?? 0 }

    override var renderingSurfaceBounds: CGRect {
        let bounds = super.renderingSurfaceBounds
        guard extras != nil || fold != nil else { return bounds }
        return bounds.union(CGRect(x: -layoutFragmentFrame.minX, y: 0, width: width, height: layoutFragmentFrame.height))
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        let (extras, fold) = (extras, fold)
        if extras != nil || fold != nil {
            // A text view draws on the main thread.
            nonisolated(unsafe) let (fragment, context) = (self, context)
            MainActor.assumeIsolated { fragment.draw(extras ?? LineExtras(), fold, at: point, in: context) }
        }
        super.draw(at: point, in: context)
    }

    @MainActor private func draw(_ extras: LineExtras, _ fold: Fold?, at point: CGPoint, in context: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let renderer = ExtrasRenderer(extras: extras, fold: fold, font: CodeEditor.font)
        // An empty line after the last break belongs to the paragraph, and not to what's in it.
        let lines = textLineFragments.filter { $0.characterRange.length > 0 }
        func x(_ location: Int, _ line: NSTextLineFragment) -> CGFloat? {
            guard NSLocationInRange(location, line.characterRange) else { return nil }
            return point.x + line.typographicBounds.minX + line.locationForCharacter(at: location).x
        }
        for (index, line) in lines.enumerated() {
            let bounds = line.typographicBounds.offsetBy(dx: point.x, dy: point.y)
            renderer.draw(
                line: bounds, textEnd: bounds.maxX, maxX: point.x - layoutFragmentFrame.minX + width - 5, isLast: index == lines.count - 1,
                x: { x($0, line) }, firstLineX: { x($0, lines[0]) })
        }
    }
}
#else
/// Styles the paragraphs on and near the screen, so a large document costs no more than what's on
/// screen. TextKit 1 can't style text only for display on UIKit, so the attributes are in the
/// storage. Saving and undo use only its characters.
final class EditorStyler: NSObject, NSLayoutManagerDelegate {
    let paragraphs = ParagraphStyler()
    let plainAttributes: [NSAttributedString.Key: Any]
    /// Goes up when everything needs styling again.
    private var round = 1

    init(font: PlatformFont) { plainAttributes = [.font: font, .foregroundColor: JSONPalette.text] }

    /// Whether a hidden line break stays one. TextKit takes far longer for a line the longer it is, and
    /// without any breaks everything that's hidden would be on one.
    private func isKept(_ lineBreak: Int, in hidden: NSRange) -> Bool {
        guard let lines = paragraphs.model?.lines else { return false }
        func piece(_ location: Int) -> Int { (location - hidden.location) / 4_096 }
        let start = lines.starts[lines.line(at: lineBreak) - 1]
        return piece(max(start, hidden.location)) != piece(lineBreak + 1)
    }

    /// Lines with only what's hidden have no height.
    func layoutManager(
        _ layoutManager: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<CGRect>, lineFragmentUsedRect used: UnsafeMutablePointer<CGRect>,
        baselineOffset: UnsafeMutablePointer<CGFloat>, in container: NSTextContainer, forGlyphRange glyphs: NSRange
    ) -> Bool {
        guard let folds = paragraphs.model?.folds, !folds.isEmpty else { return false }
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        guard let hidden = folds.hiding(characters.location), NSMaxRange(characters) <= NSMaxRange(hidden) else { return false }
        rect.pointee.size.height = 0
        used.pointee.size.height = 0
        baselineOffset.pointee = 0
        return true
    }

    /// Gives the characters of folded lines no glyphs, so they take no room.
    func layoutManager(
        _ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>, properties: UnsafePointer<NSLayoutManager.GlyphProperty>,
        characterIndexes: UnsafePointer<Int>, font: UIFont, forGlyphRange range: NSRange
    ) -> Int {
        guard let folds = paragraphs.model?.folds, !folds.isEmpty, let text = layoutManager.textStorage?.mutableString else { return 0 }
        var changed = Array(UnsafeBufferPointer(start: properties, count: range.length))
        var isChanged = false
        var hidden: NSRange?
        for index in 0..<range.length {
            let character = characterIndexes[index]
            if let known = hidden, NSLocationInRange(character, known) {} else { hidden = folds.hiding(character) }
            guard let hidden else { continue }
            isChanged = true
            if text.character(at: character) == 0x0A, isKept(character, in: hidden) { continue }
            changed[index] = .null
        }
        guard isChanged else { return 0 }
        layoutManager.setGlyphs(glyphs, properties: changed, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
        return range.length
    }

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

/// Draws each paragraph's ``LineExtras`` behind its text.
nonisolated final class EditorLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphs: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphs, at: origin)
        // A text view draws on the main thread.
        nonisolated(unsafe) let manager = self
        MainActor.assumeIsolated { manager.drawExtras(forGlyphRange: glyphs, at: origin) }
    }

    @MainActor private func drawExtras(forGlyphRange glyphs: NSRange, at origin: CGPoint) {
        guard let storage = textStorage, storage.length > 0 else { return }
        let text = storage.string as NSString
        let folds = (delegate as? EditorStyler)?.paragraphs.model?.folds
        enumerateLineFragments(forGlyphRange: glyphs) { rect, used, container, lineGlyphs, _ in
            var characters = self.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
            // What's folded is part of the line before or after it.
            if let hidden = folds?.hiding(characters.location) {
                characters = NSRange(location: NSMaxRange(hidden), length: max(NSMaxRange(characters) - NSMaxRange(hidden), 0))
            }
            guard characters.length > 0 else { return }
            let paragraph = text.paragraphRange(for: NSRange(location: characters.location, length: 0))
            let extras = storage.attribute(.lineExtras, at: characters.location, effectiveRange: nil) as? LineExtras
            let fold = folds?.fold(onLine: paragraph)
            guard extras != nil || fold != nil else { return }
            func x(_ location: Int, in range: NSRange) -> CGFloat? {
                let index = paragraph.location + location
                guard NSLocationInRange(index, range) else { return nil }
                let glyph = self.glyphIndexForCharacter(at: index)
                return origin.x + self.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX + self.location(forGlyphAt: glyph).x
            }
            let renderer = ExtrasRenderer(extras: extras ?? LineExtras(), fold: fold, font: CodeEditor.font)
            renderer.draw(
                line: rect.offsetBy(dx: origin.x, dy: origin.y), textEnd: origin.x + used.maxX, maxX: origin.x + container.size.width - 5,
                isLast: NSMaxRange(characters) >= NSMaxRange(paragraph), x: { x($0, in: characters) }, firstLineX: { x($0, in: paragraph) })
        }
    }
}
#endif
