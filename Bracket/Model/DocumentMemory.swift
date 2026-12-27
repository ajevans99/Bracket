import BracketCore
import Foundation

/// Remembers each document's schema and what its window showed, so it opens the way it was left.
///
/// It's all in one record for each document, on this device. Beside the records are drafts of schemas
/// that aren't in files of their own, and copies of the schemas that are, for when those go missing.
enum DocumentMemory {
    private static let folder = SharedFolder.url
    private static let file = folder.appending(path: "Documents.plist")
    private static let drafts = folder.appending(path: "Schema Drafts", directoryHint: .isDirectory)
    private static let copies = folder.appending(path: "Schema Copies", directoryHint: .isDirectory)

    private static var records: DocumentRecords = load()

    private static func load() -> DocumentRecords {
        if let data = try? Data(contentsOf: file), let records = try? PropertyListDecoder().decode(DocumentRecords.self, from: data) { return records }
        return EarlierMemory.records()
    }

    private static func save() {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try encoder.encode(records).write(to: file, options: .atomic)
            EarlierMemory.forget()
        } catch {}
    }

    // MARK: Records

    static func record(for document: URL) -> DocumentRecord? {
        records.record(at: document.stableFilePath) {
            URL(stableFilePath: $0).exists
        } resolve: {
            resolve($0, forAccess: false)?.stableFilePath
        }
    }

    /// Changes a document's record, making one if there isn't one.
    ///
    /// - Parameter refreshes: Whether to make a new bookmark, for a file that was opened or saved.
    static func update(_ document: URL, refreshes: Bool = false, _ change: (inout DocumentRecord) -> Void) {
        let old = record(for: document)
        var record = old ?? DocumentRecord(path: document.stableFilePath)
        record.path = document.stableFilePath
        record.used = .now
        if refreshes || record.bookmark == nil { record.bookmark = (try? document.bookmarkData()) ?? record.bookmark }
        change(&record)
        let removed = records.save(record)
        save()
        if case .draft(let name, _) = old?.schema {
            if case .draft(name, _) = record.schema {} else { delete(drafts.appending(path: name)) }
        }
        if case .file = record.schema {} else { delete(copy(of: record)) }
        discard(removed)
    }

    /// The document is somewhere else now.
    static func move(_ document: URL, to new: URL) {
        guard var record = record(for: document) else { return }
        record.path = new.stableFilePath
        discard(records.save(record))
        save()
    }

    /// Forgets a document that's gone, when a new one takes its place.
    static func forget(_ document: URL) {
        let removed = records.remove(at: document.stableFilePath)
        guard !removed.isEmpty else { return }
        discard(removed)
        save()
    }

    private static func discard(_ removed: [DocumentRecord]) {
        for record in removed {
            if case .draft(let name, _) = record.schema { delete(drafts.appending(path: name)) }
            delete(copy(of: record))
        }
    }

    private static func delete(_ url: URL) { try? FileManager.default.removeItem(at: url) }

    // MARK: Schemas in files

    static func link(to schema: URL, isAutomatic: Bool = false, named: String? = nil) -> DocumentRecord.SchemaLink {
        DocumentRecord.SchemaLink(path: schema.stableFilePath, bookmark: bookmark(for: schema), isAutomatic: isAutomatic, named: named)
    }

    /// Where a schema is now, or `nil` if it's gone.
    static func locate(_ link: DocumentRecord.SchemaLink) -> URL? {
        // Starts using the folders someone allowed.
        _ = FolderAccess.shared.folders
        let known = URL(stableFilePath: link.path)
        let resolved = link.bookmark.flatMap { resolve($0, forAccess: true) }.flatMap { $0.exists && !$0.isInTrash ? $0 : nil }
        // A file in the same place is the one that's meant, unless only the bookmark can open it.
        if let resolved, resolved.stableFilePath == link.path || !known.isReadable { return resolved }
        return known.exists ? known : nil
    }

    static func bookmark(for schema: URL) -> Data? {
        #if os(macOS)
        try? schema.bookmarkData(options: .withSecurityScope)
        #else
        try? schema.bookmarkData()
        #endif
    }

    private static func resolve(_ bookmark: Data, forAccess: Bool) -> URL? {
        var isStale = false
        var options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
        #if os(macOS)
        if forAccess { options.insert(.withSecurityScope) }
        #else
        if !forAccess { options.insert(.withoutImplicitStartAccessing) }
        #endif
        return try? URL(resolvingBookmarkData: bookmark, options: options, bookmarkDataIsStale: &isStale)
    }

    // MARK: Copies of schemas

    /// Schemas are rarely near this, and there can be a copy for each document.
    private static let copyLimit = 1_000_000

    private static func copy(of record: DocumentRecord) -> URL { copies.appending(path: "\(record.id.uuidString).json") }

    /// Keeps a schema's text, to validate with if its file goes missing. Returns whether it did.
    static func keepCopy(_ text: SourceText, for document: URL) async -> Bool {
        guard text.count <= copyLimit, let record = record(for: document) else { return false }
        return await write(text, to: copy(of: record))
    }

    static func copy(for document: URL) async -> SourceText? {
        guard let record = record(for: document) else { return nil }
        return await read(copy(of: record))
    }

    @concurrent
    private static func write(_ text: SourceText, to url: URL) async -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.bytes).write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    @concurrent
    private static func read(_ url: URL) async -> SourceText? {
        (try? Data(contentsOf: url)).flatMap(FileEncoding.decode)?.text
    }

    // MARK: Schemas that documents use

    /// A schema that a document uses, for View JSON.
    nonisolated struct KnownSchema: Identifiable, Sendable, Hashable {
        var name: String
        /// Where it is, or where a draft would be saved. Unless it's a download, View JSON can't read it.
        var file: URL
        /// The draft, or a copy of what's in the file.
        var copy: URL?
        var readable: URL { copy ?? file }
        var id: URL { readable }
    }

    /// The schemas that documents use, the last used first. It reads what's on disk, because View JSON
    /// can stay around while the app changes it.
    static func knownSchemas() -> [KnownSchema] {
        load().withSchemas.compactMap { record in
            guard let name = record.schemaName else { return nil }
            switch record.schema {
            case .file(let link)?:
                let file = URL(stableFilePath: link.path)
                guard SchemaDownloads.holds(file) else { return KnownSchema(name: name, file: file, copy: copy(of: record)) }
                return SchemaDownloads.shared.download(at: file).map { KnownSchema(name: $0.name, file: file) }
            case .draft(let draft, _)?:
                let folder = URL(stableFilePath: record.path).deletingLastPathComponent()
                return KnownSchema(name: name, file: folder.appending(path: name, directoryHint: .notDirectory), copy: drafts.appending(path: draft))
            case .detached?, nil: return nil
            }
        }
    }

    // MARK: Drafts

    static func draft(_ name: String) -> String? { try? String(contentsOf: drafts.appending(path: name), encoding: .utf8) }

    static func keepDraft(_ text: String, isEdited: Bool, for document: URL) {
        var name = "\(UUID().uuidString).json"
        if case .draft(let old, _) = record(for: document)?.schema { name = old }
        do {
            try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: drafts.appending(path: name), options: .atomic)
        } catch {
            return
        }
        update(document) { $0.schema = .draft(name, isEdited: isEdited) }
    }
}

/// What Bracket 1.0 remembered: only schemas, by where their documents were.
private enum EarlierMemory {
    private static let key = "AttachedSchemas"

    private struct Entry: Decodable {
        var bookmark: Data?
        var draft: String?
        var isEdited: Bool?
        var used: Date
    }

    static func records() -> DocumentRecords {
        var records = DocumentRecords()
        let entries = UserDefaults.standard.data(forKey: key).flatMap { try? PropertyListDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        for (path, entry) in entries {
            var schema: DocumentRecord.Schema?
            if let draft = entry.draft {
                schema = .draft(draft, isEdited: entry.isEdited ?? true)
            } else if let bookmark = entry.bookmark {
                // Bookmarks know where the file was, so it has a name even if it's gone.
                let known = URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: bookmark)?.path
                schema = .file(DocumentRecord.SchemaLink(path: known.map { URL(filePath: $0).stableFilePath } ?? "schema.json", bookmark: bookmark))
            }
            _ = records.save(DocumentRecord(path: path, used: entry.used, schema: schema))
        }
        return records
    }

    static func forget() { UserDefaults.standard.removeObject(forKey: key) }
}
