import BracketCore
import Foundation
import Observation

/// The schema a document is validated with: a file, read again whenever it changes, or a draft that
/// hasn't been saved.
@Observable
final class AttachedSchema: Identifiable {
    enum State {
        case loading
        case ready(SchemaDocument)
        case failed(String)
    }

    let url: URL?
    let name: String
    private(set) var state = State.loading
    private(set) var validator: SchemaValidator?
    /// Why it can't validate, though it can be read.
    private(set) var failure: SchemaValidator.Failure?
    private(set) var outline: SchemaOutlineModel?
    /// Called when there's a new validator, or no longer one.
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var draft: SourceText?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var watcher: FileWatcher?
    @ObservationIgnored private var hasAccess = false

    init(url: URL) {
        self.url = url
        name = url.lastPathComponent
        hasAccess = url.startAccessingSecurityScopedResource()
        watcher = FileWatcher(url: url) { [weak self] in self?.load() }
    }

    init(draft: String, name: String) {
        url = nil
        self.name = name
        self.draft = SourceText(draft)
    }

    var document: SchemaDocument? {
        if case .ready(let document) = state { document } else { nil }
    }

    /// What to say about the schema instead of validating with it.
    var message: String? {
        if case .failed(let message) = state { return message }
        return failure?.localizedDescription
    }

    func load() {
        task?.cancel()
        let url = url
        let draft = draft
        let checksFormats = Preferences.checksFormats
        task = Task {
            let result = await Self.read(url: url, draft: draft)
            guard !Task.isCancelled else { return }
            switch result {
            case .failure(let error):
                state = .failed(error.message)
                validator = nil
                failure = nil
            case .success(let document):
                do {
                    let prepared = try await SchemaValidator(document: document, checksFormats: checksFormats)
                    guard !Task.isCancelled else { return }
                    (validator, failure) = (prepared, nil)
                } catch let error as SchemaValidator.Failure {
                    guard !Task.isCancelled else { return }
                    (validator, failure) = (nil, error)
                } catch {
                    guard !Task.isCancelled else { return }
                    state = .failed(error.localizedDescription)
                    validator = nil
                    onChange?()
                    return
                }
                state = .ready(document)
                if let outline { outline.update(document) } else { outline = SchemaOutlineModel(document) }
            }
            onChange?()
        }
    }

    func close() {
        task?.cancel()
        watcher?.stop()
        watcher = nil
        if hasAccess { url?.stopAccessingSecurityScopedResource() }
        hasAccess = false
    }

    private struct ReadError: Error { var message: String }

    @concurrent
    private static func read(url: URL?, draft: SourceText?) async -> Result<SchemaDocument, ReadError> {
        do {
            var text = draft ?? .empty
            if let url {
                guard let decoded = FileEncoding.decode(try Data(contentsOf: url)) else {
                    return .failure(ReadError(message: String(localized: "“\(url.lastPathComponent)” isn’t text.")))
                }
                text = decoded.text
            }
            return .success(SchemaDocument(tree: try JSONTree.parse(text)))
        } catch let error as JSONSyntaxError {
            return .failure(ReadError(message: String(localized: "Line \(error.line): \(error.message)")))
        } catch {
            return .failure(ReadError(message: error.localizedDescription))
        }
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

/// Remembers which schema each document uses.
enum SchemaMemory {
    private static let key = "AttachedSchemas"
    private static let limit = 300

    private struct Entry: Codable {
        var bookmark: Data
        var used: Date
    }

    static func schemaURL(for document: URL) -> URL? {
        guard let entry = entries[document.stableFilePath] else { return nil }
        var isStale = false
        #if os(macOS)
        let url = try? URL(resolvingBookmarkData: entry.bookmark, options: .withSecurityScope, bookmarkDataIsStale: &isStale)
        #else
        let url = try? URL(resolvingBookmarkData: entry.bookmark, bookmarkDataIsStale: &isStale)
        #endif
        if isStale, let url, url.startAccessingSecurityScopedResource() {
            remember(url, for: document)
            url.stopAccessingSecurityScopedResource()
        }
        return url
    }

    static func remember(_ schema: URL?, for document: URL) {
        var entries = entries
        if let schema {
            #if os(macOS)
            let bookmark = try? schema.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
            #else
            let bookmark = try? schema.bookmarkData()
            #endif
            guard let bookmark else { return }
            entries[document.stableFilePath] = Entry(bookmark: bookmark, used: .now)
        } else {
            entries[document.stableFilePath] = nil
        }
        if entries.count > limit, let oldest = entries.min(by: { $0.value.used < $1.value.used })?.key { entries[oldest] = nil }
        UserDefaults.standard.set(try? PropertyListEncoder().encode(entries), forKey: key)
    }

    private static var entries: [String: Entry] {
        UserDefaults.standard.data(forKey: key).flatMap { try? PropertyListDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }
}
