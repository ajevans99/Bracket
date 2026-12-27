import BracketCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The schema a document is validated with: a file, or a draft that hasn't been saved as one.
///
/// It's edited in place. The document is validated again after each pause in typing, and the text is
/// saved after a longer one. A file that changes elsewhere is read again. If it was also edited here,
/// nothing is written until someone chooses which to keep. A file that's renamed is followed. One that
/// goes missing leaves what was last read from it, to go on validating with.
@Observable
final class AttachedSchema: Identifiable {
    enum State {
        case loading
        case ready(SchemaDocument)
        case failed(String)
    }

    /// `nil` for a draft, and for a schema that comes with Bracket.
    private(set) var url: URL?
    let isBuiltIn: Bool
    private(set) var name: String
    /// Where a schema that was downloaded came from.
    private(set) var webAddress: URL?
    /// The other files it's in. Not for a schema that comes with Bracket.
    let files = SchemaFiles()
    /// How the document finds the file again. `nil` for one that isn't remembered.
    private(set) var link: DocumentRecord.SchemaLink?
    /// Says that the file is gone, or can't be read. Until it's back, what was last read is used.
    private(set) var unavailable: String?
    private(set) var state = State.loading
    private(set) var validator: SchemaValidator?
    /// Why it can't validate, though it can be read.
    private(set) var failure: SchemaValidator.Failure?
    private(set) var outline: SchemaOutlineModel?
    /// What's wrong with text that isn't JSON at the moment. Until it's fixed, the document is
    /// validated with the schema as it last was.
    private(set) var syntaxError: String?

    /// `nil` while loading, and for a schema that's too big to edit as text.
    private(set) var editor: EditorModel?
    /// Its own, so Undo in the schema leaves the document alone.
    @ObservationIgnored let undoManager = UndoManager()
    /// Whether the file can be read but not written.
    private(set) var isReadOnly = false
    /// Whether the text was changed here, since it was drafted or attached.
    private(set) var isEdited = false
    /// The file's text, when both it and the text here changed.
    private(set) var conflict: SourceText?
    private(set) var saveError: String?

    /// Called when there's a new validator, or no longer one.
    @ObservationIgnored var onChange: (() -> Void)?
    /// Called when the file goes missing.
    @ObservationIgnored var onLoss: (() -> Void)?
    /// Whether there's a reference at a place in its text, and going to what one leads to.
    @ObservationIgnored var isReference: (Int) -> Bool = { _ in false }
    @ObservationIgnored var follow: (Int) -> Void = { _ in }
    /// The document that remembers it.
    @ObservationIgnored var documentURL: URL? {
        didSet {
            guard documentURL != oldValue else { return }
            if isDraft { keepDraft() } else { remember() }
            keepCopy()
        }
    }

    @ObservationIgnored private var draft: SourceText?
    @ObservationIgnored private var original: URL?
    @ObservationIgnored private var sync: FileSync?
    @ObservationIgnored private var encoding = FileEncoding.utf8
    /// Counts edits, to tell whether what was saved is the latest.
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var savedRevision = 0
    @ObservationIgnored private var analyzedRevision = -1
    @ObservationIgnored private var waitingReveal: (node: JSONTree.Node, arrival: Arrival)?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var analysis: Task<Void, Never>?
    @ObservationIgnored private var pause: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var watcher: FileWatcher?
    @ObservationIgnored private var observer: (any NSObjectProtocol)?
    /// The file that access was asked for, to give it back.
    @ObservationIgnored private var accessed: URL?

    /// - Parameters:
    ///   - isRemembered: Whether the document uses it again the next time it's opened.
    ///   - isAutomatic: Whether the document led to it, by its own name or with `named` in `$schema`.
    convenience init(url: URL, isRemembered: Bool = true, isAutomatic: Bool = false, named: String? = nil) {
        self.init(file: url)
        if isRemembered { link = DocumentMemory.link(to: url, isAutomatic: isAutomatic, named: named) }
    }

