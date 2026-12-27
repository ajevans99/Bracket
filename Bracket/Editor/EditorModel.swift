import BracketCore
import Foundation
import Observation

/// A place the editor marks, with what's wrong there.
struct EditorMark: Equatable {
    /// In UTF-16 units, moved along as text before it changes.
    var range: NSRange
    var severity: Issue.Severity
    var message: String
    /// What's wrong by a schema's rules, to find fixes for it when they're wanted.
    var problem: Problem?
    /// How to fix a mistake in the JSON itself.
    var fix: Fix?
}

/// What an editor asks of whatever its text belongs to.
struct EditorSource {
    enum Schema {
        case document(SchemaDocument)
        /// The one for schemas.
        case standard
    }

    /// What suggestions come from.
    var schema: () -> Schema?
    /// What would fix a problem, with the text as it is now.
    var fixes: (Problem) -> [Fix]
    var apply: (Fix) -> Void
    /// Whether there's a reference to another part of a schema at a place.
    var isReference: (Int) -> Bool = { _ in false }
    /// Goes to what the reference at a place leads to.
    var follow: (Int) -> Void = { _ in }
}

/// How an editor gets to a place.
enum Arrival {
    /// Right away.
    case jump
    /// From another place in the text that's showing.
    case scroll
    /// While the editor itself is still coming into view.
    case enter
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
    func show(_ range: NSRange, selects: Bool, takesFocus: Bool, arrival: Arrival)
    /// Styles the paragraphs with `ranges` in them again.
    func restyle(_ ranges: [NSRange])
    func restyleAll()
    func startFind()
    /// Makes a change that came from a key or a suggestion.
    func type(_ edit: TypedEdit)
    /// ``EditorModel/suggestions`` changed.
    func suggestionsChanged()
    /// The text itself, which isn't copied.
    var content: NSString { get }
    /// Lays out lines again whose visibility changed, or which show that they're folded.
    func foldsChanged(_ ranges: [NSRange])
    /// The character at a height below the editor's bars, or `nil` if nothing's laid out.
    func location(below distance: CGFloat) -> Int?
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
    @ObservationIgnored private var pendingShow: (range: NSRange, selects: Bool, arrival: Arrival)?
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
    /// The last tree there was, and how much of the text is still the same as in it. It lasts while something
    /// is typed.
    @ObservationIgnored private var lastStructure: (tree: JSONTree, unchanged: Int)?
    @ObservationIgnored private(set) var folds = Folds() {
        didSet {
            #if os(macOS)
            foldStore.value = folds
            #endif
        }
    }
    #if os(macOS)
    @ObservationIgnored let foldStore = FoldStore()
    #endif
    /// The lines that stay at the top.
    private(set) var pinned: [PinnedRow] = []
    /// How much room the line numbers and folding controls have.
    var gutterWidth: CGFloat = 0
    /// How many characters each level is indented by.
    @ObservationIgnored private(set) var indentWidth = 2
    @ObservationIgnored private(set) var length: Int
    @ObservationIgnored private(set) var selectedRange = NSRange(location: 0, length: 0)
    /// The insertion point, for the status bar.
    private(set) var line = 1
    private(set) var column = 1
    var isFocused = false
    @ObservationIgnored var source: EditorSource?
    /// What could go at the insertion point.
    private(set) var suggestions: Suggestions?
    /// Whether they're about something that's being typed, or were asked for. Otherwise they only show
    /// where they're out of the way.
    private(set) var isSuggesting = false
    /// The suggestion that Return takes.
    private(set) var chosenSuggestion = 0
    @ObservationIgnored private var finding: Task<Void, Never>?
    /// The text's length and the insertion point that ``suggestions`` are for.
    @ObservationIgnored private var suggested: (length: Int, location: Int)?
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
        (marks, notes, pair, structure, lastStructure) = ([], [], [], nil, nil)
        (folds, pinned) = (Folds(), [])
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
    func show(_ range: NSRange, selects: Bool = true, arrival: Arrival = .jump) {
        let location = min(range.location, length)
        let range = NSRange(location: location, length: min(range.length, length - location))
        reveal(range)
        selectedRange = selects ? range : NSRange(location: location, length: 0)
        if let view { view.show(range, selects: selects, takesFocus: true, arrival: arrival) } else { pendingShow = (range, selects, arrival) }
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
        if let tree { lastStructure = (tree, length) }
        updatePair()
        updatePinned()
    }

