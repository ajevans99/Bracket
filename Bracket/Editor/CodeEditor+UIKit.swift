#if !os(macOS)
import BracketCore
import GameController
import SwiftUI
import UIKit

/// The document as text, with JSON colored, issues marked, and line numbers where there's room.
///
/// It uses TextKit 1. With TextKit 2, `UITextView` lays out text far beyond the screen for each key:
/// about 0.4 seconds' worth in the middle of a 5 MB document. `NSTextView` doesn't.
struct CodeEditor: UIViewRepresentable {
    var model: EditorModel
    var showsLineNumbers = true
    var isEditable = true
    /// For text that isn't the document's. The document's undo manager would mark it as changed.
    var ownUndoManager: UndoManager?
    @Environment(\.undoManager) private var documentUndoManager
    @Environment(\.barInsets) private var barInsets

    #if os(visionOS)
    private static let baseFont = UIFont.monospacedSystemFont(ofSize: 17, weight: .regular)
    #else
    private static let baseFont = UIFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    #endif
    static var font: UIFont { UIFontMetrics(forTextStyle: .body).scaledFont(for: baseFont) }

    private var undoManager: UndoManager? { ownUndoManager ?? documentUndoManager }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> EditorUITextView {
        let textView = EditorUITextView(font: Self.font)
        let coordinator = context.coordinator
        textView.model = model
        textView.coordinator = coordinator
        textView.disablePrivateUndo()
        model.history.undoManager = undoManager
        textView.showsLineNumbers = showsLineNumbers
        textView.isEditable = isEditable
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.spellCheckingType = .no
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.inlinePredictionType = .no
        textView.writingToolsBehavior = .none
        textView.dataDetectorTypes = []
        textView.isFindInteractionEnabled = true
        textView.alwaysBounceVertical = true
        textView.backgroundColor = .clear
        #if !os(visionOS)
        textView.keyboardDismissMode = .interactive
        #endif
        textView.font = Self.font
        textView.typingAttributes = textView.styler.plainAttributes
        textView.accessibilityLabel = String(localized: "JSON")
        textView.delegate = coordinator
        textView.textStorage.delegate = coordinator
        coordinator.textView = textView
        coordinator.watchForMarks(in: textView)
        textView.linesChanged()
        model.attach(textView)
        return textView
    }

    func updateUIView(_ textView: EditorUITextView, context: Context) {
        model.history.undoManager = undoManager
        textView.setBarInsets(barInsets)
        if textView.isEditable != isEditable { textView.isEditable = isEditable }
        if textView.showsLineNumbers != showsLineNumbers {
            textView.showsLineNumbers = showsLineNumbers
            textView.linesChanged()
        }
    }

    static func dismantleUIView(_ textView: EditorUITextView, coordinator: Coordinator) {
        textView.popover.close()
        coordinator.model.detach(textView)
    }

    final class Coordinator: NSObject, UITextViewDelegate, NSTextStorageDelegate, UIGestureRecognizerDelegate {
        let model: EditorModel
        weak var textView: EditorUITextView?
        /// Set while the text is replaced from disk, which isn't an edit.
        var isLoading = false

        init(model: EditorModel) {
            self.model = model
        }

        // MARK: Problems under a finger or the pointer

