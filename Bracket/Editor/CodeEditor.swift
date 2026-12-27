#if os(macOS)
import AppKit
import BracketCore
import SwiftUI

/// The document as text, with JSON colored, issues marked, and line numbers.
struct CodeEditor: NSViewRepresentable {
    var model: EditorModel
    var isEditable = true
    /// For text that isn't the document's. The document's undo manager would mark it as changed.
    var ownUndoManager: UndoManager?
    @Environment(\.undoManager) private var documentUndoManager

    static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    private var undoManager: UndoManager? { ownUndoManager ?? documentUndoManager }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> EditorContainer {
        let container = EditorContainer(model: model, coordinator: context.coordinator)
        context.coordinator.textView = container.textView
        context.coordinator.undoManager = undoManager
        container.textView.isEditable = isEditable
        model.attach(container.textView)
        return container
    }

    func updateNSView(_ container: EditorContainer, context: Context) {
        context.coordinator.undoManager = undoManager
        if container.textView.isEditable != isEditable { container.textView.isEditable = isEditable }
    }

    static func dismantleNSView(_ container: EditorContainer, coordinator: Coordinator) {
        coordinator.model.detach(container.textView)
        if let storage = container.textView.textStorage { coordinator.undoManager?.removeAllActions(withTarget: storage) }
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        let model: EditorModel
        let styler = EditorStyler()
        weak var textView: EditorNSTextView?
        /// The document's, so edits mark it as changed, or the attached schema's.
        weak var undoManager: UndoManager?
        /// Set while the text is replaced from disk, which isn't an edit.
        var isLoading = false

        init(model: EditorModel) {
            self.model = model
            styler.paragraphs.model = model
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undoManager }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isLoading, let textView else { return }
            model.selectionChanged(to: textView.selectedRange(), in: textView.string as NSString)
            textView.container?.gutter.needsDisplay = true
        }

        func textStorage(
            _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange,
            changeInLength delta: Int
        ) {
            guard editedMask.contains(.editedCharacters), !isLoading else { return }
            model.edited(textStorage.string as NSString, range: editedRange, delta: delta)
            textView?.popover.close()
            textView?.textChangedUnderPointer()
            // Room for the line numbers is made in `layout`, because TextKit is still processing the edit.
            textView?.container?.needsLayout = true
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let editor = self.textView, let text = textView.textStorage?.mutableString else { return false }
            let isSuggesting = model.isSuggesting
            let isList = isSuggesting && !editor.isCompleting
            // The rest of a word ahead of the insertion point can be more than someone means to type, so Return
            // leaves it. In quotation marks there's nothing else for Return to do.
            let takesReturn = isList || isSuggesting && model.suggestions?.context.isInQuotes == true
            switch selector {
            case #selector(NSResponder.moveDown(_:)) where isList: model.moveSuggestion(by: 1)
            case #selector(NSResponder.moveUp(_:)) where isList: model.moveSuggestion(by: -1)
            case #selector(NSResponder.insertTab(_:)) where isSuggesting, #selector(NSResponder.insertNewline(_:)) where takesReturn: model.takeSuggestion()
            case #selector(NSResponder.cancelOperation(_:)) where isSuggesting, #selector(NSTextView.complete(_:)) where isSuggesting:
                model.dismissSuggestions()
            // Escape, and Control-Space with it, ask for suggestions as they do elsewhere on the Mac.
            case #selector(NSTextView.complete(_:)), #selector(NSResponder.cancelOperation(_:)):
                guard textView.isEditable else { return false }
                model.suggest(isTyping: true, isRequested: true)
            case #selector(NSResponder.insertNewline(_:)):
                editor.type(JSONTyping.newline(in: text, at: textView.selectedRange(), unit: Preferences.indent.text))
                model.suggest(isTyping: true)
            case #selector(NSResponder.deleteBackward(_:)):
                if Preferences.closesPairs, let edit = JSONTyping.deletingBackward(in: text, at: textView.selectedRange()) {
                    editor.type(edit)
                } else {
                    textView.deleteBackward(nil)
                }
                model.suggest(isTyping: true)
            case #selector(NSResponder.insertTab(_:)):
                textView.insertText(Preferences.indent.text, replacementRange: textView.selectedRange())
            default: return false
            }
            return true
        }
    }
}

