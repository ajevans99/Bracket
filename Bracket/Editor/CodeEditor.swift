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
            // Room for the line numbers is made in `layout`, because TextKit is still processing the edit.
            textView?.container?.needsLayout = true
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                let range = textView.selectedRange()
                let (text, back) = EditorIndent.newline(in: textView.string as NSString, at: range, unit: Preferences.indent.text)
                textView.insertText(text, replacementRange: range)
                if back > 0 { textView.setSelectedRange(NSRange(location: textView.selectedRange().location - back, length: 0)) }
                return true
            case #selector(NSResponder.insertTab(_:)):
                textView.insertText(Preferences.indent.text, replacementRange: textView.selectedRange())
                return true
            default: return false
            }
        }
    }
}

/// The text view in its scroll view. The line numbers scroll with the text, so they pass under the
/// toolbar the same way. The background is the window's (``ContentBackground``).
final class EditorContainer: NSView {
    let textView: EditorNSTextView
    let gutter: GutterView
    private let scrollView = NSScrollView()
    private let model: EditorModel

    init(model: EditorModel, coordinator: CodeEditor.Coordinator) {
        self.model = model
        textView = EditorNSTextView(frame: .zero)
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
        }
        scrolled()
    }

    /// Keeps the numbers beside the lines on screen.
    @objc private func scrolled() {
        let visible = scrollView.contentView.documentVisibleRect
        let frame = NSRect(x: 0, y: visible.minY, width: textView.gutterWidth, height: visible.height)
        if gutter.frame.origin != frame.origin { textView.popover.close() }
        gutter.frame = frame
        gutter.needsDisplay = true
    }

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
        EditorGutter(model: model, textFont: CodeEditor.font, bounds: bounds, offset: offset).draw(layoutManager)
    }

    /// A click selects the line, like other editors.
    override func mouseDown(with event: NSEvent) {
        guard let textView else { return }
        let point = textView.convert(event.locationInWindow, from: nil)
        let location = textView.characterIndexForInsertion(at: NSPoint(x: 0, y: point.y))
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
    private(set) lazy var popover = MarkPopover(view: self)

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

    func show(_ range: NSRange, selects: Bool, takesFocus: Bool) {
        setSelectedRange(selects ? range : NSRange(location: range.location, length: 0))
        scrollToSelection()
        if takesFocus, !isHiddenOrHasHiddenAncestor { window?.makeFirstResponder(self) }
        // Text that hasn't been laid out has an estimated height, so the first scroll can land
        // beside it. Once it's on screen its place is known.
        Task {
            scrollToSelection()
            if range.length > 0, range.length < 2_000 { showFindIndicator(for: range) }
        }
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

    func restyle(_ ranges: [NSRange]) {
        guard let textStorage else { return }
        EditorStyler.restyle(textStorage, ranges)
        container?.gutter.needsDisplay = true
    }

    @objc func restyleAll() {
        guard let textStorage else { return }
        restyle([NSRange(location: 0, length: textStorage.length)])
    }

    // MARK: Problems under the pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard !trackingAreas.contains(where: { $0.userInfo?["marks"] != nil }) else { return }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: ["marks": true]))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        popover.point(at: marks(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        popover.point(at: nil)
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
        if window == nil { popover.close() }
    }

    /// ⌘-click opens a link, like in other editors.
    override func mouseDown(with event: NSEvent) {
        popover.close()
        if event.modifierFlags.contains(.command), let url = link(at: event) {
            Platform.open(url)
        } else {
            super.mouseDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        guard let menu, let url = link(at: event) else { return menu }
        let item = NSMenuItem(title: String(localized: "Open Link"), action: #selector(openLink), keyEquivalent: "")
        item.target = self
        item.representedObject = url
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
        return menu
    }

    @objc private func openLink(_ item: NSMenuItem) { if let url = item.representedObject as? URL { Platform.open(url) } }

    private func link(at event: NSEvent) -> URL? {
        LinkFinder.link(in: string as NSString, at: characterIndexForInsertion(at: convert(event.locationInWindow, from: nil)))
    }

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
        container?.gutter.needsDisplay = true
        return super.resignFirstResponder()
    }
}
#endif
