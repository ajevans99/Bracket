import BracketCore
import Foundation
import Observation
import Synchronization

/// Reads the files that schemas refer to, where Bracket is allowed to.
nonisolated struct SchemaReader: SchemaSource {
    /// Files that are being edited, as they are in Bracket, by their paths.
    var open: [String: JSONTree]

    private struct Entry {
        var date: Date
        var size: Int
        var contents: SchemaFileContents
        var used: ContinuousClock.Instant
    }

    private static let sizeLimit = min(20_000_000, Limits.schemaSize)
    #if VIEW_JSON
    // Nothing is typed there, so nothing is read again.
    private static let cacheLimit = 0
    #else
    private static let cacheLimit = 300
    #endif
    /// What was read before, as long as the file is the same. A schema is read again after each pause in typing.
    private static let cache = Mutex<[String: Entry]>([:])

    @concurrent
    func read(_ file: URL) async -> SchemaFileContents {
        let path = file.stableFilePath
        if let tree = open[path] { return .tree(tree) }
        // Starts using the folders someone allowed.
        _ = FolderAccess.shared.folders
        let isAllowed = !LaunchOptions.asksForFolders || FolderAccess.shared.covers(file)
        guard file.isReadable, isAllowed else {
            if file.exists { return .noPermission(isThere: true) }
            #if !os(macOS)
            // Files outside of Bracket's folder can't be seen at all.
            if !FolderAccess.shared.covers(file) { return .noPermission(isThere: false) }
            #endif
            return .absent
        }
        // A new URL, because one remembers what its file was like.
        let values = try? URL(filePath: file.path(percentEncoded: false)).resourceValues(forKeys: [
            .isRegularFileKey, .contentModificationDateKey, .fileSizeKey,
        ])
        guard let values, values.isRegularFile == true, let date = values.contentModificationDate, let size = values.fileSize else { return .absent }
        let known = Self.cache.withLock { cache in
            cache[path]?.used = .now
            return cache[path]
        }
        if let known, known.date == date, known.size == size { return known.contents }
        let contents = Self.parse(file, size: size)
        Self.cache.withLock { cache in
            cache[path] = Entry(date: date, size: size, contents: contents, used: .now)
            if cache.count > Self.cacheLimit, let oldest = cache.min(by: { $0.value.used < $1.value.used })?.key { cache[oldest] = nil }
        }
        return contents
    }

    private static func parse(_ file: URL, size: Int) -> SchemaFileContents {
        guard size <= sizeLimit else { return .unusable(reason: String(localized: "It’s over \(sizeLimit.formatted(.byteCount(style: .file))).")) }
        guard let data = try? Data(contentsOf: file) else { return .noPermission(isThere: true) }
        guard let text = FileEncoding.decode(data)?.text else { return .unusable(reason: String(localized: "It isn’t text.")) }
        do {
            return .tree(try JSONTree.parse(text))
        } catch let error as JSONSyntaxError {
            return .unusable(reason: String(localized: "Line \(error.line): \(error.message)"))
        } catch {
            return .absent
        }
    }

    @concurrent
    func downloaded(_ address: URL) async -> (tree: JSONTree, file: URL)? {
        guard let file = SchemaDownloads.shared.download(of: address)?.file, case .tree(let tree) = await read(file) else { return nil }
        return (tree, file)
    }

    private static let searchLimit = 500

    @concurrent
    func files(around file: URL) async -> [String: URL] {
        guard FolderAccess.shared.covers(file) else { return [:] }
        let files = FileManager.default.enumerator(
            at: file.deletingLastPathComponent(), includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var found: [String: URL] = [:]
        var (seen, count) = (0, 0)
        while let file = files?.nextObject() as? URL, seen < Self.searchLimit * 20, count < Self.searchLimit, !Task.isCancelled {
            seen += 1
            if file.lastPathComponent == "node_modules" { files?.skipDescendants() }
            guard ["json", "jsonschema"].contains(file.pathExtension.lowercased()), let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
                size <= 1_000_000, case .tree(let tree) = await read(file)
            else { continue }
            count += 1
            guard let id = tree.child(JSONTree.root, key: "$id").flatMap(tree.string).flatMap({ URL(string: $0) }), id.scheme != nil else { continue }
            let key = SchemaLocator.key(id)
            if found[key] == nil { found[key] = file }
        }
        return found
    }
}

/// The other files that a schema is in: which there are, which are missing, and when they change.
@Observable
final class SchemaFiles {
    struct Item: Identifiable, Equatable {
        enum Kind: Equatable {
            case file(URL)
            /// A copy of the one on the web that `address` is of.
            case download(URL)
            case missing(MissingPart)
        }

        var address: URL
        var name: String
        var kind: Kind
        var id: URL { address }
    }

    private(set) var items: [Item] = []
    /// The addresses that are being downloaded.
    private(set) var downloading: Set<URL> = []

    /// The files that Bracket needs permission to read.
    var blocked: [URL] { items.compactMap { if case .missing(.needsPermission(let file)) = $0.kind { file } else { nil } } }

    /// The folder that has all of the schema's files in it, to ask for all of them at once.
    var folderToAllow: URL? {
        let folders = (blocked + [main?.file].compactMap(\.self)).map { $0.standardizedFileURL.deletingLastPathComponent() }
        guard var common = folders.first?.pathComponents else { return nil }
        for folder in folders { common = zip(common, folder.pathComponents).prefix { $0 == $1 }.map(\.0) }
        // Not a whole disk or everyone's folders.
        guard common.count > 3 else { return blocked.first?.deletingLastPathComponent() }
        return URL(filePath: "/" + common.dropFirst().joined(separator: "/"), directoryHint: .isDirectory)
    }

    /// Called when a file changes, or there's another.
    @ObservationIgnored var onChange: (() -> Void)?
    /// Files that are being edited, as they are in Bracket.
    @ObservationIgnored var open: () -> [String: JSONTree] = { [:] }
    @ObservationIgnored private var main: SchemaPart?
    @ObservationIgnored private var watchers: [URL: FileWatcher] = [:]
    /// When each file was last changed, as far as is known.
    @ObservationIgnored private var dates: [URL: Date] = [:]
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    init() {
        for name in [Notification.Name.foldersChanged, .downloadsChanged] {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.lookAgain() }
                })
        }
    }

    /// Finds the files a schema is in. Call ``adopt(_:)`` with the result if it's still wanted.
    ///
    /// - Throws: Only `CancellationError`.
    func collect(_ main: SchemaPart) async throws -> SchemaDocument {
        self.main = main
        return try await Self.collect(main, SchemaReader(open: open()))
    }

    @concurrent
    private static func collect(_ main: SchemaPart, _ reader: SchemaReader) async throws -> SchemaDocument {
        try await SchemaCollector.collect(main, from: reader, sizeLimit: Limits.schemaSize)
    }

    /// Lists a schema's files, and starts watching them.
    func adopt(_ document: SchemaDocument) {
        var items = document.parts.dropFirst().map { part in
            Item(
                address: part.address, name: part.name,
                kind: part.isDownloaded ? .download(part.address) : part.file.map(Item.Kind.file) ?? .missing(.notFound(name: part.name)))
        }
        items += document.missingParts.map { address, reason in
            let reason = reason ?? .notFound(name: SchemaPart.name(of: address))
            return Item(address: address, name: reason.name, kind: .missing(reason))
        }
        // Two with the same name are told apart by the folders they're in.
        let count = Dictionary(items.map { ($0.name, 1) }, uniquingKeysWith: +)
        for index in items.indices where count[items[index].name, default: 1] > 1 {
            let components = items[index].address.pathComponents.filter { $0 != "/" }
            if components.count > 1 { items[index].name = components.suffix(2).joined(separator: "/") }
        }
        if items != self.items { self.items = items }
        let files = Set(items.compactMap { if case .file(let url) = $0.kind { url } else { nil } })
        dates = Dictionary(uniqueKeysWithValues: files.compactMap { url in Self.date(of: url).map { (url, $0) } })
        for (url, watcher) in watchers where !files.contains(url) {
            watcher.stop()
            watchers[url] = nil
        }
        for url in files where watchers[url] == nil { watchers[url] = FileWatcher(url: url) { [weak self] _ in self?.onChange?() } }
    }

    /// Finds the files again, because which can be read changed.
    private func lookAgain() { if !items.isEmpty { onChange?() } }

    /// Finds the files again if one was missing, or is now, or changed. Some tools don't tell anyone.
    func look() {
        let isWanted = items.contains { item in
            switch item.kind {
            case .missing(.web), .download: false
            case .missing: true
            case .file(let url): Self.date(of: url) != dates[url]
            }
        }
        if isWanted { onChange?() }
    }

    private static func date(of file: URL) -> Date? {
        // A new URL, because one remembers what its file was like.
        try? URL(filePath: file.path(percentEncoded: false)).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    func close() {
        for watcher in watchers.values { watcher.stop() }
        watchers = [:]
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        onChange = nil
    }

    /// The most files that one click downloads.
    private static let downloadLimit = 200

    /// Downloads a file, and any others the schema needs from the same site.
    ///
    /// - Returns: What went wrong, if something did.
    func download(_ address: URL) async -> String? {
        guard downloading.isEmpty else { return nil }
        defer { downloading = [] }
        return await Self.download(address, for: main, SchemaReader(open: open())) { [weak self] in self?.downloading.insert($0) }
    }

    /// - Parameters:
    ///   - main: The schema that needs it, or `nil` if it's the one at `address`.
    ///   - onStart: Called with each address that's downloaded.
    static func download(_ address: URL, for main: SchemaPart?, _ reader: SchemaReader, onStart: (URL) -> Void = { _ in }) async -> String? {
        guard let host = address.host() else { return nil }
        defer { NotificationCenter.default.post(name: .downloadsChanged, object: nil) }
        var main = main
        var waiting = [address]
        var tried: Set<URL> = []
        var failure: String?
        while let next = waiting.popLast(), tried.count < downloadLimit {
            guard tried.insert(next).inserted else { continue }
            onStart(next)
            do {
                let download = try await SchemaDownloads.shared.fetch(next)
                if main == nil, case .tree(let tree) = await reader.read(download.file) {
                    main = SchemaPart(address: address, file: download.file, isDownloaded: true, tree: tree)
                }
            } catch {
                failure = failure ?? String(localized: "Couldn’t download “\(SchemaPart.name(of: next))”. \(error.localizedDescription)")
                // Without a connection the rest won't come either.
                if error is URLError { break }
            }
            guard waiting.isEmpty, let main, let document = try? await collect(main, reader) else { continue }
            waiting = document.missingParts.compactMap { part in
                guard case .web(let address)? = part.reason, let other = address.host(), SchemaLocator.isSameSite(host, other), !tried.contains(address) else {
                    return nil
                }
                return address
            }
        }
        return failure
    }
}