/// The text view in its scroll view. The line numbers scroll with the text, so they pass under the
/// toolbar the same way. The background is the window's (``ContentBackground``).
final class EditorContainer: NSView {
    let textView: EditorNSTextView
    let gutter: GutterView
    /// Nothing else keeps it.
    private let content: FoldingContentStorage
    private let scrollView = NSScrollView()
    private let model: EditorModel

    init(model: EditorModel, coordinator: CodeEditor.Coordinator) {
        self.model = model
        content = FoldingContentStorage(folds: model.foldStore)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        let layoutManager = NSTextLayoutManager()
        layoutManager.textContainer = container
        content.addTextLayoutManager(layoutManager)
        content.primaryTextLayoutManager = layoutManager
        textView = EditorNSTextView(frame: .zero, textContainer: container)
        gutter = GutterView(model: model, textView: textView)
        super.init(frame: .zero)
        textView.container = self
        textView.model = model
        textView.coordinator = coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.inlinePredictionType = .no
        textView.writingToolsBehavior = .none
        textView.font = CodeEditor.font
        textView.typingAttributes = [.font: CodeEditor.font, .foregroundColor: NSColor.textColor]
        textView.drawsBackground = false
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel(String(localized: "JSON"))
        textView.delegate = coordinator
        textView.textStorage?.delegate = coordinator
        textView.textContentStorage?.delegate = coordinator.styler
        textView.textLayoutManager?.delegate = coordinator.styler

        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.documentView = textView
        scrollView.contentView.postsBoundsChangedNotifications = true
        textView.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        center.addObserver(self, selector: #selector(scrolled), name: NSView.frameDidChangeNotification, object: textView)
        center.addObserver(textView, selector: #selector(EditorNSTextView.restyleAll), name: .appearanceChanged, object: nil)

        scrollView.frame = bounds
        scrollView.autoresizingMask = [.width, .height]
        addSubview(scrollView)
        textView.addSubview(gutter)
        linesChanged()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The number of lines changed, so the numbers may need more room.
    func linesChanged() {
        let width = EditorGutter.width(lines: model.lines.count, font: EditorGutter.font(for: CodeEditor.font))
        if textView.gutterWidth != width {
            textView.gutterWidth = width
            // The container is narrower by twice this. ``EditorNSTextView/textContainerOrigin`` puts
            // all of it on the leading side.
            textView.textContainerInset = NSSize(width: width / 2, height: 8)
            // Not while SwiftUI is laying out.
            Task { model.gutterWidth = width }
        }
        scrolled()
    }

    /// Keeps the numbers beside the lines on screen.
    /// What's showing now, to slide away.
    func picture() -> CGImage? {
        guard let picture = scrollView.bitmapImageRepForCachingDisplay(in: scrollView.bounds) else { return nil }
        scrollView.cacheDisplay(in: scrollView.bounds, to: picture)
        return picture.cgImage
    }

    /// Slides from what was showing to what is, in the direction it was scrolled.
    ///
    /// The text is already there. Scrolling through what's in between would mean laying it out on the way, and
    /// each estimate of its height that turns out wrong would show as a jump.
    func slide(from old: CGImage, by distance: CGFloat) {
        guard let layer = scrollView.layer, let parent = layer.superlayer else { return }
        let leaving = CALayer()
        leaving.contents = old
        leaving.contentsScale = window?.backingScaleFactor ?? 2
        leaving.contentsGravity = .resize
        leaving.frame = layer.frame
        leaving.opacity = 0
        parent.addSublayer(leaving)
        // Down in the text is up on screen for what leaves.
        let isFlipped = parent.contentsAreFlipped()
        let travel = min(abs(distance), 90) * (distance > 0 ? 1 : -1) * (isFlipped ? 1 : -1)
        CATransaction.begin()
        CATransaction.setCompletionBlock { leaving.removeFromSuperlayer() }
        for (layer, isLeaving) in [(leaving, true), (layer, false)] {
            let move = CABasicAnimation(keyPath: "transform.translation.y")
            (move.fromValue, move.toValue) = isLeaving ? (0, -travel) : (travel, 0)
            let fade = CABasicAnimation(keyPath: "opacity")
            (fade.fromValue, fade.toValue) = isLeaving ? (1, 0) : (0, 1)
            let group = CAAnimationGroup()
            group.animations = [move, fade]
            group.duration = 0.3
            group.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            layer.add(group, forKey: "slide")
        }
        CATransaction.commit()
    }

    @objc private func scrolled() {
        let visible = scrollView.contentView.documentVisibleRect
        let frame = NSRect(x: 0, y: visible.minY, width: textView.gutterWidth, height: visible.height)
        if gutter.frame.origin != frame.origin {
            textView.popover.close()
            if model.isSuggesting { textView.suggestionsChanged() }
        }
        gutter.frame = frame
        gutter.needsDisplay = true
        guard window != nil, !isUpdatingPinned else { return }
        // Once for each time through the run loop, and not while SwiftUI is laying out.
        isUpdatingPinned = true
        Task {
            isUpdatingPinned = false
            model.updatePinned()
        }
    }

    private var isUpdatingPinned = false

    override func layout() {
        super.layout()
        linesChanged()
        if window != nil, bounds.height > 0 { model.viewDidLayOut() }
    }
}

final class GutterView: NSView {
    private let model: EditorModel
    private weak var textView: EditorNSTextView?

    init(model: EditorModel, textView: EditorNSTextView) {
        self.model = model
        self.textView = textView
        super.init(frame: .zero)
        clipsToBounds = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let textView, let layoutManager = textView.textLayoutManager else { return }
        let offset = convert(textView.textContainerOrigin, from: textView).y
        EditorGutter(model: model, textFont: CodeEditor.font, bounds: bounds, offset: offset, showsControls: isPointerInside).draw(layoutManager)
    }

    private var isPointerInside = false { didSet { if isPointerInside != oldValue { needsDisplay = true } } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingAreas.isEmpty else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isPointerInside = true }
    override func mouseExited(with event: NSEvent) { isPointerInside = false }

    /// A click selects the line, like other editors. At the folding control, it folds.
    override func mouseDown(with event: NSEvent) {
        guard let textView else { return }
        let point = textView.convert(event.locationInWindow, from: nil)
        let location = textView.characterIndexForInsertion(at: NSPoint(x: 0, y: point.y))
        if convert(event.locationInWindow, from: nil).x > bounds.maxX - EditorGutter.controlWidth, model.foldState(at: location).canFold {
            model.toggleFold(at: location)
            return
        }
        let text = textView.string as NSString
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(text.lineRange(for: NSRange(location: min(location, text.length), length: 0)))
    }
}

final class EditorNSTextView: NSTextView, EditorTextView {
    weak var model: EditorModel?
    weak var container: EditorContainer?
    weak var coordinator: CodeEditor.Coordinator?
    var gutterWidth: CGFloat = 0
    private(set) lazy var popover = MarkPopover(
        view: self, fixes: { [weak self] in self?.model?.fixes(for: $0) ?? [] }, apply: { [weak self] in self?.model?.source?.apply($0) })

    override var textContainerOrigin: NSPoint { NSPoint(x: gutterWidth, y: textContainerInset.height) }

    var editorText: String { string }

    func load(_ text: String) {
        coordinator?.isLoading = true
        // What was typed in the old text can't be undone in the new.
        if let textStorage { undoManager?.removeAllActions(withTarget: textStorage) }
        textStorage?.setAttributedString(NSAttributedString(string: text, attributes: typingAttributes))
        setSelectedRange(NSRange(location: 0, length: 0))
        coordinator?.isLoading = false
        container?.linesChanged()
    }

    func replace(_ range: NSRange, with text: String, name: String) {
        breakUndoCoalescing()
        // shouldChange and didChange around the edit make it one undoable change.
        guard shouldChangeText(in: range, replacementString: text) else { return }
        replaceCharacters(in: range, with: text)
        didChangeText()
        breakUndoCoalescing()
        undoManager?.setActionName(name)
    }

    func show(_ range: NSRange, selects: Bool, takesFocus: Bool, arrival: Arrival) {
        setSelectedRange(selects ? range : NSRange(location: range.location, length: 0))
        if takesFocus, !isHiddenOrHasHiddenAncestor { window?.makeFirstResponder(self) }
        guard arrival == .jump else {
            arrive(at: range, arrival)
            return
        }
        scrollToSelection()
        // Text that hasn't been laid out has an estimated height, so the first scroll can land
        // beside it. Once it's on screen its place is known.
        Task {
            scrollToSelection()
            point(out: range)
        }
    }

    private func point(out range: NSRange) {
        if range.length > 0, range.length < 2_000, NSMaxRange(range) <= content.length { showFindIndicator(for: range) }
    }

    /// Goes to what a reference leads to, and then points it out.
    private func arrive(at range: NSRange, _ arrival: Arrival) {
        guard let clip = enclosingScrollView?.contentView else { return }
        let start = clip.bounds.minY
        let old = arrival == .scroll && !Platform.reducesMotion ? container?.picture() : nil
        // Text that hasn't been laid out has an estimated height. Once it's there its place is known.
        for _ in 0..<2 {
            center(range)
            textLayoutManager?.textViewportLayoutController.layoutViewport()
        }
        let distance = clip.bounds.minY - start
        let moves = abs(distance) > 1
        if let old, moves { container?.slide(from: old, by: distance) }
        Task {
            // The picture that pops out is of the text as it's drawn, so not while it's moving.
            if !Platform.reducesMotion, arrival == .enter || moves { try? await Task.sleep(for: Platform.arrivalTime) }
            center(range)
            point(out: range)
        }
    }

    /// Scrolls so that there's text to see on both sides of a place, unless it's already well in view.
    private func center(_ range: NSRange) {
        guard let clip = enclosingScrollView?.contentView, let goal = centered(range), let place = rects(NSRange(location: range.location, length: 1)).first
        else { return }
        let (top, bottom) = (visibleTop + (model?.pinnedHeight(over: range.location) ?? 0), clip.bounds.maxY - (enclosingScrollView?.contentInsets.bottom ?? 0))
        let margin = (bottom - top) * 0.1
        if place.minY < top + margin || place.maxY > bottom - margin { scroll(toY: goal) }
    }

    /// Where to scroll to for a place to be a third of the way down, or as near to that as it goes.
    private func centered(_ range: NSRange) -> CGFloat? {
        guard let scrollView = enclosingScrollView, let layoutManager = textLayoutManager, let content = layoutManager.textContentManager,
            let start = content.location(content.documentRange.location, offsetBy: range.location)
        else { return nil }
        layoutManager.ensureLayout(for: NSTextRange(location: start))
        guard let place = rects(NSRange(location: range.location, length: 1)).first else { return nil }
        let (insets, height) = (scrollView.contentInsets, scrollView.contentView.bounds.height)
        let highest = -insets.top
        let lowest = max(frame.height + insets.bottom - height, highest)
        return min(max(place.minY - insets.top - (height - insets.top - insets.bottom) / 3, highest), lowest)
    }

    private func scroll(toY y: CGFloat) {
        guard let scrollView = enclosingScrollView else { return }
        let clip = scrollView.contentView
        guard abs(y - clip.bounds.minY) > 0.1 else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    private func scrollToSelection() {
        let range = selectedRange()
        if let layoutManager = textLayoutManager, let content = layoutManager.textContentManager,
            let start = content.location(content.documentRange.location, offsetBy: range.location)
        {
            layoutManager.ensureLayout(for: NSTextRange(location: start))
        }
        scrollRangeToVisible(NSRange(location: range.location, length: min(range.length, 200)))
    }

    // MARK: Folding and pinned lines

    var content: NSString { textStorage?.mutableString ?? "" }

    func foldsChanged(_ ranges: [NSRange]) {
        if let layoutManager = textLayoutManager, let content = layoutManager.textContentManager {
            // Marking hundreds of thousands of paragraphs as edited takes seconds. Their layout is all that changed.
            for range in ranges {
                guard let start = content.location(content.documentRange.location, offsetBy: range.location),
                    let end = content.location(start, offsetBy: range.length), let range = NSTextRange(location: start, end: end)
                else { continue }
                layoutManager.invalidateLayout(for: range)
            }
            layoutManager.textViewportLayoutController.layoutViewport()
        }
        container?.gutter.needsDisplay = true
        container?.needsLayout = true
        needsDisplay = true
    }

    /// Where the text starts to show, under the toolbar.
    private var visibleTop: CGFloat {
        guard let scrollView = enclosingScrollView else { return visibleRect.minY }
        return scrollView.contentView.bounds.minY + scrollView.contentInsets.top
    }

    func location(below distance: CGFloat) -> Int? {
        guard let layoutManager = textLayoutManager, let content = layoutManager.textContentManager else { return nil }
        let y = visibleTop + distance - textContainerOrigin.y
        guard y >= 0, let fragment = layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: y)) else { return nil }
        return content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
    }

    /// Keeps what's scrolled to clear of the pinned lines.
    override func scrollRangeToVisible(_ range: NSRange) {
        super.scrollRangeToVisible(range)
        guard let model, let scrollView = enclosingScrollView, let rect = rects(NSRange(location: range.location, length: 1)).first else { return }
        let covered = model.pinnedHeight(over: range.location)
        let missing = visibleTop + covered - rect.minY
        guard covered > 0, missing > 0 else { return }
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(clip.bounds.minY - missing, -scrollView.contentInsets.top)))
        scrollView.reflectScrolledClipView(clip)
    }

