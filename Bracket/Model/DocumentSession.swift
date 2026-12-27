import BracketCore
import Foundation
import Observation
import SwiftUI

/// One document window: its text, what's known about it, and what's shown.
///
/// The text lives in the editor while there is one, and here otherwise. Each change is analyzed off
/// the main actor. A newer change cancels an analysis that's still running, so what's shown is
/// always from one version of the text.
@Observable
final class DocumentSession {
    enum Mode: String, CaseIterable {
        case text, tree
        /// For a schema.
        case outline
        /// For other documents.
        case summary
    }

    /// What the window's middle shows, chosen in the sidebar.
    enum Subject: Hashable {
        case document, schema
    }

    /// Why the document is shown as text but not edited as text.
    enum ReaderReason {
        case size, longLine
    }

    enum FileRequest: Identifiable, Hashable {
        case schema, comparison
        /// The folder a file is in, to be able to read what else is there.
        case folder(of: URL)
        var id: Self { self }
    }

    /// What to say about a schema that was looked for and can't be used.
    enum SchemaSuggestion: Equatable {
        /// It can be used if Bracket can read the folder it's in.
        case allowFolder(of: URL)
        /// It's on the web, and wasn't downloaded.
        case download(URL)
        case absent(String)
    }

    struct Notice: Identifiable, Equatable {
        let id = UUID()
        var message: String
    }

    /// Values chosen in the summary, which are all that the tree shows.
    struct ValueFilter: Equatable {
        var search: DocumentSummary.Filter
        /// What they have in common, such as “state” is “closed”.
        var title: String
    }

    private enum Slot { case analysis, search, places, format, notes, schema, memory, summary, unset }

    // MARK: The document

    private(set) var analysis: DocumentAnalysis
    /// Whether ``analysis`` is of the text as it is now, rather than from before the last change.
    private(set) var isCurrent = true
    private(set) var encoding: FileEncoding
    /// What to call JSON that was shared from another app, instead of a file's name.
    @ObservationIgnored private let sharedName: String?
    /// `nil` until the document is saved.
    var fileURL: URL? { didSet { if fileURL != oldValue { fileURLChanged(from: oldValue) } } }
    let editor: EditorModel
    /// Set when the text is only shown.
    private(set) var readerReason: ReaderReason?
    /// Keeps edits made without the editor undoable. The window's own, so saving knows about them.
    @ObservationIgnored weak var undoManager: UndoManager?
    /// Counts changes to the text, to tell whether something slow is about an older version.
    @ObservationIgnored private var revision = 0
    /// Formatting that was asked for before the text was read.
    @ObservationIgnored private var waitingFormat: (() -> Void)?

    // MARK: What's shown

    var mode: Mode { didSet { if mode != oldValue { modeChanged(from: oldValue) } } }
    var subject = Subject.document {
        didSet {
            guard subject != oldValue else { return }
            leaveSchemaText(shownSchema)
            guard subject == .document else { return }
            related = nil
            // The schema may have changed while it was showing.
            updateXRay()
        }
    }
    /// How the attached schema shows: as an outline, or as text to edit.
    var schemaMode = Mode.outline { didSet { if schemaMode != oldValue { schemaModeChanged() } } }
    var showsInspector = false { didSet { if showsInspector != oldValue { rememberSoon() } } }
    /// Whether the inspector is part of the window, rather than over the document for a moment.
    @ObservationIgnored private var keepsInspector = false
    private(set) var showsPalette = false
    /// On iPhone, the sidebar is a sheet.
    var showsNavigator = false
    var showsSettings = false
    var showsDraft = false
    /// Set to save the attached draft as a file.
    var savesDraft = false
    /// Set to ask whether a draft that was edited can be discarded.
    var asksAboutDraft = false
    @ObservationIgnored private var draftReplacement: (() -> Void)?
    private(set) var fileRequest: FileRequest?
    /// What the file panel was opened for, kept after it closes because its result comes later.
    private(set) var lastFileRequest = FileRequest.schema
    var comparison: ComparisonModel?
    private(set) var notice: Notice?
    private(set) var rows: TreeRows? { didSet { shownRows = rows.map(xrayed) } }
    /// The tree's rows, and while the schema shows through them, the keys that could be there.
    private(set) var shownRows: XRayRows?
    private(set) var rowChange: RowChange?
    /// The value the inspector describes.
    private(set) var selection: JSONTree.Node? { didSet { if selection != oldValue { rememberSoon() } } }
    /// Where a value that's being added will be, to select it once it's there.
    @ObservationIgnored private var added: JSONPath?
    /// Bumped to scroll the tree to the selection.
    private(set) var scrollRequests = 0
    /// Set when the user says the document is, or isn't, a schema.
    private(set) var treatsAsSchema: Bool?
    private(set) var outline: SchemaOutlineModel?
    /// `nil` until someone asks for it.
    private(set) var summary: SummaryModel?
    private(set) var filter: ValueFilter?

    /// Whether the tree shows what the schema allows until it's turned off.
    var keepsXRay = false { didSet { if keepsXRay != oldValue { updateXRay() } } }
    /// Whether it does for as long as a key or a button is held.
    var holdsXRay = false { didSet { if holdsXRay != oldValue { updateXRay() } } }
    /// Worked out the first time it's needed.
    @ObservationIgnored private var unsetKeys: UnsetKeys?
    /// Objects that every one of those keys is listed for, however many there are.
    @ObservationIgnored private var fullyListed: Set<JSONTree.Node> = []
    /// Bumped when what the schema says through the tree may be something else.
    private(set) var xrayVersion = 0

    var searchText = "" { didSet { if searchText != oldValue { searchTextChanged() } } }
    /// How many values match the search, or ``filter``.
    private(set) var searchTotal: Int?
    /// Bumped to move the keyboard to the search field.
    private(set) var searchRequests = 0

    // MARK: Problems

    private(set) var attached: AttachedSchema?
    private(set) var suggestion: SchemaSuggestion?
    var isDownloadingSchema = false
    /// The other files that the document is in, when it's a schema.
    let ownFiles = SchemaFiles()
    /// The one of the schema's other files that's showing, if one is.
    var related: AttachedSchema? { didSet { if related !== oldValue { leaveSchemaText(oldValue ?? attached) } } }
    /// Those that were opened, by their paths. They stay, because they may have changes to save.
    @ObservationIgnored private(set) var editors: [String: AttachedSchema] = [:]
    /// Whether someone detached the schema, so none is looked for.
    @ObservationIgnored private var isDetached = false
    /// What the last search for a schema went by, to search again only when that changes.
    @ObservationIgnored private var searched: (document: URL, name: String?)?
    private(set) var issues: [Issue] = []
    /// How many there are, including those not listed.
    private(set) var issueCount = 0
    private(set) var isValidating = false
    /// Whether the document is big enough that validating waits to be asked.
    private(set) var needsValidation = false
    /// Values with issues, and the containers they're in, with the worst for each.
    private(set) var issueNodes: [JSONTree.Node: Issue.Severity] = [:]
    private(set) var selectedIssue: Issue.ID?
    /// What was chosen from the list of unusual values.
    private(set) var selectedOddity: DocumentSummary.Oddity.ID?
    @ObservationIgnored private var report: ValidationReport?
    @ObservationIgnored private var validatesAgain = false