        func watchForMarks(in textView: EditorUITextView) {
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            textView.addGestureRecognizer(tap)
            #if os(iOS)
            textView.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered)))
            #endif
        }

        /// The text view's own taps place the insertion point.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        @objc private func tapped(_ tap: UITapGestureRecognizer) {
            guard let textView else { return }
            if let line = textView.foldControl(at: tap.location(in: textView)) {
                textView.popover.close()
                model.toggleFold(at: line)
                textView.foldTouchEnded()
                return
            }
            let target = textView.marks(at: tap.location(in: textView), slop: CGSize(width: 10, height: 6))
            // The onscreen keyboard may be about to move the text.
            let isMoving = textView.isEditable && !textView.isFirstResponder && GCKeyboard.coalesced == nil
            textView.popover.show(target, after: isMoving && target != nil ? .milliseconds(500) : .zero)
        }

        #if os(iOS)
        @objc private func hovered(_ hover: UIHoverGestureRecognizer) {
            guard let textView else { return }
            let isOver = hover.state == .began || hover.state == .changed
            textView.popover.point(at: isOver ? textView.marks(at: hover.location(in: textView), slop: CGSize(width: 2, height: 2)) : nil)
        }
        #endif

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { textView?.popover.close() }

        func textViewDidBeginEditing(_ textView: UITextView) {
            model.isFocused = true
            self.textView?.gutter.setNeedsDisplay()
            model.suggest(isTyping: false)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            model.isFocused = false
            model.dismissSuggestions()
            self.textView?.gutter.setNeedsDisplay()
        }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            var actions: [UIMenuElement] = []
            if model.source?.isReference(range.location) == true {
                actions.append(
                    UIAction(title: String(localized: "Go to Definition"), image: UIImage(systemName: "arrow.turn.right.down")) { [model] _ in
                        model.source?.follow(range.location)
                    })
            }
            if Platform.opensLinks, let url = LinkFinder.link(in: textView.textStorage.string as NSString, at: range.location) {
                actions.append(UIAction(title: String(localized: "Open Link"), image: UIImage(systemName: "safari")) { _ in Platform.open(url) })
            }
            return actions.isEmpty ? nil : UIMenu(children: actions + suggestedActions)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isLoading else { return }
            model.selectionChanged(to: textView.selectedRange, in: textView.textStorage.string as NSString)
            self.textView?.gutter.setNeedsDisplay()
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard let editor = self.textView, !editor.isComposing else { return true }
            let content = textView.textStorage.mutableString
            switch text {
            case "\n":
                editor.type(JSONTyping.newline(in: content, at: range, unit: Preferences.indent.text))
            case "\t" where model.isSuggesting:
                model.takeSuggestion()
                return false
            case "\t" where Preferences.indent != .tab:
                editor.insert(Preferences.indent.text, at: range)
            case "":
                // Delete takes one character before the insertion point.
                guard Preferences.closesPairs, range.length == 1, textView.selectedRange == NSRange(location: NSMaxRange(range), length: 0),
                    let edit = JSONTyping.deletingBackward(in: content, at: textView.selectedRange)
                else { return true }
                editor.type(edit)
            default:
                guard Preferences.closesPairs, let edit = JSONTyping.typing(text, in: content, at: range) else { return true }
                editor.type(edit)
            }
            model.suggest(isTyping: true)
            return false
        }

        func textViewDidChange(_ textView: UITextView) { model.suggest(isTyping: true) }

        /// The last point at which attributes can change as part of an edit.
        func textStorage(
            _ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorage.EditActions, range editedRange: NSRange,
            changeInLength delta: Int
        ) {
            guard editedMask.contains(.editedCharacters), !isLoading else { return }
            textView?.styler.invalidate(editedRange, in: textStorage)
        }

        func textStorage(
            _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorage.EditActions, range editedRange: NSRange,
            changeInLength delta: Int
        ) {
            guard editedMask.contains(.editedCharacters), !isLoading else { return }
            model.edited(textStorage.string as NSString, range: editedRange, delta: delta)
            textView?.edited()
            textView?.popover.close()
        }
    }
}

final class EditorUITextView: UITextView, EditorTextView {
    weak var model: EditorModel? { didSet { styler.paragraphs.model = model } }
    weak var coordinator: CodeEditor.Coordinator?
    let styler: EditorStyler
    /// Kept here because the layout manager doesn't.
    private let storage = NSTextStorage()
    var showsLineNumbers = true
    private(set) lazy var gutter = GutterView(textView: self)
    private(set) lazy var popover = MarkPopover(
        view: self, fixes: { [weak self] in self?.model?.fixes(for: $0) ?? [] }, apply: { [weak self] in self?.model?.source?.apply($0) })