    /// Whether a point is on the badge of something folded, and where that starts.
    private func fold(at point: NSPoint) -> Int? {
        guard let model, !model.folds.isEmpty else { return nil }
        let location = characterIndexForInsertion(at: point)
        let line = content.lineRange(for: NSRange(location: min(location, content.length), length: 0))
        guard let fold = model.folds.fold(onLine: line), let end = rects(NSRange(location: fold.hidden.location - 2, length: 1)).last else { return nil }
        return FoldBadge(text: FoldBadge.text(for: fold), font: CodeEditor.font).rect(after: end.maxX, line: end).insetBy(dx: -3, dy: -2).contains(point)
            ? fold.opening : nil
    }

    func restyle(_ ranges: [NSRange]) {
        guard let textStorage else { return }
        EditorStyler.restyle(textStorage, ranges)
        container?.gutter.needsDisplay = true
    }

    @objc func restyleAll() {
        guard let textStorage else { return }
        restyle([NSRange(location: 0, length: textStorage.length)])
    }

    // MARK: Typing

    override func insertText(_ string: Any, replacementRange: NSRange) {
        // Several characters at once are pasted or already worked out.
        guard let typed = string as? String, typed.count == 1, !hasMarkedText(), let storage = textStorage else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        let range = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
        if Preferences.closesPairs, let edit = JSONTyping.typing(typed, in: storage.mutableString, at: range) {
            type(edit)
        } else {
            super.insertText(string, replacementRange: replacementRange)
        }
        model?.suggest(isTyping: true)
    }