    // MARK: Folding

    private func line(at location: Int) -> NSRange {
        let line = lines.line(at: location)
        let start = lines.starts[line - 1]
        return NSRange(location: start, length: (line < lines.count ? lines.starts[line] : length) - start)
    }

    /// The bracket that the line at `location` leaves open, if there is one.
    private func opening(onLineAt location: Int) -> Int? {
        guard let view else { return nil }
        let line = line(at: location)
        return Folding.opening(inLine: view.content.substring(with: line) as NSString).map { line.location + $0 }
    }

    /// Whether the line at `location` starts something that can be folded, and whether it is.
    func foldState(at location: Int) -> (canFold: Bool, isFolded: Bool) {
        if folds.fold(onLine: line(at: location)) != nil { return (true, true) }
        return (opening(onLineAt: location) != nil, false)
    }

    /// Folds what the line at `location` starts, or opens it again.
    func toggleFold(at location: Int) {
        guard let view else { return }
        if let fold = folds.fold(onLine: line(at: location)) {
            change(fold) { $0.remove(fold) }
        } else if let opening = opening(onLineAt: location), let fold = Folding.fold(in: view.content, at: opening) {
            change(fold) { $0.insert(fold) }
        } else {
            Platform.beep()
        }
    }

    private func change(_ fold: Fold, _ change: (inout Folds) -> Void) {
        change(&folds)
        if NSLocationInRange(selectedRange.location, fold.hidden), folds.hiding(selectedRange.location) != nil { moveCaret(to: fold.opening + 1) }
        view?.foldsChanged([NSUnionRange(line(at: fold.opening), fold.hidden)])
        updatePinned()
    }

    /// Folds the innermost object or array around the insertion point that isn't, or opens the one it's at.
    func setFolded(_ isFolded: Bool) {
        guard let view else { return }
        guard isFolded else {
            if folds.fold(onLine: line(at: selectedRange.location)) != nil { toggleFold(at: selectedRange.location) } else { Platform.beep() }
            return
        }
        if foldState(at: selectedRange.location) == (true, false) {
            toggleFold(at: selectedRange.location)
            return
        }
        // The nearest line above that's indented less is the one that opens what this line is in.
        let content = view.content
        func indent(_ line: NSRange) -> Int? {
            var index = line.location
            while index < NSMaxRange(line), [0x20, 0x09].contains(content.character(at: index)) { index += 1 }
            return index < NSMaxRange(line) && content.character(at: index) != 0x0A ? index - line.location : nil
        }
        var number = lines.line(at: selectedRange.location)
        let own = indent(line(at: selectedRange.location)) ?? Int.max
        while number > 1 {
            number -= 1
            let start = lines.starts[number - 1]
            if let level = indent(line(at: start)), level < own, foldState(at: start) == (true, false) {
                toggleFold(at: start)
                return
            }
        }
        Platform.beep()
    }

    func foldAll() {
        guard let view else { return }
        let all = Folding.all(in: view.content)
        guard !all.isEmpty else { return Platform.beep() }
        folds = Folds(all)
        if let hidden = folds.hiding(selectedRange.location) { moveCaret(to: hidden.location - 1) }
        view.foldsChanged([NSRange(location: 0, length: length)])
        updatePinned()
    }

    func unfoldAll() {
        guard !folds.isEmpty else { return }
        folds = Folds()
        view?.foldsChanged([NSRange(location: 0, length: length)])
        updatePinned()
    }

    /// Opens what hides a place that's about to be shown.
    private func reveal(_ range: NSRange) {
        guard !folds.isEmpty else { return }
        let hidden = folds.hiding(range.location) ?? folds.hiding(max(NSMaxRange(range) - 1, 0))
        guard folds.reveal(range) else { return }
        if let hidden { view?.foldsChanged([NSUnionRange(line(at: max(hidden.location - 1, 0)), hidden)]) }
        updatePinned()
    }