    init(font: UIFont) {
        styler = EditorStyler(font: font)
        let layoutManager = EditorLayoutManager()
        // Lays out what's on screen without everything above it.
        layoutManager.allowsNonContiguousLayout = true
        layoutManager.delegate = styler
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        NotificationCenter.default.addObserver(self, selector: #selector(restyleAll), name: .appearanceChanged, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The document's. See ``EditHistory``.
    override var undoManager: UndoManager? { model?.history.undoManager }

    var editorText: String { textStorage.string }
    var isComposing: Bool { markedTextRange != nil }

    /// Stops the text view from recording changes that ``EditHistory`` records.
    func disablePrivateUndo() { super.undoManager?.disableUndoRegistration() }

    func load(_ text: String) {
        coordinator?.isLoading = true
        textStorage.setAttributedString(NSAttributedString(string: text, attributes: styler.plainAttributes))
        selectedRange = NSRange(location: 0, length: 0)
        coordinator?.isLoading = false
        linesChanged()
    }

    func replace(_ range: NSRange, with text: String, name: String) {
        let caret = selectedRange.location
        model?.history.endStep()
        change(range, to: text, caret: min(caret, textStorage.length + text.utf16.count - range.length))
        model?.history.endStep()
        undoManager?.setActionName(name)
    }

    func revert(_ range: NSRange, to text: String) {
        change(range, to: text, caret: range.location + text.utf16.count)
        scrollToSelection()
    }

    func type(_ edit: TypedEdit) {
        if !edit.text.isEmpty || edit.range.length > 0 { insert(edit.text, at: edit.range) }
        selectedRange = edit.selection
    }

    /// Types a character from the bar above the keyboard, as if it were from the keyboard.
    private func typeCharacter(_ character: String) {
        if coordinator?.textView(self, shouldChangeTextIn: selectedRange, replacementText: character) != false { insertText(character) }
    }

    func insert(_ text: String, at range: NSRange) { change(range, to: text, caret: range.location + text.utf16.count) }

    /// Changes the text storage rather than using `replace(_:withText:)`, which applies the
    /// keyboard's smart punctuation to the text around the change, curling JSON's quotation marks.
    private func change(_ range: NSRange, to text: String, caret: Int) {
        inputDelegate?.textWillChange(self)
        inputDelegate?.selectionWillChange(self)
        textStorage.replaceCharacters(in: range, with: NSAttributedString(string: text, attributes: styler.plainAttributes))
        selectedRange = NSRange(location: caret, length: 0)
        inputDelegate?.selectionDidChange(self)
        inputDelegate?.textDidChange(self)
    }

    private func textRange(for range: NSRange) -> UITextRange? {
        guard let start = position(from: beginningOfDocument, offset: range.location), let end = position(from: start, offset: range.length)
        else { return nil }
        return textRange(from: start, to: end)
    }

    func show(_ range: NSRange, selects: Bool, takesFocus: Bool, arrival: Arrival) {
        selectedRange = selects ? range : NSRange(location: range.location, length: 0)
        scrollToSelection()
        // Without a hardware keyboard, focus would bring up the onscreen one over the problem list.
        if takesFocus, window != nil, GCKeyboard.coalesced != nil { becomeFirstResponder() }
        Task {
            // Text that hasn't been laid out has an estimated height. Once it's on screen its place
            // is known. Until then, UIKit can also put back where the text was.
            for _ in 0..<20 {
                guard !isTracking, scrollToSelection() else { break }
                try? await Task.sleep(for: .milliseconds(25))
            }
            if arrival == .enter { try? await Task.sleep(for: Platform.arrivalTime) }
            flash(range)
        }
    }

    /// Brings the selection's start into the part of the text that no bar or keyboard covers. Returns
    /// whether it wasn't there already.
    @discardableResult
    private func scrollToSelection() -> Bool {
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: selectedRange.location, length: 0))
        guard let start = position(from: beginningOfDocument, offset: selectedRange.location) else { return false }
        let caret = caretRect(for: start)
        let visible = bounds.inset(by: adjustedContentInset)
        guard caret.minY.isFinite, visible.height > 0, caret.minY < visible.minY + 8 || caret.maxY > visible.maxY - 8 else { return false }
        let top = -adjustedContentInset.top
        let bottom = max(contentSize.height + adjustedContentInset.bottom - bounds.height, top)
        let offset = min(max(caret.midY - adjustedContentInset.top - visible.height * 0.4, top), bottom)
        // At either end, that's as near as it gets.
        guard abs(offset - contentOffset.y) > 1 else { return false }
        contentOffset.y = offset
        return true
    }