    func type(_ edit: TypedEdit) {
        if edit.text.utf16.count > 4 {
            // A suggestion is a step of its own for Undo, and typing isn't.
            replace(edit.range, with: edit.text, name: String(localized: "Typing"))
        } else if !edit.text.isEmpty || edit.range.length > 0 {
            super.insertText(edit.text, replacementRange: edit.range)
        }
        setSelectedRange(edit.selection)
    }

    // MARK: Suggestions

    private lazy var panel = model.map { SuggestionPanel(model: $0) }
    private lazy var completion: NSTextField = {
        let label = NSTextField(labelWithString: "")
        label.isHidden = true
        label.setAccessibilityElement(false)
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byClipping
        addSubview(label)
        return label
    }()
    /// What ``completion`` stands in for, which is drawn as part of it.
    private var covered: NSTextRange?
    /// Whether the only suggestion is shown as the rest of what's being typed, rather than in a list.
    private(set) var isCompleting = false

    func suggestionsChanged() {
        hideCompletion()
        guard let model, model.isSuggesting, let suggestions = model.suggestions, let window, window.isKeyWindow, window.firstResponder === self else {
            panel?.hide()
            return
        }
        // Text that was just put in has no place until it's laid out.
        textLayoutManager?.textViewportLayoutController.layoutViewport()
        if let rest = suggestions.completion, showCompletion(rest) {
            panel?.hide()
            return
        }
        // Under where the word starts, so the list stays put while it's typed.
        let start = NSRange(location: model.selectedRange.location - (suggestions.context.typed as NSString).length, length: 0)
        let place = firstRect(forCharacterRange: start.location >= 0 ? start : model.selectedRange, actualRange: nil)
        if place.height > 0 { panel?.show(at: place, in: window) } else { panel?.hide() }
    }