    /// What the schema says about values besides what's wrong. `nil` until that's known.
    private(set) var notes: SchemaNotes? { didSet { notesVersion += 1 } }
    private(set) var notesVersion = 0
    /// Which of the schema's choices the values fit, from when the document was last validated.
    private var choices: AppliedChoices?
    /// Whether ``choices`` is about the document and the schema as they are now.
    @ObservationIgnored private var choicesAreCurrent = false
    /// What's wrong with JSON and other content inside text.
    @ObservationIgnored private var contentProblems: [Problem] = []
    private(set) var matcher = HighlightMatcher()
    /// Set to show the rules for highlighting.
    var showsRules = false

    private(set) var places: [DocumentPlace] = []
    @ObservationIgnored private var slots = TaskSlots<Slot>()
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    /// What the window showed when the document was last open, until it's shown again.
    @ObservationIgnored private var restoredView: DocumentRecord.View?
    /// Whether the file may have been replaced since its bookmark was made.
    @ObservationIgnored private var needsBookmark = true

    /// - Parameter sharedName: What the JSON is called if it was shared from another app. Then it's only to
    ///   look at.
    init(contents: FileContents, fileURL: URL?, sharedName: String? = nil) {
        encoding = contents.encoding
        self.sharedName = sharedName
        self.fileURL = fileURL
        let analysis = contents.analysis ?? DocumentAnalysis(source: contents.text, isBlank: contents.text.isBlank)
        let readerReason = Self.readerReason(analysis)
        self.analysis = analysis
        self.readerReason = readerReason
        editor = EditorModel(text: readerReason == nil ? contents.text.string : "")
        mode = LaunchOptions.mode ?? (readerReason == nil ? .text : .tree)
        editor.onChange = { [weak self] in self?.textChanged() }
        editor.onSelectionChange = { [weak self] in self?.caretMoved() }
        editor.source = EditorSource(
            schema: { [weak self] in
                guard let self else { return nil }
                // While it's being typed it usually isn't valid JSON, and it's still a schema.
                if let schema = self.analysis.schema ?? (tree == nil ? outline?.schema : nil) { return schema.dialect.isSupported ? .standard : nil }
                return attached?.document.map(EditorSource.Schema.document)
            },
            fixes: { [weak self] in self?.fixes(for: $0) ?? [] },
            apply: { [weak self] in self?.apply($0) },
            isReference: { [weak self] in self?.hasReference(at: $0) == true },
            follow: { [weak self] in self?.goToDefinition(at: $0) })
        ownFiles.open = { [weak self] in self?.openTrees() ?? [:] }
        ownFiles.onChange = { [weak self] in self?.ownFilesChanged() }
        // Attached first, so that nothing is looked for if there's one.
        if contents.analysis != nil {
            attachRememberedSchema()
            show(analysis)
            restoreView()
            findOwnFiles()
        } else {
            // A new document isn't the one that was here before.
            if let fileURL { DocumentMemory.forget(fileURL) }
            attachRememberedSchema()
            analyze(delay: .zero)
        }
        showsInspector = LaunchOptions.showsInspector
        observe(.checksFormatsChanged) { $0.attached?.revalidate() }
        observe(.appearanceChanged) { $0.updateNotes() }
        observe(.foldersChanged) { $0.lookForSchema() }
        observe(.downloadsChanged) { $0.downloadsChanged() }
        #if os(macOS)
        observe(NSApplication.didBecomeActiveNotification) { $0.lookForSchema() }
        observe(NSApplication.didResignActiveNotification) { $0.remember() }
        observe(NSApplication.willTerminateNotification) { $0.remember() }
        #else
        observe(UIApplication.willEnterForegroundNotification) { $0.lookForSchema() }
        observe(UIApplication.didEnterBackgroundNotification) { $0.remember() }
        #endif
        updateMatcher()
    }