    func marks(at point: CGPoint, slop: CGSize) -> MarkPopover.Target? {
        guard let model, !model.marks.isEmpty, textStorage.length > 0, alpha > 0 else { return nil }
        let inContainer = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
        let location = layoutManager.characterIndex(for: inContainer, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
        guard !showsLineNumbers || point.x >= textContainerInset.left else {
            return model.marks(onLine: (textStorage.string as NSString).lineRange(for: NSRange(location: location, length: 0)), rects: rects)
        }
        return model.marks(at: point, near: location, slop: slop, rects: rects)
    }

    /// Where text is, line by line.
    private func rects(_ range: NSRange) -> [CGRect] {
        // At the end of the text, the last character stands for what's missing after it.
        let location = min(range.location, textStorage.length - 1)
        let characters = NSRange(location: location, length: min(range.length, textStorage.length - location))
        let glyphs = layoutManager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        var rects: [CGRect] = []
        layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textContainer) {
            rect, _ in
            rects.append(rect.offsetBy(dx: self.textContainerInset.left, dy: self.textContainerInset.top))
        }
        return rects
    }

    /// Points out a value, because a text view that isn't focused doesn't show its selection.
    private func flash(_ range: NSRange) {
        guard range.length > 0, range.length < 2_000, let textRange = textRange(for: range) else { return }
        let highlight = UIView()
        highlight.isUserInteractionEnabled = false
        for selection in selectionRects(for: textRange).prefix(40) where selection.rect.width > 0 {
            let view = UIView(frame: selection.rect.insetBy(dx: -2, dy: -1))
            view.backgroundColor = tintColor.withAlphaComponent(0.3)
            view.layer.cornerRadius = 4
            highlight.addSubview(view)
        }
        addSubview(highlight)
        UIView.animate(withDuration: 0.6, delay: 0.7) {
            highlight.alpha = 0
        } completion: { _ in
            highlight.removeFromSuperview()
        }
    }

    func restyle(_ ranges: [NSRange]) {
        for range in ranges where textStorage.length > 0 {
            let location = min(range.location, textStorage.length - 1)
            styler.invalidate(NSRange(location: location, length: min(range.length, textStorage.length - location)), in: textStorage)
        }
        setNeedsLayout()
        gutter.setNeedsDisplay()
    }

    @objc func restyleAll() {
        styler.invalidate()
        setNeedsLayout()
        gutter.setNeedsDisplay()
    }

    /// Called while TextKit is still processing the edit, when changing the layout raises an
    /// exception. The rest happens in `layoutSubviews`.
    func edited() { setNeedsLayout() }

    private func styleVisibleText() {
        // Changing attributes would end what an input method is composing.
        guard textStorage.length > 0, bounds.height > 0, !isComposing else { return }
        // Past the edges too, so lines that wrap differently once they're styled do it off screen.
        let nearby = CGRect(x: 0, y: contentOffset.y - textContainerInset.top, width: bounds.width, height: bounds.height)
            .insetBy(dx: 0, dy: -bounds.height / 2)
        let glyphs = layoutManager.glyphRange(forBoundingRect: nearby, in: textContainer)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        for range in model?.folds.visible(in: characters) ?? [characters] { styler.style(textStorage, in: range) }
    }

    func startFind() { findInteraction?.presentFindNavigator(showingReplace: false) }

    /// The number of lines changed, so the numbers may need more room.
    func linesChanged() {
        guard let model else { return }
        let numberFont = EditorGutter.font(for: CodeEditor.font)
        let width = showsLineNumbers ? EditorGutter.width(lines: model.lines.count, font: numberFont) : EditorGutter.controlWidth
        if textContainerInset.left != width {
            textContainerInset = UIEdgeInsets(top: 8, left: width, bottom: 12, right: 10)
            // Not while SwiftUI is laying out.
            Task { model.gutterWidth = width }
        }
        gutter.setNeedsDisplay()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // There's nothing to read in a new document, so it's ready for typing.
        if window != nil, textStorage.length == 0 { Task { becomeFirstResponder() } }
    }

