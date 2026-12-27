import SwiftUI
import Synchronization

extension Notification.Name {
    /// The folders Bracket can read changed.
    nonisolated static let foldersChanged = Notification.Name("FoldersChanged")
}

/// Folders someone let Bracket read, so it can find the schemas beside their documents.
///
/// Opening a document gives access to that one file. Each folder is remembered as a bookmark, and
/// stays accessible while Bracket runs.
nonisolated final class FolderAccess: Sendable {
    static let shared = FolderAccess()

    struct Folder: Identifiable, Hashable, Sendable {
        var url: URL
        var bookmark: Data
        var id: Data { bookmark }
    }

    @MainActor static func name(of folder: URL) -> String {
        #if !os(macOS)
        // What Files calls it.
        if folder.lastPathComponent == "File Provider Storage" { return String(localized: "On My \(UIDevice.current.localizedModel)") }
        #endif
        return FileManager.default.displayName(atPath: folder.path(percentEncoded: false))
    }

    private static let key = "Folders"
    private let state = Mutex<[Folder]?>(nil)

    /// The folders, which this starts using.
    var folders: [Folder] {
        state.withLock { state in
            let folders = state ?? Self.resolveSaved()
            state = folders
            return folders
        }
    }

    /// Finds out which there are again. The app can change that while View JSON is around.
    func readAgain() { state.withLock { $0 = nil } }

    /// Whether everything in the folder that `file` is in can be read.
    func covers(_ file: URL) -> Bool {
        // View JSON has a home of its own, with no documents in it.
        #if !os(macOS) && !VIEW_JSON
        if !LaunchOptions.asksForFolders, Self.folder(URL(filePath: NSHomeDirectory()), contains: file) { return true }
        #endif
        return folders.contains { Self.folder($0.url, contains: file) }
    }

    private static func folder(_ folder: URL, contains file: URL) -> Bool {
        path(of: file).hasPrefix(path(of: folder) + "/")
    }

    /// Remembers a folder from an open panel.
    func allow(_ folder: URL) throws {
        let didStart = folder.startAccessingSecurityScopedResource()
        do {
            let bookmark = try Self.bookmark(for: folder)
            let path = Self.path(of: folder)
            state.withLock { state in
                var folders = state ?? Self.resolveSaved()
                folders.removeAll { Self.path(of: $0.url) == path }
                folders.append(Folder(url: folder, bookmark: bookmark))
                state = folders
                Self.save(folders)
            }
        } catch {
            if didStart { folder.stopAccessingSecurityScopedResource() }
            throw error
        }
        NotificationCenter.default.post(name: .foldersChanged, object: nil)
    }

    func remove(_ folder: Folder) {
        state.withLock { state in
            var folders = state ?? Self.resolveSaved()
            folders.removeAll { $0.bookmark == folder.bookmark }
            state = folders
            Self.save(folders)
        }
        folder.url.stopAccessingSecurityScopedResource()
        NotificationCenter.default.post(name: .foldersChanged, object: nil)
    }

    private static func bookmark(for folder: URL) throws -> Data {
        #if os(macOS)
        try folder.bookmarkData(options: .withSecurityScope)
        #else
        try folder.bookmarkData()
        #endif
    }

    private static func resolveSaved() -> [Folder] {
        let saved = UserDefaults.standard.array(forKey: key) as? [Data] ?? []
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI]
        #else
        let options: URL.BookmarkResolutionOptions = [.withoutUI]
        #endif
        var folders: [Folder] = []
        for data in saved {
            var isStale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: options, bookmarkDataIsStale: &isStale), url.startAccessingSecurityScopedResource()
            else { continue }
            let bookmark = isStale ? (try? Self.bookmark(for: url)) ?? data : data
            folders.append(Folder(url: url, bookmark: bookmark))
        }
        // One that's missing may be on a disk that comes back, so it isn't forgotten here.
        if folders.count == saved.count, folders.map(\.bookmark) != saved { save(folders) }
        return folders
    }

    private static func save(_ folders: [Folder]) { UserDefaults.standard.set(folders.map(\.bookmark), forKey: key) }

    /// Files may report the same place as `/private/var/…` or `/var/…`, and a folder's path may end
    /// in a slash.
    private static func path(of url: URL) -> String {
        var path = url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