    private func moveCaret(to location: Int) {
        let place = NSRange(location: location, length: 0)
        view?.type(TypedEdit(range: place, text: "", selection: place))
    }

    // MARK: Pinned lines

    /// Finds the keys that lead to what's at the top. Call when the text scrolls or is laid out.
    func updatePinned() {
        var rows: [PinnedRow] = []
        if Appearance.shared.shows(.pinned), let view, let (tree, unchanged) = lastStructure, length > 0 {
            let height = EditorGutter.lineHeight(CodeEditor.font)
            // Each covers a line, and what's under that one can be inside of more.
            while rows.count < PinnedLines.limit, let location = view.location(below: CGFloat(rows.count) * height + 1) {
                let over = pinnedLines(over: location, in: tree, unchanged)
                guard over.count > rows.count else { break }
                rows = over.count > PinnedLines.limit ? over.suffix(PinnedLines.limit) : Array(over.prefix(rows.count + 1))
            }
        }
        if rows != pinned { pinned = rows }
    }

    /// How much of the top is covered when the line at `location` is there.
    func pinnedHeight(over location: Int) -> CGFloat {
        guard Appearance.shared.shows(.pinned), let (tree, unchanged) = lastStructure else { return 0 }
        return CGFloat(min(pinnedLines(over: location, in: tree, unchanged).count, PinnedLines.limit)) * EditorGutter.lineHeight(CodeEditor.font) + 2
    }

    private func pinnedLines(over location: Int, in tree: JSONTree, _ unchanged: Int) -> [PinnedRow] {
        guard let view else { return [] }
        // Past an edit, the tree is about other text. What the edit is inside of is the nearest there is.
        let start = min(line(at: min(location, length)).location, unchanged)
        return tree.pinnedLines(over: tree.source.byteOffset(ofUTF16: start)).map { pinned in
            let range = line(at: tree.source.utf16Offset(ofByte: pinned.offset))
            let text = view.content.substring(with: NSRange(location: range.location, length: min(range.length, 300)))
            return PinnedRow(
                id: range.location, line: lines.line(at: range.location), text: text.trimmingCharacters(in: .newlines),
                position: pinned.positions.isEmpty
                    ? nil : pinned.positions.map { String(localized: "\($0.index.formatted()) of \($0.count.formatted())") }.joined(separator: ", "))
        }.reduce(into: []) { rows, row in
            // Two keys can be on one line. Where in the inner one is what's interesting.
            if rows.last?.id == row.id { rows[rows.count - 1].position = row.position ?? rows[rows.count - 1].position } else { rows.append(row) }
        }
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
        guard let (range, selects, arrival) = pendingShow else { return }
        pendingShow = nil
        // Not while it's being laid out.
        Task { view?.show(range, selects: selects, takesFocus: false, arrival: arrival) }
    }

    func detach(_ view: some EditorTextView) {
        guard self.view === view else { return }
        storedText = view.editorText
        self.view = nil
        dismissSuggestions()
    }

    // MARK: Fixes

    func fixes(for mark: EditorMark) -> [Fix] {
        if let fix = mark.fix { return [fix] }
        return mark.problem.flatMap { source?.fixes($0) } ?? []
    }

    // MARK: Suggestions

    /// Finds what could go at the insertion point.
    ///
    /// - Parameter isTyping: Whether someone is typing there or asked, rather than only having moved there.
    func suggest(isTyping: Bool, isRequested: Bool = false) {
        guard isRequested || Preferences.suggestsWhileTyping, let schema = source?.schema(), selectedRange.length == 0, length <= Limits.suggestions else {
            dismissSuggestions()
            return
        }
        let (text, location) = (text, selectedRange.location)
        suggested = (length, location)
        finding?.cancel()
        finding = Task {
            let found = await Self.find(text, location, schema)
            guard !Task.isCancelled, selectedRange == NSRange(location: location, length: 0) else { return }
            let context = found?.context
            // A list doesn't open for an empty line. In quotation marks, or after a colon, something is expected.
            let isExpected = context.map { $0.isInQuotes || !$0.typed.isEmpty || $0.role == .value && !$0.path.isRoot } ?? false
            setSuggestions(found, isSuggesting: isRequested || isTyping && isExpected)
        }
    }