    override func layoutSubviews() {
        linesChanged()
        styleVisibleText()
        super.layoutSubviews()
        if window != nil, bounds.height > 0 { model?.viewDidLayOut() }
        if gutter.superview == nil { addSubview(gutter) }
        // Pinned to the leading edge of what's on screen.
        let frame = CGRect(x: 0, y: contentOffset.y, width: textContainerInset.left, height: bounds.height)
        if gutter.frame != frame { gutter.frame = frame }
        gutter.setNeedsDisplay()
        guard window != nil, !isUpdatingPinned else { return }
        // Once for each time through the run loop, and not while SwiftUI is laying out.
        isUpdatingPinned = true
        Task {
            isUpdatingPinned = false
            model?.updatePinned()
        }
    }

    private var isUpdatingPinned = false

    // MARK: Folding and pinned lines

    var content: NSString { textStorage.mutableString }

    func foldsChanged(_ ranges: [NSRange]) {
        for range in ranges {
            let range = NSIntersectionRange(range, NSRange(location: 0, length: textStorage.length))
            layoutManager.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
            layoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        }
        // TextKit fills in what's between the parts it has laid out a little at a time, and measures everything
        // again after each. With thousands of folds that takes seconds, and all at once it doesn't, as long as
        // most of the text is hidden.
        if let folds = model?.folds, ranges.contains(where: { $0.length > 100_000 }),
            textStorage.length - folds.hidden.reduce(0, { $0 + $1.length }) < 300_000
        {
            layoutManager.ensureLayout(for: textContainer)
        }
        // What appears hasn't been styled if it was never on screen.
        setNeedsLayout()
        setNeedsDisplay()
        gutter.setNeedsDisplay()
    }

    func location(below distance: CGFloat) -> Int? {
        let y = contentOffset.y + adjustedContentInset.top + distance - textContainerInset.top
        guard y >= 0, textStorage.length > 0 else { return nil }
        let location = layoutManager.characterIndex(for: CGPoint(x: 0, y: y), in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
        return model?.folds.hiding(location).map(NSMaxRange) ?? location
    }

    /// Keeps what's scrolled to clear of the pinned lines.
    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
        let covered = model?.pinnedHeight(over: selectedRange.location) ?? 0
        super.scrollRectToVisible(CGRect(x: rect.minX, y: rect.minY - covered, width: rect.width, height: rect.height + covered), animated: animated)
    }

    /// The start of a line whose folding control, or the badge after it, is at a point.
    func foldControl(at point: CGPoint) -> Int? {
        guard let model, textStorage.length > 0 else { return nil }
        let inContainer = CGPoint(x: max(point.x - textContainerInset.left, 0), y: point.y - textContainerInset.top)
        var location = layoutManager.characterIndex(for: inContainer, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
        if let hidden = model.folds.hiding(location) { location = point.x < textContainerInset.left ? NSMaxRange(hidden) : hidden.location - 1 }
        let control = textContainerInset.left - EditorGutter.controlWidth
        if point.x < textContainerInset.left {
            return (!showsLineNumbers || point.x > control - 6) && model.foldState(at: location).canFold ? location : nil
        }
        let line = content.lineRange(for: NSRange(location: location, length: 0))
        guard let fold = model.folds.fold(onLine: line), let end = rects(NSRange(location: fold.hidden.location - 2, length: 1)).last else { return nil }
        return FoldBadge(text: FoldBadge.text(for: fold), font: CodeEditor.font).rect(after: end.maxX, line: end).insetBy(dx: -8, dy: -6).contains(point)
            ? location : nil
    }

    /// Whether a touch is on a folding control. The text view's own taps would bring up the keyboard for it.
    private var isFoldTouch = false

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let view = super.hitTest(point, with: event)
        isFoldTouch = view != nil && !isFirstResponder && foldControl(at: point) != nil
        return view
    }

    override var canBecomeFirstResponder: Bool { !isFoldTouch && super.canBecomeFirstResponder }

