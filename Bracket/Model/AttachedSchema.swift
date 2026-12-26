import BracketCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The schema a document is validated with: a file, or a draft that hasn't been saved as one.
///
/// It's edited in place. The document is validated again after each pause in typing, and the text is
/// saved after a longer one. A file that changes elsewhere is read again. If it was also edited here,
/// nothing is written until someone chooses which to keep.
@Observable
final class AttachedSchema: Identifiable {
    enum State {
        case loading
        case ready(SchemaDocument)
        case failed(String)
    }

    /// `nil` for a draft, and for a schema that comes with Bracket.
    let url: URL?
    let isBuiltIn: Bool
    let name: String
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
    /// The document a draft is kept with.
    @ObservationIgnored var documentURL: URL? { didSet { if isDraft, documentURL != oldValue { keepDraft() } } }

    @ObservationIgnored private var draft: SourceText?
    @ObservationIgnored private var sync: FileSync?
    @ObservationIgnored private var encoding = FileEncoding.utf8
    /// Counts edits, to tell whether what was saved is the latest.
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var savedRevision = 0
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var analysis: Task<Void, Never>?
    @ObservationIgnored private var pause: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var watcher: FileWatcher?
    @ObservationIgnored private var observer: (any NSObjectProtocol)?
    @ObservationIgnored private var hasAccess = false