    @concurrent
    private static func find(_ text: String, _ location: Int, _ schema: EditorSource.Schema) async -> Suggestions? { suggestions(text, location, schema).found }

    nonisolated private static func suggestions(_ text: String, _ location: Int, _ schema: EditorSource.Schema) -> (found: Suggestions?, source: SourceText) {
        let source = SourceText(text)
        let document: SchemaDocument? =
            switch schema {
            case .document(let document): document
            case .standard: StandardSchema.document
            }
        return (document?.suggestions(in: source, at: source.byteOffset(ofUTF16: location)), source)
    }

    private func setSuggestions(_ new: Suggestions?, isSuggesting: Bool) {
        let isSuggesting = isSuggesting && new != nil
        guard new != suggestions || isSuggesting != self.isSuggesting else { return }
        suggestions = new
        self.isSuggesting = isSuggesting
        chosenSuggestion = 0
        view?.suggestionsChanged()
    }

    func dismissSuggestions() {
        finding?.cancel()
        suggested = nil
        setSuggestions(nil, isSuggesting: false)
    }

    func moveSuggestion(by step: Int) {
        guard let count = suggestions?.items.count, count > 0 else { return }
        chosenSuggestion = min(max(chosenSuggestion + step, 0), count - 1)
        view?.suggestionsChanged()
    }

    /// Puts a suggestion in the text, or the one that's chosen.
    func takeSuggestion(_ suggestion: Suggestion? = nil) {
        guard let suggestions, let view, let schema = source?.schema() else { return }
        let wanted = suggestion ?? suggestions.items[min(chosenSuggestion, suggestions.items.count - 1)]
        // From the text as it is now, because the list can be a moment behind it.
        let (found, source) = Self.suggestions(text, selectedRange.location, schema)
        guard let found, let item = found.items.first(where: { $0.literal == wanted.literal }) else {
            dismissSuggestions()
            Platform.beep()
            return
        }
        dismissSuggestions()
        view.type(found.edit(for: item, in: source))
        // A key's value may have suggestions of its own.
        if item.role == .key { suggest(isTyping: true) }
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
        if let (tree, unchanged) = lastStructure { lastStructure = (tree, min(unchanged, range.location)) }
        if folds.update(edited: range, delta: delta) {
            // Not while TextKit is processing the edit.
            Task { view?.foldsChanged([NSRange(location: 0, length: self.length)]) }
        }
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
        let old = selectedRange
        selectedRange = range
        if let hidden = folds.hiding(range.location), range.length == 0 || NSMaxRange(range) <= NSMaxRange(hidden) {
            // An arrow key passes what's folded, and anything else that leads there opens it.
            let isLeavingStart = old == NSRange(location: hidden.location - 1, length: 0) && range == NSRange(location: hidden.location, length: 0)
            let isLeavingEnd = old == NSRange(location: NSMaxRange(hidden), length: 0) && range == NSRange(location: NSMaxRange(hidden) - 1, length: 0)
            if isLeavingStart || isLeavingEnd {
                moveCaret(to: isLeavingStart ? NSMaxRange(hidden) : hidden.location - 1)
                return
            }
            reveal(range)
        }
        let location = min(range.location, text.length)
        let line = lines.line(at: location)
        let start = lines.starts[line - 1]
        // Counting characters in a very long line isn't worth it.
        let distance = location - start
        let column = distance > 10_000 ? distance + 1 : text.substring(with: NSRange(location: start, length: distance)).count + 1
        if self.line != line { self.line = line }
        if self.column != column { self.column = column }
        updatePair()
        if let suggested, suggested.length == self.length, suggested.location != range.location {
            dismissSuggestions()
        }
        #if !os(macOS)
        // There they're in a bar that's out of the way.
        if isFocused, range.length == 0 { suggest(isTyping: false) }
        #endif
        onSelectionChange?()
    }
}