    func foldTouchEnded() {
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            isFoldTouch = false
        }
    }

    #if os(visionOS)
    func suggestionsChanged() {}
    #else
    /// The characters JSON needs most, which the onscreen keyboard keeps on other pages.
    private static let characters = ["{", "}", "[", "]", "\"", ":", ","]

    private lazy var keyBar: KeyBar = {
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 48))
        bar.items = Self.characters.map { character in
            // Images share one piece of glass, and titles don't.
            let item = UIBarButtonItem(primaryAction: UIAction(image: Self.glyph(character)) { [weak self] _ in self?.typeCharacter(character) })
            item.accessibilityLabel = character
            return item
        }
        return KeyBar(toolbar: bar)
    }()

    private static func glyph(_ character: String) -> UIImage {
        let text = NSAttributedString(string: character, attributes: [.font: UIFont.monospacedSystemFont(ofSize: 20, weight: .medium)])
        let size = CGSize(width: 14, height: 24)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let bounds = text.size()
            text.draw(at: CGPoint(x: (size.width - bounds.width) / 2, y: (size.height - bounds.height) / 2))
        }.withRenderingMode(.alwaysTemplate)
    }

    private var isPhone: Bool { traitCollection.userInterfaceIdiom == .phone }

    override var inputAccessoryView: UIView? {
        get { isPhone && isEditable ? keyBar : nil }
        set {}
    }

    /// On iPhone they take the place of the characters above the keyboard, with the characters after them.
    /// On iPad they go in the keyboard's own bar.
    func suggestionsChanged() {
        let suggestions = model?.suggestions
        if isPhone {
            keyBar.show(
                suggestions.map { suggestions in
                    SuggestionRow(suggestions: suggestions, characters: Self.characters) { [weak self] in
                        self?.typeCharacter($0)
                    } onTake: { [weak self] in
                        self?.model?.takeSuggestion($0)
                    }
                })
            return
        }
        let items = (suggestions?.items.prefix(5) ?? []).map { suggestion in
            let item = UIBarButtonItem(
                title: suggestion.label.count > 24 ? suggestion.label.prefix(24) + "…" : suggestion.label,
                primaryAction: UIAction { [weak self] _ in self?.model?.takeSuggestion(suggestion) })
            item.title = suggestion.label.count > 24 ? suggestion.label.prefix(24) + "…" : suggestion.label
            item.accessibilityLabel = suggestion.accessibilityText
            return item
        }
        inputAssistantItem.trailingBarButtonGroups = items.isEmpty ? [] : [UIBarButtonItemGroup(barButtonItems: items, representativeItem: nil)]
    }
    #endif
}

#if !os(visionOS)
/// Holds a toolbar just above the keyboard, which would otherwise touch it.
private final class KeyBar: UIView {
    private static let gap: CGFloat = 8
    private static let margin: CGFloat = 20
    private let toolbar: UIToolbar
    private var row: UIHostingController<AnyView>?

    init(toolbar: UIToolbar) {
        self.toolbar = toolbar
        toolbar.sizeToFit()
        super.init(frame: CGRect(x: 0, y: 0, width: toolbar.frame.width, height: toolbar.frame.height + Self.gap))
        autoresizingMask = .flexibleWidth
        toolbar.autoresizingMask = .flexibleWidth
        addSubview(toolbar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows a row in place of the toolbar, or the toolbar again.
    func show(_ content: SuggestionRow?) {
        toolbar.isHidden = content != nil
        guard let content else {
            row?.view.isHidden = true
            return
        }
        // The same glass as the toolbar's.
        let view = AnyView(content.frame(height: 48).glassEffect(.regular.interactive(), in: .capsule))
        if let row {
            row.rootView = view
            row.view.isHidden = false
            return
        }
        let row = UIHostingController(rootView: view)
        row.view.backgroundColor = .clear
        row.safeAreaRegions = []
        row.view.frame = CGRect(x: Self.margin, y: 0, width: bounds.width - Self.margin * 2, height: 48)
        row.view.autoresizingMask = .flexibleWidth
        addSubview(row.view)
        self.row = row
    }

    /// Lets touches in the gap reach the text behind it.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let view = super.hitTest(point, with: event)
        return view === self ? nil : view
    }
}
#endif

final class GutterView: UIView {
    private weak var textView: EditorUITextView?

    init(textView: EditorUITextView) {
        self.textView = textView
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        contentMode = .redraw
        backgroundColor = .clear
        isOpaque = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        guard let textView, let model = textView.model else { return }
        let offset = textView.textContainerInset.top - textView.contentOffset.y
        EditorGutter(model: model, textFont: CodeEditor.font, bounds: bounds, offset: offset, showsNumbers: textView.showsLineNumbers)
            .draw(textView.layoutManager)
    }
}
#endif