    /// Shows the rest of a word ahead of the insertion point. What follows on the line moves over for it, so
    /// that only works in front of closing marks.
    private func showCompletion(_ rest: String) -> Bool {
        guard let storage = textStorage, let layoutManager = textLayoutManager, let content = layoutManager.textContentManager else { return false }
        let caret = selectedRange().location
        let text = storage.mutableString
        var end = 0
        var contentsEnd = 0
        text.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: caret, length: 0))
        let after = NSRange(location: caret, length: contentsEnd - caret)
        guard after.length <= 12, text.substring(with: after).allSatisfy({ "\"}],: ".contains($0) }),
            let start = content.location(content.documentRange.location, offsetBy: caret), let finish = content.location(start, offsetBy: after.length),
            let covered = NSTextRange(location: start, end: finish), let window
        else { return false }
        let screen = firstRect(forCharacterRange: NSRange(location: caret, length: 0), actualRange: nil)
        let place = convert(window.convertFromScreen(screen), from: nil)
        let label = NSMutableAttributedString(string: rest, attributes: [.font: CodeEditor.font, .foregroundColor: NSColor.tertiaryLabelColor])
        label.append(
            NSAttributedString(string: text.substring(with: after), attributes: [.font: CodeEditor.font, .foregroundColor: NSColor.secondaryLabelColor]))
        // One that would go past the edge goes in the list.
        guard place.minX + label.size().width < bounds.maxX - 8 else { return false }
        completion.attributedStringValue = label
        completion.sizeToFit()
        // A label has a little space before its text.
        completion.frame.origin = NSPoint(x: place.minX - 2, y: place.midY - completion.frame.height / 2)
        completion.isHidden = false
        if !covered.isEmpty { layoutManager.addRenderingAttribute(.foregroundColor, value: NSColor.clear, for: covered) }
        self.covered = covered
        isCompleting = true
        return true
    }

    private func hideCompletion() {
        guard isCompleting else { return }
        isCompleting = false
        completion.isHidden = true
        // The text can have changed since, so from everywhere.
        if let layoutManager = textLayoutManager { layoutManager.removeRenderingAttribute(.foregroundColor, for: layoutManager.documentRange) }
        covered = nil
    }

    // MARK: Problems under the pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard !trackingAreas.contains(where: { $0.userInfo?["marks"] != nil }) else { return }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: ["marks": true]))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        followKeys()
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        pointClickable(with: event.modifierFlags, at: event.locationInWindow)
        popover.point(at: clickable == nil ? marks(at: convert(event.locationInWindow, from: nil)) : nil)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        popover.point(at: nil)
        stopFollowingKeys()
    }

    // MARK: What ⌘ makes clickable

    /// What's under the pointer while ⌘ is down.
    private var clickable: Clickable?
    private var highlight: ClickableHighlight?
    /// Tells when ⌘ goes down and up, because only the view with the keyboard is told that otherwise.
    private var keyMonitor: Any?

    private func followKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated {
                if let self, let window = self.window { self.pointClickable(with: event.modifierFlags, at: window.mouseLocationOutsideOfEventStream) }
            }
            return event
        }
        NotificationCenter.default.addObserver(self, selector: #selector(clearClickable), name: NSWindow.didResignKeyNotification, object: window)
    }

    private func stopFollowingKeys() {
        clearClickable()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
    }

    /// Highlights what a click would follow, all of it, so it's clear what that is.
    private func pointClickable(with flags: NSEvent.ModifierFlags, at point: NSPoint) {
        guard flags.intersection([.command, .shift, .option, .control]) == .command, window != nil, !isHiddenOrHasHiddenAncestor else {
            clearClickable()
            return
        }
        let new = clickable(at: convert(point, from: nil))
        guard new != clickable else {
            if new != nil { NSCursor.pointingHand.set() }
            return
        }
        clearClickable()
        guard let new else { return }
        highlight(new)
        popover.point(at: nil)
        NSCursor.pointingHand.set()
    }

    private func highlight(_ new: Clickable) {
        guard let layoutManager = textLayoutManager, let range = textRange(new.range) else { return }
        clickable = new
        let highlight = ClickableHighlight(rects: rects(new.range))
        // Behind the text, which is drawn in views of its own.
        addSubview(highlight, positioned: .below, relativeTo: nil)
        self.highlight = highlight
        for attribute in [NSAttributedString.Key.foregroundColor, .underlineColor] {
            layoutManager.addRenderingAttribute(attribute, value: NSColor.alternateSelectedControlTextColor, for: range)
        }
    }

    @objc private func clearClickable() {
        guard let old = clickable else { return }
        clickable = nil
        highlight?.removeFromSuperview()
        highlight = nil
        if let layoutManager = textLayoutManager, let range = textRange(old.range) {
            for attribute in [NSAttributedString.Key.foregroundColor, .underlineColor] { layoutManager.removeRenderingAttribute(attribute, for: range) }
        }
        NSCursor.iBeam.set()
    }

    /// What was highlighted may be somewhere else now.
    func textChangedUnderPointer() { if clickable != nil { Task { clearClickable() } } }

    private func clickable(at point: NSPoint) -> Clickable? {
        guard let source = model?.source else { return nil }
        let found = LinkFinder.clickable(in: content, at: characterIndexForInsertion(at: point), isReference: source.isReference)
        // The nearest text can be beside the pointer rather than under it.
        return found.flatMap { found in rects(found.range).contains { $0.insetBy(dx: -2, dy: 0).contains(point) } ? found : nil }
    }

    private func textRange(_ range: NSRange) -> NSTextRange? {
        guard let content = textLayoutManager?.textContentManager, NSMaxRange(range) <= self.content.length,
            let start = content.location(content.documentRange.location, offsetBy: range.location),
            let end = content.location(start, offsetBy: range.length)
        else { return nil }
        return NSTextRange(location: start, end: end)
    }

    private func open(_ clickable: Clickable) {
        clearClickable()
        switch clickable.destination {
        case .definition: model?.source?.follow(clickable.range.location)
        case .link(let url): Platform.open(url)
        }
    }

    private func marks(at point: NSPoint) -> MarkPopover.Target? {
        guard let model, !model.marks.isEmpty, !isHiddenOrHasHiddenAncestor else { return nil }
        let text = string as NSString
        let location = characterIndexForInsertion(at: NSPoint(x: max(point.x, gutterWidth), y: point.y))
        guard point.x < gutterWidth else {
            return model.marks(at: point, near: location, slop: CGSize(width: 2, height: 2), rects: rects)
        }
        return model.marks(onLine: text.lineRange(for: NSRange(location: min(location, text.length), length: 0)), rects: rects)
    }

    /// Where text is, line by line.
    private func rects(_ range: NSRange) -> [CGRect] {
        guard let layoutManager = textLayoutManager, let content = layoutManager.textContentManager,
            let start = content.location(content.documentRange.location, offsetBy: min(range.location, (string as NSString).length))
        else { return [] }
        let end = content.location(start, offsetBy: range.length) ?? content.documentRange.endLocation
        guard let textRange = NSTextRange(location: start, end: end) else { return [] }
        var rects: [CGRect] = []
        let origin = textContainerOrigin
        layoutManager.enumerateTextSegments(in: textRange, type: .standard) { _, frame, _, _ in
            rects.append(CGRect(origin: frame.origin, size: CGSize(width: max(frame.width, 6), height: frame.height)).offsetBy(dx: origin.x, dy: origin.y))
            return true
        }
        return rects
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            popover.close()
            model?.dismissSuggestions()
            stopFollowingKeys()
        }
    }

    /// ⌘-click opens a link, or goes to what a reference leads to, like in other editors.
    override func mouseDown(with event: NSEvent) {
        popover.close()
        model?.dismissSuggestions()
        if let fold = fold(at: convert(event.locationInWindow, from: nil)) {
            model?.toggleFold(at: fold)
            return
        }
        if event.modifierFlags.contains(.command), let clickable = clickable(at: convert(event.locationInWindow, from: nil)) {
            open(clickable)
        } else {
            super.mouseDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        guard let menu else { return nil }
        guard let clickable = clickable(at: convert(event.locationInWindow, from: nil)) else { return menu }
        let title = clickable.destination == .definition ? String(localized: "Go to Definition") : String(localized: "Open Link")
        let item = NSMenuItem(title: title, action: #selector(openClickable), keyEquivalent: "")
        item.target = self
        item.representedObject = clickable
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
        return menu
    }

    @objc private func openClickable(_ item: NSMenuItem) { if let clickable = item.representedObject as? Clickable { open(clickable) } }

    func startFind() {
        window?.makeFirstResponder(self)
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        performTextFinderAction(item)
    }

    override func becomeFirstResponder() -> Bool {
        model?.isFocused = true
        container?.gutter.needsDisplay = true
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        model?.isFocused = false
        model?.dismissSuggestions()
        container?.gutter.needsDisplay = true
        return super.resignFirstResponder()
    }
}

/// The background of what's clickable while ⌘ is down. The text over it turns white.
private final class ClickableHighlight: NSView {
    private let parts: [CGRect]

    init(rects: [CGRect]) {
        let area = rects.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -3, dy: -1)
        parts = rects.map { $0.insetBy(dx: -2, dy: 0).offsetBy(dx: -area.minX, dy: -area.minY) }
        super.init(frame: area)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.setFill()
        for part in parts { NSBezierPath(roundedRect: part, xRadius: 4, yRadius: 4).fill() }
    }
}
#endif
