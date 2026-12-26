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

/// What the schema says about a value in the editor.
nonisolated struct EditorNote: Equatable, Sendable {
    /// Where the value's key starts, or the value itself if it has none. In UTF-16 units, and moved
    /// along as text before it changes.
    var location: Int
    var notes: ValueNotes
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
    /// Styles the paragraphs with `ranges` in them again.
    func restyle(_ ranges: [NSRange])
    func restyleAll()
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
    /// In order.
    @ObservationIgnored private(set) var notes: [EditorNote] = []
    @ObservationIgnored private(set) var matcher = HighlightMatcher()
    /// The brackets around the insertion point.
    @ObservationIgnored private(set) var pair: [Int] = []
    /// The text as a tree, unless it has changed since it was read.
    @ObservationIgnored private var structure: JSONTree?
    /// How many characters each level is indented by.
    @ObservationIgnored private(set) var indentWidth = 2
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
        indentWidth = Self.indentWidth(of: text as NSString)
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
        indentWidth = Self.indentWidth(of: text as NSString)
        (marks, notes, pair, structure) = ([], [], [], nil)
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
        view?.restyle((old + marks).map(\.range))
    }

    func setNotes(_ notes: [EditorNote]) {
        guard notes != self.notes else { return }
        // Most stay where they were, so only what's between the ends that match is different.
        let old = self.notes
        let start = zip(old, notes).prefix { $0 == $1 }.count
        let end = zip(old.dropFirst(start).reversed(), notes.dropFirst(start).reversed()).prefix { $0 == $1 }.count
        self.notes = notes
        let changed = old[start..<(old.count - end)] + notes[start..<(notes.count - end)]
        if changed.count > 400 { view?.restyleAll() } else { view?.restyle(changed.map { NSRange(location: $0.location, length: 0) }) }
    }

    func setMatcher(_ matcher: HighlightMatcher) {
        guard matcher != self.matcher else { return }
        self.matcher = matcher
        view?.restyleAll()
    }

    /// Call when the text has been read, to show which brackets go together.
    func setStructure(_ tree: JSONTree?) {
        structure = tree
        updatePair()
    }

    private func updatePair() {
        guard let structure else { return }
        let source = structure.source
        var node = structure.node(containing: source.byteOffset(ofUTF16: selectedRange.location))
        if !structure.kind(node).isContainer { node = structure.parent(node) ?? node }
        let range = structure.range(node)
        let new = structure.kind(node).isContainer ? [range.lowerBound, range.upperBound - 1].map(source.utf16Offset(ofByte:)) : []
        guard new != pair else { return }
        let old = pair
        pair = new
        // Later, because the insertion point can move while TextKit is processing an edit.
        Task { view?.restyle((old + new).map { NSRange(location: $0, length: 1) }) }
    }

    /// How far the first indented line is indented, which one level of nesting usually is.
    private static func indentWidth(of text: NSString) -> Int {
        var atLineStart = false
        var width = 0
        for index in 0..<min(text.length, 4_096) {
            switch text.character(at: index) {
            case 0x0A: (atLineStart, width) = (true, 0)
            case 0x20 where atLineStart: width += 1
            case 0x09 where atLineStart: return 1
            case 0x0D: continue
            default:
                if atLineStart, width > 0 { return width }
                atLineStart = false
            }
        }
        return 2
    }

    /// The notes in a paragraph.
    func notes(in range: NSRange) -> ArraySlice<EditorNote> {
        func index(_ location: Int) -> Int {
            var (low, high) = (0, notes.count)
            while low < high {
                let middle = (low + high) / 2
                if notes[middle].location < location { low = middle + 1 } else { high = middle }
            }
            return low
        }
        return notes[index(range.location)..<index(NSMaxRange(range))]
    }

    func startFind() { view?.startFind() }

    // MARK: From the text view

    func attach(_ view: some EditorTextView) {
        self.view = view
        view.load(storedText)
        storedText = ""
    }

    /// Shows what was asked for before the view was on screen, with a size to scroll in.
    func viewDidLayOut() {
        guard let (range, selects) = pendingShow else { return }
        pendingShow = nil
        // Not while it's being laid out.
        Task { view?.show(range, selects: selects, takesFocus: false) }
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
        structure = nil
        if range.location < 4_096 { indentWidth = Self.indentWidth(of: text) }
        if delta != 0 || range.length > 0 {
            pair = pair.compactMap { $0 < range.location ? $0 : $0 >= oldEnd ? $0 + delta : nil }
            let first = notes.firstIndex { $0.location >= range.location } ?? notes.count
            let last = notes[first...].firstIndex { $0.location >= oldEnd } ?? notes.count
            if delta != 0 { for index in last..<notes.count { notes[index].location += delta } }
            notes.removeSubrange(first..<last)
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
        updatePair()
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