    /// The schema a document used before, wherever it is now.
    convenience init(link: DocumentRecord.SchemaLink) {
        let found = DocumentMemory.locate(link)
        self.init(file: found ?? URL(stableFilePath: link.path))
        self.link = link
        if found != nil { refreshLink() }
    }

    private init(file url: URL) {
        self.url = url
        isBuiltIn = false
        let download = SchemaDownloads.shared.download(at: url)
        webAddress = download?.address
        name = download?.name ?? url.lastPathComponent
        files.onChange = { [weak self] in self?.revalidate() }
        if url.startAccessingSecurityScopedResource() { accessed = url }
        watch()
        #if os(macOS)
        let leaving = NSApplication.didResignActiveNotification
        #else
        let leaving = UIApplication.didEnterBackgroundNotification
        #endif
        observer = NotificationCenter.default.addObserver(forName: leaving, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveInBackground() }
        }
    }

    /// One of the files that another schema is in.
    convenience init(part url: URL) { self.init(file: url) }

    /// - Parameter isEdited: Whether someone has worked on the draft since Bracket made it.
    init(draft: String, name: String, isEdited: Bool = false) {
        url = nil
        isBuiltIn = false
        self.name = name
        self.draft = SourceText(draft)
        self.isEdited = isEdited
        files.onChange = { [weak self] in self?.revalidate() }
    }

    /// A schema to read and not change: one that comes with Bracket, or a copy.
    ///
    /// - Parameter original: Where the schema that it's a copy of is.
    init(builtIn text: String, name: String, original: URL? = nil) {
        url = nil
        isBuiltIn = true
        self.name = name
        self.original = original
        draft = SourceText(text)
        isReadOnly = true
    }

    var isDraft: Bool { url == nil && !isBuiltIn }
    /// Whether there are edits that aren't saved.
    var hasUnsavedEdits: Bool { revision != savedRevision }
    /// Whether replacing it loses someone's work.
    var holdsWork: Bool { isDraft ? isEdited : unavailable != nil && hasUnsavedEdits }

    var document: SchemaDocument? {
        if case .ready(let document) = state { document } else { nil }
    }

    /// What to say about the schema instead of validating with it.
    var message: String? {
        if let syntaxError { return syntaxError }
        if case .failed(let message) = state { return message }
        return failure?.localizedDescription
    }

    /// The text as it is now.
    var text: String? { editor?.text ?? document?.main.source.string }

    // MARK: Reading

    /// Reads the file, or the draft the first time.
    func load() {
        if let draft {
            self.draft = nil
            start(with: draft)
            return
        }
        guard let url else { return }
        reading?.cancel()
        reading = Task {
            var result = await Self.read(url)
            if case .failure(let error) = result, error.isAccess, !Task.isCancelled {
                // Some apps save by deleting a file and writing it again.
                if sync != nil, unavailable == nil { guard (try? await Task.sleep(for: .seconds(1))) != nil else { return } }
                if let link, let found = DocumentMemory.locate(link), found.stableFilePath != url.stableFilePath { follow(to: found) }
                result = await Self.read(self.url ?? url)
            }
            guard !Task.isCancelled else { return }
            switch result {
            case .failure(let error) where error.isAccess: await lose()
            case .failure(let error):
                guard !hasUnsavedEdits else { return }
                analysis?.cancel()
                state = .failed(error.message)
                (validator, failure, syntaxError, sync, editor, unavailable) = (nil, nil, nil, nil, nil, nil)
                onChange?()
            case .success(let contents):
                encoding = contents.encoding
                isReadOnly = !contents.isWritable || webAddress != nil
                // It's another file in the same place, which the watcher doesn't know of.
                if unavailable != nil { watch() }
                unavailable = nil
                // The file may have been replaced, and then the old bookmark can't follow it.
                refreshLink()
                read(contents.text)
                if hasUnsavedEdits { saveSoon() }
            }
        }
    }

    // MARK: Following the file

    private func watch() {
        guard let url else { return }
        watcher?.stop()
        watcher = FileWatcher(url: url) { [weak self] change in
            switch change {
            case .contents: self?.load()
            case .moved(let new): self?.moved(to: new)
            }
        }
    }

    /// Checks whether the file went missing or came back, in case nothing said so.
    func look() {
        guard let url else { return }
        if unavailable != nil || !url.exists { load() }
    }

    private func moved(to new: URL) {
        guard new.isInTrash else {
            follow(to: new, isWatched: true)
            load()
            return
        }
        Task { await lose() }
    }

    private func follow(to new: URL, isWatched: Bool = false) {
        url = new
        name = SchemaDownloads.shared.download(at: new)?.name ?? new.lastPathComponent
        if new.startAccessingSecurityScopedResource() {
            accessed?.stopAccessingSecurityScopedResource()
            accessed = new
        }
        if !isWatched { watch() }
        refreshLink()
        remember()
    }

    private func refreshLink() {
        guard let url, link != nil else { return }
        link?.path = url.stableFilePath
        if let bookmark = DocumentMemory.bookmark(for: url) { link?.bookmark = bookmark }
    }

    private func remember() {
        guard let link, let documentURL else { return }
        DocumentMemory.update(documentURL) { $0.schema = .file(link) }
    }

    /// Goes on with what was last read from the file, or with the copy that was kept of it.
    private func lose() async {
        let isNew = unavailable == nil
        let isGone = url?.exists != true
        let message = isGone ? String(localized: "“\(name)” can’t be found.") : String(localized: "Bracket doesn’t have permission to read “\(name)”.")
        // Before anything else, so the copy isn't taken for the file.
        unavailable = message
        // Without a date, the copy that's there is of another schema.
        if sync == nil, link?.copied != nil, let documentURL, let copy = await DocumentMemory.copy(for: documentURL) {
            guard unavailable != nil else { return }
            start(with: copy)
        }
        // Edits that were already made can go on, and be saved somewhere else.
        if !hasUnsavedEdits { isReadOnly = true }
        if sync == nil {
            state = .failed(message)
            onChange?()
        }
        if isNew { onLoss?() }
    }

    /// Keeps a copy of the schema as it is in the file.
    private func keepCopy() {
        guard link != nil, unavailable == nil, syntaxError == nil, !hasUnsavedEdits, document != nil, let documentURL, let text = sync?.saved else { return }
        Task {
            guard await DocumentMemory.keepCopy(text, for: documentURL), documentURL == self.documentURL else { return }
            link?.copied = .now
            remember()
        }
    }

    private func read(_ text: SourceText) {
        guard var sync else {
            start(with: text)
            return
        }
        let current = editor.map { SourceText($0.text) } ?? sync.saved
        let outcome = sync.fileChanged(to: text, editing: current)
        self.sync = sync
        conflict = outcome == .conflict ? text : nil
        if outcome == .reload { start(with: text) }
    }

    /// Takes on text that isn't an edit.
    private func start(with text: SourceText) {
        sync = FileSync(saved: text)
        savedRevision = revision
        conflict = nil
        let canEdit = text.count <= Limits.editorSize && text.longestLine <= Limits.editorLine
        if !canEdit {
            editor = nil
        } else if let editor {
            editor.load(text.string)
        } else {
            let editor = EditorModel(text: text.string)
            editor.onChange = { [weak self] in self?.textChanged() }
            editor.source = EditorSource(
                schema: { [weak self] in self?.document?.dialect.isSupported == false || self?.isReadOnly == true ? nil : .standard },
                fixes: { [weak self] in self?.fixes(for: $0) ?? [] },
                apply: { [weak self] in self?.apply($0) },
                isReference: { [weak self] in self?.isReference($0) == true },
                follow: { [weak self] in self?.follow($0) })
            self.editor = editor
        }
        analyze(canEdit ? nil : text)
    }

    /// Whether ``document`` is of the text as it is now.
    var isCurrent: Bool { syntaxError == nil && document != nil && analyzedRevision == revision }

    /// Shows a place in the schema, in its outline and its text. Before it's been read, once it has.
    func reveal(_ node: JSONTree.Node, arrival: Arrival = .jump) {
        guard let document, let outline, isCurrent else {
            waitingReveal = (node, arrival)
            return
        }
        guard node < document.main.count else { return }
        outline.reveal(node)
        editor?.show(document.main.source.utf16Range(of: document.main.nameRange(node)), selects: false, arrival: arrival)
    }

    /// Drafts it again, replacing any edits.
    func replaceDraft(_ text: String) {
        isEdited = false
        start(with: SourceText(text))
    }

    private func textChanged() {
        revision += 1
        if !isEdited { isEdited = true }
        analyze(delay: .milliseconds(250))
        saveSoon()
    }

    /// Prepares the validator again, for a setting that changed.
    func revalidate() { analyze(editor == nil ? document?.main.source : nil) }

    /// - Parameter text: `nil` for the editor's.
    private func analyze(_ text: SourceText? = nil, delay: Duration = .zero) {
        analysis?.cancel()
        let checksFormats = Preferences.checksFormats
        analysis = Task {
            if delay > .zero { guard (try? await Task.sleep(for: delay)) != nil else { return } }
            let revision = revision
            guard let text = text ?? editor.map({ SourceText($0.text) }) else { return }
            let result = await Self.parse(text)
            guard let result, !Task.isCancelled else { return }
            switch result {
            case .failure(let error):
                let message = String(localized: "Line \(error.line) of the schema: \(error.message)")
                editor?.setMarks([EditorMark(range: text.utf16Range(of: error.range), severity: .error, message: error.message, fix: error.fix)])
                syntaxError = message
                if document == nil { state = .failed(message) }
                return
            case .success(let tree):
                guard let document = try? await files.collect(part(tree)), !Task.isCancelled else { return }
                let problems = (try? await SchemaValidator.check(document))?.problems ?? []
                var prepared: SchemaValidator?
                var failure: SchemaValidator.Failure?
                do {
                    prepared = try await SchemaValidator(document: document, checksFormats: checksFormats)
                } catch let error as SchemaValidator.Failure {
                    failure = error
                } catch {
                    guard !Task.isCancelled else { return }
                    state = .failed(error.localizedDescription)
                    (validator, self.failure, syntaxError) = (nil, nil, nil)
                    onChange?()
                    return
                }
                guard !Task.isCancelled else { return }
                files.adopt(document)
                editor?.setStructure(document.main)
                editor?.setMarks(problems.map { EditorMark(range: text.utf16Range(of: $0.range), severity: .error, message: $0.message, problem: $0) })
                (validator, self.failure, syntaxError) = (prepared, failure, nil)
                state = .ready(document)
                analyzedRevision = revision
                keepCopy()
                if let outline { outline.update(document) } else { outline = SchemaOutlineModel(document) }
                if let (node, arrival) = waitingReveal {
                    waitingReveal = nil
                    reveal(node, arrival: arrival)
                }
                onChange?()
            }
        }
    }

    /// The schema's own file, for finding the others by.
    private func part(_ tree: JSONTree) -> SchemaPart {
        if let webAddress { return SchemaPart(address: webAddress, file: url, isDownloaded: true, tree: tree) }
        // A draft goes by where it would be saved, so it can refer to files that are there.
        let file = url ?? (isBuiltIn ? original : documentURL?.deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory))
        return SchemaPart(address: file?.standardizedFileURL ?? SchemaPart.unnamed, file: file, tree: tree)
    }

    // MARK: Editing

    /// Whether Format and the like would do something.
    var canFormat: Bool { editor != nil && syntaxError == nil && document != nil && !isReadOnly }

    func format(_ style: JSONFormatter.Style?, sortsKeys: Bool, name: String) {
        guard canFormat, let editor else {
            Platform.beep()
            return
        }
        let text = SourceText(editor.text)
        let revision = revision
        Task {
            guard let formatted = await Self.format(text, style, sortsKeys: sortsKeys), revision == self.revision, formatted != text,
                formatted.longestLine <= Limits.editorLine
            else { return }
            editor.replace(NSRange(location: 0, length: editor.length), with: formatted.string, name: name)
        }
    }

    private func fixes(for problem: Problem) -> [Fix] {
        guard !isReadOnly, let editor, let tree = document?.main, tree.source == SourceText(editor.text) else { return [] }
        return Fixer.fixes(for: problem, in: tree, schema: nil, indent: Preferences.indent)
    }

    private func apply(_ fix: Fix) {
        guard !isReadOnly, let editor else { return }
        editor.replace(SourceText(editor.text).utf16Range(of: fix.edit.range), with: fix.edit.replacement, name: String(localized: "Fix"))
    }

    // MARK: Saving

    private static let saveDelay = Duration.seconds(1)
    /// Schemas with changes that aren't written yet, for quitting to wait for.
    private static var unsaved: [ObjectIdentifier: AttachedSchema] = [:]

    static var hasUnsaved: Bool { !unsaved.isEmpty }

    static func saveAll() async {
        for schema in unsaved.values { await schema.finish() }
    }

    private func saveSoon() {
        Self.unsaved[ObjectIdentifier(self)] = self
        pause?.cancel()
        pause = Task {
            guard (try? await Task.sleep(for: Self.saveDelay)) != nil else { return }
            await save()
        }
    }

    /// Writes the text if it changed, after any save that's already under way.
    func save() async {
        pause?.cancel()
        let previous = saving
        let task = Task {
            await previous?.value
            await write()
        }
        saving = task
        await task.value
    }

    private func write() async {
        guard revision != savedRevision, conflict == nil, unavailable == nil, !isReadOnly, let editor, let sync else {
            if revision == savedRevision { Self.unsaved[ObjectIdentifier(self)] = nil }
            return
        }
        guard let url else {
            keepDraft()
            return
        }
        editor.didSave()
        let revision = revision
        let text = SourceText(editor.text)
        switch await Self.write(text, encoding: encoding, to: url, over: sync, presenter: watcher) {
        case .success(nil):
            self.sync?.didSave(text)
            savedRevision = revision
            saveError = nil
            keepCopy()
            if revision == self.revision { Self.unsaved[ObjectIdentifier(self)] = nil }
        case .success(let changed?): read(changed)
        case .failure(let error): saveError = error.message
        }
    }

    /// Saves for the last time. Edits that can't go in the file are kept with the document as a draft.
    private func finish() async {
        await save()
        guard !isDraft, revision != savedRevision, let documentURL, let text else { return }
        DocumentMemory.keepDraft(text, isEdited: true, for: documentURL)
    }

    /// Keeps a draft on the device with its document, to be there when the document is next opened.
    private func keepDraft() {
        guard isDraft, let documentURL, let text = draft?.string ?? text else { return }
        editor?.didSave()
        DocumentMemory.keepDraft(text, isEdited: isEdited, for: documentURL)
        savedRevision = revision
        Self.unsaved[ObjectIdentifier(self)] = nil
    }

    private func saveInBackground() {
        guard revision != savedRevision else { return }
        #if os(macOS) || VIEW_JSON
        Task { await save() }
        #else
        let activity = UIApplication.shared.beginBackgroundTask()
        Task {
            await save()
            UIApplication.shared.endBackgroundTask(activity)
        }
        #endif
    }

    /// Settles a conflict with the text here, replacing the file's.
    func keepMine() {
        guard let conflict else { return }
        sync?.didSave(conflict)
        self.conflict = nil
        Task { await save() }
    }

    /// Settles a conflict with the file's text, replacing the edits here.
    func useFile() {
        guard let conflict else { return }
        start(with: conflict)
    }

    /// Stops using the schema, once what was edited is saved.
    ///
    /// - Parameter isDetaching: Whether the document no longer uses it. A draft is then discarded.
    func close(isDetaching: Bool) {
        analysis?.cancel()
        reading?.cancel()
        pause?.cancel()
        (onChange, onLoss) = (nil, nil)
        files.close()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if isDetaching { documentURL = nil }
        Task {
            await finish()
            Self.unsaved[ObjectIdentifier(self)] = nil
            watcher?.stop()
            watcher = nil
            accessed?.stopAccessingSecurityScopedResource()
            accessed = nil
        }
    }

    // MARK: Off the main actor

    nonisolated private struct FileError: Error {
        var message: String
        /// Whether the file is missing or can't be read, rather than read and not understood.
        var isAccess = false
    }

    nonisolated private struct Contents: Sendable {
        var text: SourceText
        var encoding: FileEncoding
        var isWritable: Bool
    }

    @concurrent
    private static func read(_ url: URL) async -> Result<Contents, FileError> {
        do {
            guard let decoded = FileEncoding.decode(try Data(contentsOf: url)) else {
                return .failure(FileError(message: String(localized: "“\(url.lastPathComponent)” isn’t text.")))
            }
            let isWritable = FileManager.default.isWritableFile(atPath: url.path(percentEncoded: false))
            return .success(Contents(text: decoded.text, encoding: decoded.encoding, isWritable: isWritable))
        } catch {
            return .failure(FileError(message: error.localizedDescription, isAccess: true))
        }
    }

    /// Writes the text unless the file changed since it was read. Returns what's in the file if so.
    @concurrent
    private static func write(
        _ text: SourceText, encoding: FileEncoding, to url: URL, over sync: FileSync, presenter: FileWatcher?
    ) async -> Result<SourceText?, FileError> {
        var result = Result<SourceText?, FileError>.success(nil)
        var coordinationError: NSError?
        // As the watcher, so it isn't told about this change.
        NSFileCoordinator(filePresenter: presenter).coordinate(writingItemAt: url, error: &coordinationError) { url in
            do {
                if let data = try? Data(contentsOf: url), let (current, _) = FileEncoding.decode(data), !sync.canReplace(current) {
                    result = .success(current)
                    return
                }
                try encoding.encode(text).write(to: url)
            } catch {
                result = .failure(FileError(message: error.localizedDescription))
            }
        }
        if let coordinationError { return .failure(FileError(message: coordinationError.localizedDescription)) }
        return result
    }

    @concurrent
    private static func parse(_ text: SourceText) async -> Result<JSONTree, JSONSyntaxError>? {
        do {
            return .success(try JSONTree.parse(text))
        } catch let error as JSONSyntaxError {
            return .failure(error)
        } catch {
            return nil
        }
    }

    @concurrent
    private static func format(_ text: SourceText, _ style: JSONFormatter.Style?, sortsKeys: Bool) async -> SourceText? {
        guard let tree = try? JSONTree.parse(text) else { return nil }
        return try? JSONFormatter(style: style ?? JSONFormatter.Style.matching(tree), sortsKeys: sortsKeys).format(tree)
    }
}

extension JSONFormatter.Style {
    /// Keeps text that's on one line on one line.
    nonisolated static func matching(_ tree: JSONTree) -> JSONFormatter.Style {
        tree.source.bytes.contains(0x0A) || tree.count == 1 ? .pretty(Preferences.indent) : .minified
    }
}

/// A draft, for saving as a file.
nonisolated struct SchemaFile: Transferable {
    var text: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { Data($0.text.utf8) }
    }
}
