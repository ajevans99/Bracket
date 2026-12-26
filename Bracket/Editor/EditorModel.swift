import BracketCore
import Foundation
import Observation

/// A place the editor marks, with what's wrong there.
struct EditorMark: Equatable {
    /// In UTF-16 units, moved along as text before it changes.
    var range: NSRange
    var severity: Issue.Severity
    var message: String
}

/// The text view behind a ``CodeEditor``, on either platform.
protocol EditorTextView: AnyObject {
    var editorText: String { get }
    func load(_ text: String)
    /// Replaces text as one change that Undo reverts.
    func replace(_ range: NSRange, with text: String, name: String)
    /// Scrolls to text and draws attention to it.
    ///
    /// - Parameter selects: Whether to select it, or only put the insertion point at its start.
    func show(_ range: NSRange, selects: Bool, takesFocus: Bool)
    func marksChanged(from old: [EditorMark])
    func startFind()
    #if !os(macOS)
    /// Whether an input method is composing text.
    var isComposing: Bool { get }
    /// Puts text back for Undo or Redo.
    func revert(_ range: NSRange, to text: String)
    #endif
}

/// A document's text while it's edited, and what the rest of the window asks of its editor.
///
/// The text view owns the text, because copying a large document on every keystroke would be slow.
/// Without a view, such as while an iPad window changes size class, the text is kept here.
@Observable
final class EditorModel {
    @ObservationIgnored private weak var view: (any EditorTextView)?
    @ObservationIgnored private var storedText: String
    @ObservationIgnored private var pendingShow: (range: NSRange, selects: Bool)?
    /// Where each line starts, for line numbers and the insertion point's position.
    @ObservationIgnored private(set) var lines: LineIndex
    @ObservationIgnored private(set) var marks: [EditorMark] = []
    @ObservationIgnored private(set) var length: Int
    @ObservationIgnored private(set) var selectedRange = NSRange(location: 0, length: 0)
    /// The insertion point, for the status bar.
    private(set) var line = 1
    private(set) var column = 1
    var isFocused = false
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onSelectionChange: (() -> Void)?
    #if !os(macOS)
    @ObservationIgnored let history = EditHistory()
    #endif

    init(text: String) {
        storedText = text
        length = text.utf16.count
        lines = LineIndex(text as NSString)
        #if !os(macOS)
        history.reset(text)
        history.revert = { [weak self] range, text in
            guard let self else { return }
            if let view { view.revert(range, to: text) } else { replaceStoredText(range, with: text) }
        }
        #endif
    }

    /// Call when the text is saved, so that the next change marks the document as changed.
    func didSave() {
        #if !os(macOS)
        history.endStep()
        #endif
    }

    var text: String { view?.editorText ?? storedText }

    /// Replaces the text without an edit to undo, for a file that changed on disk.
    func load(_ text: String) {
        length = text.utf16.count
        lines.reset(text as NSString)
        marks = []
        selectedRange = NSRange(location: 0, length: 0)
        #if !os(macOS)
        history.reset(text)
        #endif
        if let view { view.load(text) } else { storedText = text }
    }

    func replace(_ range: NSRange, with text: String, name: String) {
        if let view {
            view.replace(range, with: text, name: name)
        } else {
            replaceStoredText(range, with: text)
        }
    }

    private func replaceStoredText(_ range: NSRange, with text: String) {
        storedText = (storedText as NSString).replacingCharacters(in: range, with: text)
        let length = text.utf16.count
        edited(storedText as NSString, range: NSRange(location: range.location, length: length), delta: length - range.length)
    }

    /// - Parameter selects: Whether to select it. Typing replaces what's selected, so don't for more
    ///   than someone would mean to replace.
    func show(_ range: NSRange, selects: Bool = true) {
        let location = min(range.location, length)
        let range = NSRange(location: location, length: min(range.length, length - location))
        selectedRange = selects ? range : NSRange(location: location, length: 0)
        if let view { view.show(range, selects: selects, takesFocus: true) } else { pendingShow = (range, selects) }
    }

    func setMarks(_ marks: [EditorMark]) {
        guard marks != self.marks else { return }
        let old = self.marks
        self.marks = marks
        view?.marksChanged(from: old)
    }

    func startFind() { view?.startFind() }

    // MARK: From the text view

    func attach(_ view: some EditorTextView) {
        self.view = view
        view.load(storedText)
        storedText = ""
        if let pendingShow {
            self.pendingShow = nil
            // Once the view has a size to scroll in.
            Task { view.show(pendingShow.range, selects: pendingShow.selects, takesFocus: false) }
        }
    }

    func detach(_ view: some EditorTextView) {
        guard self.view === view else { return }
        storedText = view.editorText
        self.view = nil
    }

    /// The text changed: `range` is what's new, and `delta` is how much longer the text is.
    func edited(_ text: NSString, range: NSRange, delta: Int) {
        #if !os(macOS)
        history.record(text, range: range, delta: delta, isComposing: view?.isComposing ?? false)
        #endif
        length = text.length
        lines.update(text, edited: range, delta: delta)
        let oldEnd = NSMaxRange(range) - delta
        // Marks move with the text until it's checked again. An edited one is out of date.
        marks = marks.compactMap { mark in
            if NSMaxRange(mark.range) <= range.location { return mark }
            guard mark.range.location >= oldEnd else { return nil }
            var mark = mark
            mark.range.location += delta
            return mark
        }
        // From here rather than the text view's delegate, which AppKit doesn't tell about Undo.
        onChange?()
    }

    func selectionChanged(to range: NSRange, in text: NSString) {
        selectedRange = range
        let location = min(range.location, text.length)
        let line = lines.line(at: location)
        let start = lines.starts[line - 1]
        // Counting characters in a very long line isn't worth it.
        let distance = location - start
        let column = distance > 10_000 ? distance + 1 : text.substring(with: NSRange(location: start, length: distance)).count + 1
        if self.line != line { self.line = line }
        if self.column != column { self.column = column }
        onSelectionChange?()
    }
}

/// What a new line starts with.
enum EditorIndent {
    /// What to insert for Return at `range`, and how far back from its end the insertion point goes.
    static func newline(in text: NSString, at range: NSRange, unit: String) -> (text: String, back: Int) {
        let line = text.lineRange(for: NSRange(location: range.location, length: 0))
        func isSpace(_ index: Int) -> Bool { [0x20, 0x09].contains(text.character(at: index)) }
        var end = line.location
        while end < range.location, isSpace(end) { end += 1 }
        let indent = text.substring(with: NSRange(location: line.location, length: end - line.location))
        var before = range.location - 1
        while before >= line.location, isSpace(before) { before -= 1 }
        guard before >= line.location, [0x7B, 0x5B].contains(text.character(at: before)) else { return ("\n" + indent, 0) }
        var after = NSMaxRange(range)
        while after < text.length, isSpace(after) { after += 1 }
        // A closing bracket's code is two past its opening one's.
        let closes = after < text.length && text.character(at: after) == text.character(at: before) + 2
        // Between brackets, the closing one gets a line of its own.
        return closes ? ("\n" + indent + unit + "\n" + indent, indent.utf16.count + 1) : ("\n" + indent + unit, 0)
    }
}