    private func observe(_ name: Notification.Name, _ action: @escaping @MainActor (DocumentSession) -> Void) {
        observers.append(
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            })
    }

    var tree: JSONTree? { analysis.tree }
    var fileName: String { fileURL?.lastPathComponent ?? sharedName ?? String(localized: "Untitled") }
    /// Whether nothing can be changed, because it's JSON that was shared from another app.
    var isReadOnly: Bool { sharedName != nil }
    var isSchema: Bool { analysis.schema != nil }
    /// Says so when the document is a schema for a version of JSON Schema that Bracket can't check.
    var uncheckedDialect: String? {
        switch analysis.schema?.dialect {
        case .unsupported(let name): String(localized: "Can’t check \(name) schemas")
        case .unknown: String(localized: "Can’t check this schema’s dialect")
        case .supported, nil: nil
        }
    }
    /// The ways to show the document.
    var modes: [Mode] { isSchema ? [.text, .tree, .outline] : [.text, .tree, .summary] }
    var isReadOnlyText: Bool { readerReason != nil }
    /// The outline that's showing, if one is.
    var outlineShowing: SchemaOutlineModel? {
        if subject == .schema { return schemaMode == .outline ? shownSchema?.outline : nil }
        return mode == .outline ? outline : nil
    }
    var isShowingOutline: Bool { outlineShowing != nil }
    /// The text editor that's showing, if one is: the document's, or the attached schema's.
    var editorShowing: EditorModel? {
        if subject == .schema { return schemaMode == .text ? shownSchema?.editor : nil }
        return mode == .text && !isReadOnlyText ? editor : nil
    }
    var isEditingText: Bool { editorShowing?.isFocused ?? false }
    /// The undo manager for what's showing, or `nil` for the document's.
    var schemaUndoManager: UndoManager? { subject == .schema && editorShowing != nil ? shownSchema?.undoManager : nil }
    /// Whether values can be changed in the tree now.
    var canEditTree: Bool { isCurrent && tree != nil && !isReadOnly }

    // MARK: Reading and writing

    func fileContents() -> FileContents {
        editor.didSave()
        // Once it's written, because saving can replace the file, and then an old bookmark loses it.
        rememberSoon(refreshes: true)
        return FileContents(text: currentText, encoding: encoding)
    }

    /// Always from the editor when there is one, so what's saved is what's on screen.
    private var currentText: SourceText {
        isReadOnlyText ? analysis.source : SourceText(editor.text)
    }

    /// The file was changed by another app, or reverted.
    func reload(_ contents: FileContents) {
        guard contents.text != currentText else { return }
        encoding = contents.encoding
        slots[.analysis] = nil
        revision += 1
        let analysis = contents.analysis ?? DocumentAnalysis(source: contents.text)
        readerReason = Self.readerReason(analysis)
        editor.load(readerReason == nil ? contents.text.string : "")
        show(analysis)
        findOwnFiles()
    }

    func close() {
        remember()
        slots.cancelAll()
        attached?.close(isDetaching: false)
        closeEditors()
        ownFiles.close()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }

    private static func readerReason(_ analysis: DocumentAnalysis) -> ReaderReason? {
        readerReason(size: analysis.source.count, longestLine: analysis.longestLine)
    }

    private static func readerReason(size: Int, longestLine: Int) -> ReaderReason? {
        if size > Limits.editorSize { return .size }
        return longestLine > Limits.editorLine ? .longLine : nil
    }

    private func fileURLChanged(from old: URL?) {
        guard let fileURL, fileURL.stableFilePath != old?.stableFilePath else { return }
        // Renamed or moved, rather than saved as another.
        if let old, !old.exists { DocumentMemory.move(old, to: fileURL) }
        if let attached {
            attached.documentURL = fileURL
        } else if isDetached {
            DocumentMemory.update(fileURL) { $0.schema = .detached }
        } else {
            attachRememberedSchema()
        }
        if old == nil, revision == 0 { restoreView() } else { rememberSoon(refreshes: true) }
        lookForSchema()
        // A name such as order.schema.json can say it's a schema.
        if treatsAsSchema == nil, isCurrent { analyze(delay: .zero) }
    }

    // MARK: Opening the way it was left

    /// Shows what the window showed when the document was last open.
    private func restoreView() {
        guard let fileURL, let view = DocumentMemory.record(for: fileURL)?.view else { return }
        restoredView = view
        if LaunchOptions.mode == nil, let mode = Mode(rawValue: view.mode), modes.contains(mode) { self.mode = mode }
        guard let tree else { return }
        // The nearest that's still there.
        var tokens = view.selection
        while !tokens.isEmpty, tree.node(atTokens: tokens) == nil { tokens.removeLast() }
        guard !tokens.isEmpty, let node = tree.node(atTokens: tokens) else { return }
        selection = node
        switch mode {
        case .text:
            guard !isReadOnlyText else { break }
            editor.show(NSRange(location: analysis.source.utf16Offset(ofByte: tree.range(node).lowerBound), length: 0))
        case .tree: reveal(node)
        case .outline: outline?.reveal(node)
        case .summary: summary?.reveal(node)
        }
    }

    /// Shows the inspector again beside the document. Where it would cover the document, it stays away.
    func restoreInspector(fits: Bool) {
        keepsInspector = fits
        guard fits, let view = restoredView else { return }
        restoredView = nil
        if view.showsInspector { showsInspector = true }
    }

    private func rememberSoon(refreshes: Bool = false) {
        if refreshes { needsBookmark = true }
        guard fileURL != nil, !observers.isEmpty else { return }
        slots[.memory] = Task {
            guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            remember()
        }
    }

    /// Records what the window shows, for the next time the document is opened.
    private func remember() {
        guard let fileURL, fileURL.exists, !fileURL.isInTrash else { return }
        let tokens = selection.flatMap { node in tree.flatMap { node < $0.count ? $0.path(node).components.map(\.token) : nil } } ?? []
        DocumentMemory.update(fileURL, refreshes: needsBookmark) { record in
            let showsInspector = keepsInspector ? showsInspector : record.view?.showsInspector ?? false
            record.view = DocumentRecord.View(mode: mode.rawValue, selection: tokens, showsInspector: showsInspector)
        }
        needsBookmark = false
    }

    // MARK: Analysis

    private func textChanged() {
        isCurrent = false
        waitingFormat = nil
        revision += 1
        // Enough to skip most of a burst of typing, and longer for text that takes longer.
        analyze(delay: .milliseconds(min(60 + editor.length / 20_000, 600)))
    }

    private func analyze(delay: Duration) {
        let previous = DocumentAnalysis.Previous(rows: rows, selection: selection)
        let fileName = fileURL?.lastPathComponent
        let treatsAsSchema = treatsAsSchema
        slots[.analysis] = Task {
            if delay > .zero { guard (try? await Task.sleep(for: delay)) != nil else { return } }
            let analysis: DocumentAnalysis?
            if isCurrent {
                analysis = try? await .make(self.analysis.source, fileName: fileName, treatsAsSchema: treatsAsSchema, previous: previous)
            } else {
                analysis = try? await .make(editor.text, fileName: fileName, treatsAsSchema: treatsAsSchema, previous: previous)
            }
            guard var analysis, !Task.isCancelled else { return }
            if let schema = analysis.schema {
                let file = fileURL?.standardizedFileURL
                let main = SchemaPart(address: file ?? SchemaPart.unnamed, file: file, tree: schema.main)
                guard let whole = try? await ownFiles.collect(main), !Task.isCancelled else { return }
                analysis.schema = whole
                ownFiles.adopt(whole)
            }
            isCurrent = true
            show(analysis)
        }
    }

    /// Reads the other files of a schema, when only the document was read so far.
    private func findOwnFiles() { if analysis.schema?.missingParts.isEmpty == false { analyze(delay: .zero) } }

    /// Another file of the schema that the document is changed.
    private func ownFilesChanged() { if isSchema, isCurrent { analyze(delay: .zero) } }

    private func show(_ analysis: DocumentAnalysis) {
        self.analysis = analysis
        // Those are for the values of the document as it was.
        unsetKeys = nil
        if var new = analysis.rows {
            let added = added.flatMap { analysis.tree?.node(at: $0) }
            // What it was added to may have been empty, and so not open.
            if let added { new.reveal(added) }
            rows = new
            selection = mode == .text ? caretNode : added ?? analysis.selection ?? JSONTree.root
            self.added = nil
        } else {
            rows = nil
            selection = nil
        }
        if let schema = analysis.schema {
            if let outline { outline.update(schema) } else { outline = SchemaOutlineModel(schema) }
        } else if analysis.tree != nil {
            outline = nil
        }
        if analysis.tree != nil, !modes.contains(mode) { mode = .text }
        updateSummary()
        if !isReadOnlyText { editor.setStructure(analysis.tree) }
        if let filter { apply(filter) } else if !searchText.isEmpty { searchTextChanged() }
        attachThemeSchema()
        findSchema()
        report = nil
        contentProblems = []
        choicesAreCurrent = false
        forgetUnsetKeys()
        // All the rows are new.
        rowChange = nil
        validate()
        updateNotes()
        updateIssues()
        findPlaces()
        if let format = waitingFormat {
            waitingFormat = nil
            format()
        }
    }

    /// A theme's file says it's one, and Bracket has the schema.
    private func attachThemeSchema() {
        guard attached == nil, !isDetached, isTheme else { return }
        use(AttachedSchema(builtIn: ColorTheme.schemaText, name: "theme.schema.json"))
    }

    private func updateMatcher() {
        let new = HighlightMatcher(highlightRules)
        if new != matcher { matcher = new }
        editor.setMatcher(new)
    }

    private func updateNotes() {
        updateMatcher()
        let isWanted = Appearance.shared.shows(.notes) || !matcher.isEmpty || attached?.document?.describesContent == true
        guard isWanted, let tree, isCurrent, let schema = attached?.document, tree.source.count <= Limits.automaticValidation else {
            slots[.notes] = nil
            if attached?.document == nil || !isWanted {
                notes = nil
                editor.setNotes([])
                if !contentProblems.isEmpty {
                    contentProblems = []
                    updateIssues()
                }
            }
            return
        }
        // Validating is about to say more. Until then, what's shown is better than something else.
        if schema.hasChoices, isValidating, !choicesAreCurrent, tree.source.count <= Limits.quickValidation { return }
        let choices = choicesAreCurrent ? self.choices : nil
        let checksFormats = Preferences.checksFormats
        slots[.notes] = Task {
            @MainActor func isLatest() -> Bool { !Task.isCancelled && isCurrent && self.tree?.source == tree.source }
            guard let (notes, places) = await Self.notes(tree, schema, choices), isLatest() else { return }
            self.notes = notes
            if !isReadOnlyText { editor.setNotes(places) }
            let problems = (try? await schema.contentProblems(in: tree, notes.contents, checksFormats: checksFormats)) ?? []
            guard isLatest(), problems != contentProblems else { return }
            contentProblems = problems
            updateIssues()
        }
    }

    /// The parts of the attached schema that apply to a value, and the schema they're in.
    func schemas(for node: JSONTree.Node) -> (schema: SchemaDocument, applying: ApplyingSchemas)? {
        // The inspector can still ask about a value that's gone, while it fades out.
        guard let tree, node < tree.count, let schema = attached?.document else { return nil }
        // While the schema is being edited, what's known can be about the one before.
        let choices = choices.flatMap { $0.schema.tree.source == schema.tree.source ? $0 : nil }
        return (schema, schema.applying(at: tree.path(node), choices: choices))
    }

    private func findPlaces() {
        guard let tree else {
            places = []
            return
        }
        slots[.places] = Task {
            let found = await Self.places(in: tree)
            guard !Task.isCancelled else { return }
            places = found
        }
    }

    @concurrent
    private static func places(in tree: JSONTree) async -> [DocumentPlace] {
        (try? tree.places()) ?? []
    }

    // MARK: Selection

    private var caretNode: JSONTree.Node? {
        guard let tree, isCurrent, !isReadOnlyText else { return nil }
        return tree.node(containing: analysis.source.byteOffset(ofUTF16: editor.selectedRange.location))
    }

    private func caretMoved() {
        guard mode == .text, isCurrent else { return }
        selection = caretNode
        if selectedIssue != nil, issues.first(where: { $0.id == selectedIssue })?.node != selection { selectedIssue = nil }
    }

    /// Selects a value without moving the view, for a click in the tree.
    func select(_ node: JSONTree.Node?) {
        guard node != selection else { return }
        selection = node
        selectedIssue = nil
        selectedOddity = nil
    }

    /// Shows a value, wherever it is, in the text or the tree.
    func show(_ node: JSONTree.Node) {
        guard let tree, node < tree.count else { return }
        subject = .document
        selectedOddity = nil
        if mode == .outline { mode = .text } else if mode == .summary { mode = .tree }
        selection = node
        if mode == .text, !isReadOnlyText {
            showInEditor(tree.range(node))
        } else {
            if mode == .text { mode = .tree }
            reveal(node)
        }
    }

    func show(_ issue: Issue) {
        selectedIssue = issue.id
        selectedOddity = nil
        if let node = issue.node, mode != .text || isReadOnlyText {
            show(node)
            selectedIssue = issue.id
            return
        }
        subject = .document
        mode = .text
        selection = issue.node
        showInEditor(issue.range)
        selectedIssue = issue.id
    }

    private func showInEditor(_ range: Range<Int>) {
        guard isCurrent else { return }
        editor.show(analysis.source.utf16Range(of: range))
    }

    private func reveal(_ node: JSONTree.Node) {
        guard var rows else { return }
        // Among everything, and not only what was found. That goes for a filter still being worked out too.
        if rows.isFiltered || filter != nil {
            slots[.search] = nil
            searchText = ""
            filter = nil
            searchTotal = nil
            rows.setFilter(nil)
        }
        rows.reveal(node)
        self.rows = rows
        rowChange = nil
        scrollRequests += 1
    }

    /// Moves to the next or previous issue, around from the end to the start.
    func stepIssue(_ step: Int) {
        guard !issues.isEmpty else { return }
        let current = issues.firstIndex { $0.id == selectedIssue }
        let next = current.map { ($0 + step + issues.count) % issues.count } ?? (step > 0 ? 0 : issues.count - 1)
        show(issues[next])
    }

    private func modeChanged(from old: Mode) {
        rememberSoon()
        if mode == .summary, summary == nil { updateSummary() }
        updateXRay()
        // The same value stays in view.
        guard isCurrent, let tree, let selection, selection < tree.count else { return }
        switch mode {
        case .text where !isReadOnlyText && old == .tree && selection != JSONTree.root: showInEditor(tree.range(selection))
        case .tree: reveal(selection)
        case .outline: outline?.reveal(selection)
        case .summary: summary?.reveal(selection)
        case .text: break
        }
    }

    func showPalette() {
        guard tree != nil, !showsPalette else { return }
        // Keys pressed before the palette's field appears mustn't change the document.
        Platform.releaseKeyboard()
        showsPalette = true
    }

    func hidePalette() { showsPalette = false }

    // MARK: The tree's rows

    func toggle(row: Int) {
        guard var rows, row < rows.count, let before = shownRows else { return }
        let node = rows[row]
        rows.toggle(row: row)
        self.rows = rows
        let first = before.index(ofRow: row) + 1
        let count = abs((shownRows?.count ?? 0) - before.count)
        rowChange = RowChange(rows: IndexSet(integersIn: first..<first + count), isInsertion: rows.isExpanded(node))
        // The selection moves out of a container that closes.
        if let selection, !rows.isExpanded(node), let tree, selection > node, selection < tree.end(node) { self.selection = node }
    }

    func expandAll(_ node: JSONTree.Node = JSONTree.root) {
        rows?.expandAll(node)
        rowChange = nil
    }

    func collapseAll(_ node: JSONTree.Node = JSONTree.root) {
        rows?.collapseAll(node)
        rowChange = nil
        if let selection, rows?.row(of: selection) == nil { self.selection = node }
    }

    /// Whether what's showing has parts to open and close.
    var canExpand: Bool { editorShowing != nil || subject == .document && (mode == .tree && rows != nil || mode == .summary && currentSummary != nil) }

    func setAllExpanded(_ isExpanded: Bool) {
        if let editorShowing {
            isExpanded ? editorShowing.unfoldAll() : editorShowing.foldAll()
        } else if mode == .summary {
            isExpanded ? currentSummary?.expandAll() : currentSummary?.collapseAll()
        } else {
            isExpanded ? expandAll() : collapseAll()
        }
    }

    /// Opens or closes what's selected, or what it's in.
    func setExpanded(_ isExpanded: Bool) {
        if let editorShowing {
            editorShowing.setFolded(!isExpanded)
            return
        }
        if mode == .summary {
            if currentSummary?.setExpanded(isExpanded) != true { Platform.beep() }
            return
        }
        guard let tree, var node = selection else { return }
        if !isExpanded, rows?.isExpanded(node) != true, let parent = tree.parent(node) { node = parent }
        guard let row = rows?.row(of: node), tree.childCount(node) > 0, rows?.isExpanded(node) != isExpanded else { return Platform.beep() }
        toggle(row: row)
    }

    // MARK: Search

    func startSearch() {
        if subject == .schema, let editorShowing {
            editorShowing.startFind()
            return
        }
        subject = .document
        if mode == .text, !isReadOnlyText {
            editor.startFind()
        } else {
            if mode != .tree { mode = .tree }
            searchRequests += 1
        }
    }

    private func searchTextChanged() {
        guard let tree else { return }
        filter = nil
        let text = searchText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else {
            slots[.search] = nil
            searchTotal = nil
            rows?.setFilter(nil)
            rowChange = nil
            if let selection {
                rows?.reveal(selection)
                scrollRequests += 1
            }
            return
        }
        guard let rows else { return }
        slots[.search] = Task {
            // Small documents filter as fast as you type.
            if tree.source.count > 1_000_000 { guard (try? await Task.sleep(for: .milliseconds(120))) != nil else { return } }
            guard let (filtered, total) = await Self.filter(rows, text), !Task.isCancelled, isCurrent else { return }
            self.rows = filtered
            rowChange = nil
            searchTotal = total
        }
    }

    @concurrent
    private static func filter(_ rows: TreeRows, _ text: String) async -> (TreeRows, Int)? {
        guard let results = try? rows.tree.search(text) else { return nil }
        var rows = rows
        rows.setFilter(results.nodes)
        return (rows, results.total)
    }

    // MARK: The summary

    /// Works out what the values in each place have in common, once someone has asked.
    private func updateSummary() {
        guard mode == .summary || summary != nil, isCurrent, let tree else { return }
        guard !isSchema else {
            slots[.summary] = nil
            summary = nil
            return
        }
        slots[.summary] = Task {
            guard let made = await Self.summarize(tree), !Task.isCancelled else { return }
            if let summary { summary.update(made) } else { summary = SummaryModel(made) }
            selectedOddity = nil
            if mode == .summary, let selection { summary?.reveal(selection) }
        }
    }

    @concurrent
    private static func summarize(_ tree: JSONTree) async -> DocumentSummary? { try? DocumentSummary(tree) }

    /// The summary, unless it's of the document as it was before.
    var currentSummary: SummaryModel? {
        guard let summary, isCurrent, let tree, summary.summary.tree.source == tree.source else { return nil }
        return summary
    }

    /// Selects a place in the summary, and its first value for when the document shows another way.
    func select(place: Int) {
        guard let summary = currentSummary, place < summary.summary.places.count else { return }
        summary.select(place)
        guard selection.map(summary.isSelected) != true else { return }
        select(summary.summary.places[place].first)
    }

    /// Shows a place in the summary if that's what's showing, or else the first value there.
    func showPlace(of node: JSONTree.Node) {
        guard subject == .document, mode == .summary, let summary = currentSummary else {
            show(node)
            return
        }
        select(node)
        summary.reveal(node)
    }

    func show(_ oddity: DocumentSummary.Oddity) {
        guard let summary = currentSummary else { return }
        if oddity.count == 1 { show(oddity.node) } else { show(ValueFilter(search: summary.summary.filter(oddity), title: summary.title(of: oddity))) }
        selectedOddity = oddity.id
    }

    /// Shows the values chosen in the summary, with what's around them.
    func show(_ filter: ValueFilter) {
        subject = .document
        if !searchText.isEmpty { searchText = "" }
        if mode != .tree { mode = .tree }
        apply(filter, selectsFirst: true)
    }

    private func apply(_ filter: ValueFilter, selectsFirst: Bool = false) {
        self.filter = filter
        guard let rows else { return }
        slots[.search] = Task {
            guard let (filtered, total) = await Self.filter(rows, filter.search), !Task.isCancelled, isCurrent, self.filter == filter else { return }
            guard total > 0 else {
                clearFilter()
                return
            }
            if selectsFirst, let first = (0..<filtered.count).lazy.map({ filtered[$0] }).first(where: { !filtered.isExpanded($0) }) { selection = first }
            self.rows = filtered
            rowChange = nil
            searchTotal = total
            if selectsFirst { scrollRequests += 1 }
        }
    }

    /// Shows everything in the tree again.
    func clearFilter() {
        slots[.search] = nil
        filter = nil
        searchTotal = nil
        rows?.setFilter(nil)
        rowChange = nil
        if let selection { reveal(selection) }
    }

    @concurrent
    private static func filter(_ rows: TreeRows, _ search: DocumentSummary.Filter) async -> (TreeRows, Int)? {
        guard let items = try? rows.tree.items(matching: search) else { return nil }
        var rows = rows
        rows.setFilter(Array(items.prefix(JSONTree.searchLimit)))
        return (rows, items.count)
    }

    // MARK: Seeing the schema through the tree

    /// Whether there's a tree to look through and a schema behind it. Not when it's read-only, because it's
    /// mostly for filling a document in.
    var canXRay: Bool { subject == .document && hasSchemaBehindTree }
    /// Whether the tree shows what the schema allows instead of values. It goes on doing that as the
    /// schema's own file takes its place, because the tree is still there while it fades.
    var isXRay: Bool { hasSchemaBehindTree && (keepsXRay || holdsXRay) }
    private var hasSchemaBehindTree: Bool { mode == .tree && tree != nil && attached?.document != nil && !isReadOnly }

    /// Adds the keys that could be there to the tree, or takes them away.
    private func updateXRay() {
        if isXRay, canXRay, unsetKeys == nil { findUnsetKeys() }
        guard let rows, let shownRows else { return }
        let new = xrayed(rows)
        self.shownRows = new
        xrayVersion += 1
        let (before, after) = (shownRows.addedIndexes, new.addedIndexes)
        rowChange = before.isEmpty == after.isEmpty ? nil : RowChange(rows: before.isEmpty ? after : before, isInsertion: before.isEmpty)
    }

    private func xrayed(_ rows: TreeRows) -> XRayRows { XRayRows(rows, isXRay ? unsetKeys : nil, full: fullyListed) }

    private func forgetUnsetKeys() {
        slots[.unset] = nil
        unsetKeys = nil
        fullyListed = []
        updateXRay()
    }

    /// Lists every key that an object could have and doesn't, and not only the first few.
    func listAllKeys(of object: JSONTree.Node) {
        fullyListed.insert(object)
        updateXRay()
    }

    private func findUnsetKeys() {
        guard let tree, isCurrent, let schema = attached?.document else { return }
        let choices = choicesAreCurrent ? choices : nil
        // Fast enough to be there when the key goes down.
        guard tree.source.count > Limits.quickValidation else {
            unsetKeys = try? UnsetKeys(tree, schema: schema, choices: choices)
            return
        }
        slots[.unset] = Task {
            guard let found = await Self.unsetKeys(tree, schema, choices), !Task.isCancelled else { return }
            unsetKeys = found
            updateXRay()
        }
    }

    @concurrent
    private static func unsetKeys(_ tree: JSONTree, _ schema: SchemaDocument, _ choices: AppliedChoices?) async -> UnsetKeys? {
        try? UnsetKeys(tree, schema: schema, choices: choices)
    }

    // MARK: Schemas

    func request(_ request: FileRequest) {
        guard request == .schema else {
            ask(for: request)
            return
        }
        // Before choosing a file, because then there's a sheet to ask from.
        replacingDraft { [weak self] in self?.ask(for: request) }
    }

    private func ask(for request: FileRequest) {
        lastFileRequest = request
        fileRequest = request
    }

    func finishFileRequest() { fileRequest = nil }

    /// The schema the document says it follows, in `$schema`.
    var namedSchema: String? {
        guard !isSchema, let tree else { return nil }
        return tree.child(JSONTree.root, key: "$schema").flatMap(tree.string)
    }

    private func attachRememberedSchema() {
        guard let fileURL else { return }
        if let name = LaunchOptions.schemaName {
            use(AttachedSchema(url: fileURL.deletingLastPathComponent().appending(path: name), isRemembered: false))
            return
        }
        switch DocumentMemory.record(for: fileURL)?.schema {
        case .file(let link)?: use(AttachedSchema(link: link))
        case .draft(let name, let isEdited)?:
            if let text = DocumentMemory.draft(name) { use(AttachedSchema(draft: text, name: draftName, isEdited: isEdited)) }
        case .detached?: isDetached = true
        case nil:
            #if !os(macOS)
            // The sample made from the launch screen comes without its schema file.
            if SampleDocument.isOrder(analysis.source) {
                use(AttachedSchema(draft: SampleDocument.orderSchema, name: SampleDocument.schemaName))
            }
            #endif
        }
    }

    /// Looks again for a schema that wasn't there, or that couldn't be read.
    func lookForSchema() {
        attached?.look()
        for schema in editors.values { schema.look() }
        schemaFiles?.look()
        searched = nil
        findSchema()
    }

    /// Uses the schema the document names, or the one its own name leads to. One that someone chose
    /// stays, and so does having none after someone detached it.
    private func findSchema() {
        guard let fileURL, tree != nil, !isSchema, !isTheme, !isDetached, LaunchOptions.schemaName == nil else {
            slots[.schema] = nil
            searched = nil
            suggestion = nil
            return
        }
        let name = namedSchema
        if let attached {
            guard let link = attached.link, link.isAutomatic, !attached.hasUnsavedEdits, link.named != name || attached.unavailable != nil else {
                // The name is back to what it was.
                slots[.schema] = nil
                searched = nil
                return
            }
        }
        if let searched, searched == (fileURL, name) { return }
        let isTyping = searched != nil
        searched = (fileURL, name)
        slots[.schema] = Task {
            if isTyping { guard (try? await Task.sleep(for: .milliseconds(600))) != nil else { return } }
            let result = await SchemaSearch.run(for: fileURL, naming: name)
            guard !Task.isCancelled else { return }
            finishSearch(result, naming: name)
        }
    }

    private func finishSearch(_ result: SchemaSearch, naming name: String?) {
        if case .found(let url) = result {
            guard attached?.url?.stableFilePath != url.stableFilePath || attached?.link?.named != name else { return }
            use(AttachedSchema(url: url, isAutomatic: true, named: name))
            return
        }
        if let attached {
            // It was found by a name that the document no longer has.
            guard attached.link?.named != name else { return }
            removeSchema(remembering: nil)
        }
        suggestion =
            switch result {
            case .needsFolder(let url): .allowFolder(of: url)
            case .web(let address): .download(address)
            case .absent(let url): .absent(url.lastPathComponent)
            case .found, .nothing: nil
            }
    }

    /// Asks for the folder the document is in, where files can't be seen without asking.
    var canAskForFolder: Bool {
        guard attached == nil, !isSchema, let fileURL else { return false }
        return !FolderAccess.shared.covers(fileURL)
    }

    /// Someone chose a folder that Bracket can read.
    func allowFolder(_ folder: URL, for file: URL) {
        do {
            isDetached = false
            try FolderAccess.shared.allow(folder)
            guard !FolderAccess.shared.covers(file) else { return }
            notify(String(localized: "“\(file.lastPathComponent)” isn’t in “\(FolderAccess.name(of: folder))”."))
        } catch {
            notify(error.localizedDescription)
        }
    }

    /// What a draft for this document is called.
    var draftName: String { DocumentRecord.draftName(for: fileName) }

    /// Validates with the schema in a file, now and each time the document is opened.
    func attachSchema(at url: URL) {
        use(AttachedSchema(url: url))
    }

    /// Validates with a copy of a schema, which can't be changed.
    func attachSchema(_ text: String, name: String, original: URL) {
        use(AttachedSchema(builtIn: text, name: name, original: original))
    }

    /// Validates with a draft, which is kept with the document until it's saved as a file.
    func attachDraft(_ draft: AttachedSchema) { use(draft) }

    func detachSchema() {
        replacingDraft { [weak self] in
            guard let self else { return }
            isDetached = true
            suggestion = nil
            slots[.schema] = nil
            removeSchema(remembering: .detached)
        }
    }

    private func removeSchema(remembering schema: DocumentRecord.Schema?) {
        attached?.close(isDetaching: true)
        attached = nil
        closeEditors()
        if subject == .schema { subject = .document }
        if let fileURL { DocumentMemory.update(fileURL) { $0.schema = schema } }
        report = nil
        needsValidation = false
        keepsXRay = false
        forgetUnsetKeys()
        updateIssues()
        updateNotes()
    }

    /// Does something that discards the attached draft, asking first if someone worked on it.
    func replacingDraft(_ action: @escaping () -> Void) {
        guard attached?.holdsWork == true else {
            action()
            return
        }
        draftReplacement = action
        asksAboutDraft = true
    }

    /// The answer to what ``replacingDraft(_:)`` asks is that it can go.
    func discardDraft() {
        let action = draftReplacement
        draftReplacement = nil
        // Once the question is gone, because this can ask for a file.
        if let action { Task { action() } }
    }

    /// The editor for one of the schema's files.
    func editor(for file: URL) -> AttachedSchema {
        let path = file.stableFilePath
        if let known = editors[path] { return known }
        let schema = AttachedSchema(part: file)
        connect(schema)
        schema.onChange = { [weak self] in self?.schemaFiles?.onChange?() }
        schema.onLoss = { [weak self] in self?.schemaFiles?.onChange?() }
        editors[path] = schema
        schema.load()
        return schema
    }

    private func connect(_ schema: AttachedSchema) {
        schema.files.open = { [weak self] in self?.openTrees() ?? [:] }
        schema.isReference = { [weak self] in self?.hasReference(at: $0) == true }
        schema.follow = { [weak self] in self?.goToDefinition(at: $0) }
    }

    private func downloadsChanged() {
        // Its file was replaced without anyone being told.
        for schema in editors.values + [attached].compactMap(\.self) where schema.webAddress != nil { schema.load() }
        searched = nil
        findSchema()
    }

    private func closeEditors() {
        related = nil
        for schema in editors.values { schema.close(isDetaching: false) }
        editors = [:]
    }

    private func use(_ schema: AttachedSchema) {
        attached?.close(isDetaching: true)
        closeEditors()
        attached = schema
        connect(schema)
        isDetached = false
        suggestion = nil
        schema.onChange = { [weak self] in self?.schemaChanged() }
        schema.onLoss = { [weak self] in self?.schemaLost() }
        schema.documentURL = fileURL
        // A draft that comes from its own sheet is already loaded.
        if case .loading = schema.state {
            schema.load()
        } else {
            schemaChanged()
        }
    }

    private func schemaChanged() {
        choices = nil
        choicesAreCurrent = false
        forgetUnsetKeys()
        validate()
        updateNotes()
    }

    private func schemaLost() {
        guard let attached, let message = attached.unavailable else { return }
        notify(attached.document == nil && attached.editor == nil ? message : String(localized: "\(message) Bracket is using a saved copy."))
        // Another may do, for a document that led to this one by itself.
        searched = nil
        findSchema()
    }

    /// The schema's editor is only hidden, and keys mustn't go on changing it.
    private func leaveSchemaText(_ schema: AttachedSchema?) {
        if schema?.editor?.isFocused == true { Platform.releaseKeyboard() }
    }

    /// Shows the text of what was selected in the outline.
    private func schemaModeChanged() {
        if schemaMode != .text { leaveSchemaText(shownSchema) }
        guard schemaMode == .text, let schema = shownSchema, let line = schema.outline?.selectedLine, let document = schema.document, schema.syntaxError == nil,
            line.item.node < document.tree.count
        else { return }
        showSchema(at: line.item.node, in: document, from: schema)
    }

    func setTreatsAsSchema(_ isSchema: Bool) {
        treatsAsSchema = isSchema
        analyze(delay: .zero)
    }

    // MARK: Validation

    /// Validates the document, or waits to be asked if it's big.
    ///
    /// Validating can't be interrupted, so there's only ever one at a time. If the document changes
    /// meanwhile, the newest version is validated next.
    func validate(isRequested: Bool = false) {
        guard let tree else { return }
        let schema = analysis.schema
        let validator = attached?.validator
        guard schema != nil || validator != nil else {
            report = nil
            choices = nil
            needsValidation = false
            updateIssues()
            return
        }
        let limit = schema == nil ? Limits.automaticValidation : min(Limits.automaticValidation, Limits.schemaSize)
        guard isRequested || tree.source.count <= limit else {
            needsValidation = true
            // It holds on to the document as it was.
            choices = nil
            return
        }
        needsValidation = false
        guard !isValidating else {
            validatesAgain = true
            return
        }
        isValidating = true
        let revision = revision
        Task {
            var result: ValidationReport?
            if let validator {
                result = try? await validator.validate(tree)
            } else if let schema {
                result = try? await SchemaValidator.check(schema)
            }
            isValidating = false
            // If the schema changed meanwhile, that's validated next.
            if revision == self.revision, !validatesAgain, let result {
                report = result
                choices = result.choices
                choicesAreCurrent = true
                if attached?.document?.hasChoices == true { forgetUnsetKeys() }
                updateIssues()
            }
            // Those that waited for the choices, or can say more with them.
            if revision == self.revision, !validatesAgain, attached?.document?.hasChoices == true { updateNotes() }
            if validatesAgain {
                validatesAgain = false
                validate(isRequested: isRequested)
            }
        }
    }

    private func updateIssues() {
        let source = analysis.source
        var issues: [Issue] = []
        if let error = analysis.error {
            issues.append(
                Issue(
                    id: 0, severity: .error, message: error.message, place: String(localized: "Line \(error.line), column \(error.column)"), range: error.range,
                    fix: isReadOnly ? nil : error.fix)
            )
        }
        if let tree {
            for node in tree.duplicateKeys {
                let key = tree.key(node) ?? ""
                issues.append(
                    Issue(
                        id: 0, severity: .warning, message: String(localized: "“\(key)” appears more than once here. Only the last one counts."),
                        place: tree.path(node).expression, range: tree.keyRange(node) ?? tree.range(node), node: node))
            }
            // A value that couldn't be checked isn't a mistake.
            for (severity, problem) in (report?.problems ?? []).map({ ($0.isUnchecked ? Issue.Severity.warning : .error, $0) })
                + contentProblems.map({ (.warning, $0) })
            {
                issues.append(
                    Issue(
                        id: 0, severity: severity, message: problem.message,
                        place: problem.path.isRoot ? String(localized: "Top level") : problem.path.expression,
                        range: problem.range, node: problem.node, problem: problem))
            }
        }
        issues.sort { $0.range.lowerBound < $1.range.lowerBound }
        for index in issues.indices { issues[index].id = index }
        issueCount = issues.count + (report.map { $0.total - $0.problems.count } ?? 0)
        var nodes: [JSONTree.Node: Issue.Severity] = [:]
        for severity in [Issue.Severity.error, .warning] {
            for issue in issues where issue.severity == severity {
                var current = issue.node
                while let node = current, nodes[node] == nil {
                    nodes[node] = severity
                    current = tree?.parent(node)
                }
            }
        }
        issueNodes = nodes
        let selected = self.issues.first { $0.id == selectedIssue }
        selectedIssue = selected.flatMap { old in issues.first { $0.message == old.message && $0.place == old.place }?.id }
        self.issues = issues
        if !isReadOnlyText {
            editor.setMarks(
                issues.map { EditorMark(range: source.utf16Range(of: $0.range), severity: $0.severity, message: $0.message, problem: fixable($0), fix: $0.fix) }
            )
        }
    }

    // MARK: Fixes

    /// An issue's problem, if it's with the document's own values. Ones in JSON inside of text are about
    /// that text instead.
    private func fixable(_ issue: Issue) -> Problem? { issue.severity == .error ? issue.problem : nil }

    func fixes(for issue: Issue) -> [Fix] { issue.fix.map { [$0] } ?? fixable(issue).map(fixes(for:)) ?? [] }

    private func fixes(for problem: Problem) -> [Fix] {
        guard canEditTree, let tree else { return [] }
        return Fixer.fixes(for: problem, in: tree, schema: attached?.document, indent: Preferences.indent)
    }

    func apply(_ fix: Fix) {
        let name = String(localized: "Fix")
        // Without valid JSON there's no tree to change, only the text.
        if tree == nil, isCurrent, !isReadOnlyText {
            editor.replace(analysis.source.utf16Range(of: fix.edit.range), with: fix.edit.replacement, name: name)
        } else {
            apply(fix.edit, name: name)
        }
    }

    // MARK: Changing the document

    /// Whether there's something showing to format.
    var canFormat: Bool { subject == .schema ? schemaMode == .text && shownSchema?.canFormat == true : tree != nil || !isCurrent }

    func format(_ style: JSONFormatter.Style? = nil, sortsKeys: Bool = false, name: String) {
        if subject == .schema {
            shownSchema?.format(style, sortsKeys: sortsKeys, name: name)
            return
        }
        guard isCurrent else {
            // Text that was only just typed or pasted. It's formatted as soon as it's been read.
            waitingFormat = { [weak self] in self?.format(style, sortsKeys: sortsKeys, name: name) }
            return
        }
        guard let tree else {
            if let error = analysis.error { notify(String(localized: "Fix line \(error.line) to format this document.")) }
            Platform.beep()
            return
        }
        let formatter = JSONFormatter(style: style ?? .matching(tree), sortsKeys: sortsKeys)
        slots[.format] = Task {
            guard let formatted = await Self.format(tree, formatter), !Task.isCancelled, isCurrent, self.tree?.source == tree.source else { return }
            guard formatted != tree.source else { return }
            let isSameOrder = !sortsKeys
            let node = selection
            replaceText(with: formatted, name: name)
            // The same value stays selected, and laying out doesn't renumber values.
            if isSameOrder, mode == .text, !isReadOnlyText, let node, let new = try? JSONTree.parse(formatted), node < new.count, node != JSONTree.root {
                let start = formatted.utf16Offset(ofByte: new.range(node).lowerBound)
                editor.show(NSRange(location: start, length: 0))
            }
        }
    }

    @concurrent
    private static func format(_ tree: JSONTree, _ formatter: JSONFormatter) async -> SourceText? {
        try? formatter.format(tree)
    }

    /// Makes a change to the tree. The edit must come from the current ``tree``.
    ///
    /// - Parameter path: Where the edit puts a value, to select it.
    func apply(_ edit: TextEdit?, name: String, selecting path: JSONPath? = nil) {
        guard let edit, canEditTree else {
            Platform.beep()
            return
        }
        added = path
        if isReadOnlyText {
            replaceText(with: analysis.source.replacing(edit.range, with: edit.replacement), name: name)
        } else {
            editor.replace(analysis.source.utf16Range(of: edit.range), with: edit.replacement, name: name)
            analyze(delay: .zero)
        }
    }

    /// Fills an empty document with a file's text.
    func insertContents(of url: URL) {
        Task {
            let contents = await JSONFileReader.read(url)
            if let failure = contents.failure {
                notify(failure)
            } else if analysis.isBlank {
                replaceText(with: contents.text, name: String(localized: "Insert File"))
            }
        }
    }

    /// Replaces all the text, as one change that Undo reverts.
    private func replaceText(with text: SourceText, name: String) {
        // Minifying, or undoing Format, can leave a line that's too long to edit.
        let reason = Self.readerReason(size: text.count, longestLine: text.longestLine)
        if !isReadOnlyText, reason == nil {
            editor.replace(NSRange(location: 0, length: editor.length), with: text.string, name: name)
            analyze(delay: .zero)
            return
        }
        let old = currentText
        undoManager?.registerUndo(withTarget: self) { session in
            session.replaceText(with: old, name: name)
        }
        undoManager?.setActionName(name)
        revision += 1
        let previous = DocumentAnalysis.Previous(rows: rows, selection: selection)
        let fileName = fileURL?.lastPathComponent
        let treatsAsSchema = treatsAsSchema
        // The text counts right away, in case it's saved before it's analyzed.
        analysis.source = text
        if let reason { readerReason = reason }
        isCurrent = false
        slots[.analysis] = Task {
            guard let analysis = try? await DocumentAnalysis.make(text, fileName: fileName, treatsAsSchema: treatsAsSchema, previous: previous),
                !Task.isCancelled
            else { return }
            readerReason = Self.readerReason(analysis)
            editor.load(readerReason == nil ? text.string : "")
            isCurrent = true
            show(analysis)
        }
    }

    // MARK: Notices

    func notify(_ message: String) {
        notice = Notice(message: message)
        Platform.announce(message)
    }

    func dismissNotice(_ id: Notice.ID) {
        if notice?.id == id { notice = nil }
    }
}

/// Rows that appeared or went away, for a list to animate.
struct RowChange: Equatable {
    let id = UUID()
    /// Where they are now, or where they were.
    var rows: IndexSet
    var isInsertion: Bool

    /// How many more rows there are than before.
    var difference: Int { isInsertion ? rows.count : -rows.count }

    /// Where a row that was there before is now. For one that went away, the next one that stayed.
    func row(_ row: Int) -> Int {
        var row = row
        if isInsertion {
            for added in rows {
                guard added <= row else { break }
                row += 1
            }
            return row
        }
        while rows.contains(row) { row += 1 }
        return row - rows.count(in: 0..<row)
    }
}