    init(url: URL) {
        self.url = url
        isBuiltIn = false
        name = url.lastPathComponent
        hasAccess = url.startAccessingSecurityScopedResource()
        watcher = FileWatcher(url: url) { [weak self] in self?.load() }
        #if os(macOS)
        let leaving = NSApplication.didResignActiveNotification
        #else
        let leaving = UIApplication.didEnterBackgroundNotification
        #endif
        observer = NotificationCenter.default.addObserver(forName: leaving, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveInBackground() }
        }
    }

    /// - Parameter isEdited: Whether someone has worked on the draft since Bracket made it.
    init(draft: String, name: String, isEdited: Bool = false) {
        url = nil
        isBuiltIn = false
        self.name = name
        self.draft = SourceText(draft)
        self.isEdited = isEdited
    }

    /// A schema that comes with Bracket, to read and not change.
    init(builtIn text: String, name: String) {
        url = nil
        isBuiltIn = true
        self.name = name
        draft = SourceText(text)
        isReadOnly = true
    }

    var isDraft: Bool { url == nil && !isBuiltIn }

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
    var text: String? { editor?.text ?? document?.tree.source.string }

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
            let result = await Self.read(url)
            guard !Task.isCancelled else { return }
            switch result {
            case .failure(let error):
                // Edits outlive a file that goes missing.
                guard revision == savedRevision else { return }
                analysis?.cancel()
                state = .failed(error.message)
                (validator, failure, syntaxError, sync, editor) = (nil, nil, nil, nil, nil)
                onChange?()
            case .success(let contents):
                encoding = contents.encoding
                isReadOnly = !contents.isWritable
                read(contents.text)
            }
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
            self.editor = editor
        }
        analyze(canEdit ? nil : text)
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
    func revalidate() { analyze(editor == nil ? document?.tree.source : nil) }

    /// - Parameter text: `nil` for the editor's.
    private func analyze(_ text: SourceText? = nil, delay: Duration = .zero) {
        analysis?.cancel()
        let checksFormats = Preferences.checksFormats
        analysis = Task {
            if delay > .zero { guard (try? await Task.sleep(for: delay)) != nil else { return } }
            guard let text = text ?? editor.map({ SourceText($0.text) }) else { return }
            let result = await Self.parse(text)
            guard let result, !Task.isCancelled else { return }
            switch result {
            case .failure(let error):
                let message = String(localized: "Line \(error.line) of the schema: \(error.message)")
                editor?.setMarks([EditorMark(range: text.utf16Range(of: error.range), severity: .error, message: error.message)])
                syntaxError = message
                if document == nil { state = .failed(message) }
                return
            case .success(let document):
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
                editor?.setStructure(document.tree)
                editor?.setMarks(problems.map { EditorMark(range: text.utf16Range(of: $0.range), severity: .error, message: $0.message) })
                (validator, self.failure, syntaxError) = (prepared, failure, nil)
                state = .ready(document)
                if let outline { outline.update(document) } else { outline = SchemaOutlineModel(document) }
                onChange?()
            }
        }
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
        guard revision != savedRevision, conflict == nil, !isReadOnly, let editor, let sync else {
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
            if revision == self.revision { Self.unsaved[ObjectIdentifier(self)] = nil }
        case .success(let changed?): read(changed)
        case .failure(let error): saveError = error.message
        }
    }

    /// Saves for the last time. Edits that can't go in the file are kept with the document as a draft.
    private func finish() async {
        await save()
        guard !isDraft, revision != savedRevision, let documentURL, let text else { return }
        SchemaMemory.remember(draft: text, isEdited: true, for: documentURL)
    }

    /// Keeps a draft on the device with its document, to be there when the document is next opened.
    private func keepDraft() {
        guard isDraft, let documentURL, let text = draft?.string ?? text else { return }
        editor?.didSave()
        SchemaMemory.remember(draft: text, isEdited: isEdited, for: documentURL)
        savedRevision = revision
        Self.unsaved[ObjectIdentifier(self)] = nil
    }

    private func saveInBackground() {
        guard revision != savedRevision else { return }
        #if os(macOS)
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
        onChange = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if isDetaching { documentURL = nil }
        Task {
            await finish()
            Self.unsaved[ObjectIdentifier(self)] = nil
            watcher?.stop()
            watcher = nil
            if hasAccess { url?.stopAccessingSecurityScopedResource() }
            hasAccess = false
        }
    }

    // MARK: Off the main actor

    nonisolated private struct FileError: Error { var message: String }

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
            return .failure(FileError(message: error.localizedDescription))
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
    private static func parse(_ text: SourceText) async -> Result<SchemaDocument, JSONSyntaxError>? {
        do {
            return .success(SchemaDocument(tree: try JSONTree.parse(text)))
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

/// Says when another app, or another window, changes a file.
nonisolated final class FileWatcher: NSObject, NSFilePresenter, Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue.main
    private let onChange: @MainActor @Sendable () -> Void

    init(url: URL, onChange: @escaping @MainActor @Sendable () -> Void) {
        presentedItemURL = url
        self.onChange = onChange
        super.init()
        NSFileCoordinator.addFilePresenter(self)
    }

    func presentedItemDidChange() {
        let onChange = onChange
        Task { @MainActor in onChange() }
    }

    func stop() { NSFileCoordinator.removeFilePresenter(self) }
}

/// Remembers which schema each document uses, and keeps drafts that aren't in files of their own.
enum SchemaMemory {
    private static let key = "AttachedSchemas"
    private static let limit = 300

    enum Schema {
        case file(URL)
        case draft(String, isEdited: Bool)
    }

    private struct Entry: Codable {
        /// For a schema in a file.
        var bookmark: Data?
        /// The name of a draft's file in ``drafts``.
        var draft: String?
        var isEdited: Bool?
        var used: Date
    }

    private static let drafts = URL.applicationSupportDirectory.appending(path: "Schema Drafts", directoryHint: .isDirectory)

    static func schema(for document: URL) -> Schema? {
        guard let entry = entries[document.stableFilePath] else { return nil }
        if let draft = entry.draft {
            let text = try? String(contentsOf: drafts.appending(path: draft), encoding: .utf8)
            return text.map { .draft($0, isEdited: entry.isEdited ?? true) }
        }
        guard let bookmark = entry.bookmark else { return nil }
        var isStale = false
        #if os(macOS)
        let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, bookmarkDataIsStale: &isStale)
        #else
        let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale)
        #endif
        if isStale, let url, url.startAccessingSecurityScopedResource() {
            remember(url, for: document)
            url.stopAccessingSecurityScopedResource()
        }
        return url.map(Schema.file)
    }

    /// Remembers a schema in a file, or with `nil` that there isn't one.
    static func remember(_ schema: URL?, for document: URL) {
        var entry: Entry?
        if let schema {
            #if os(macOS)
            let bookmark = try? schema.bookmarkData(options: .withSecurityScope)
            #else
            let bookmark = try? schema.bookmarkData()
            #endif
            guard let bookmark else { return }
            entry = Entry(bookmark: bookmark, used: .now)
        }
        store(entry, for: document)
    }

    static func remember(draft text: String, isEdited: Bool, for document: URL) {
        let name = entries[document.stableFilePath]?.draft ?? "\(UUID().uuidString).json"
        do {
            try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: drafts.appending(path: name), options: .atomic)
        } catch {
            return
        }
        store(Entry(draft: name, isEdited: isEdited, used: .now), for: document)
    }

    private static func store(_ entry: Entry?, for document: URL) {
        var entries = entries
        let path = document.stableFilePath
        if let old = entries[path]?.draft, old != entry?.draft { try? FileManager.default.removeItem(at: drafts.appending(path: old)) }
        entries[path] = entry
        // Files can be attached again, and drafts can't, so drafts stay.
        if entries.count > limit, let oldest = entries.filter({ $0.value.draft == nil }).min(by: { $0.value.used < $1.value.used })?.key {
            entries[oldest] = nil
        }
        UserDefaults.standard.set(try? PropertyListEncoder().encode(entries), forKey: key)
    }

    private static var entries: [String: Entry] {
        UserDefaults.standard.data(forKey: key).flatMap { try? PropertyListDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }
}
