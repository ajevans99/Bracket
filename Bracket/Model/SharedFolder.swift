import Foundation

/// Where Bracket keeps what View JSON, its action in the share sheet, reads too.
///
/// An extension can't see its app's files, only ones in an App Group that both belong to. A build that's
/// signed without one, and the Mac, where there's no View JSON, use the app's own folder.
nonisolated enum SharedFolder {
    static let url: URL = {
        let own = URL.applicationSupportDirectory
        #if os(macOS)
        return own
        #else
        guard let group = Bundle.main.object(forInfoDictionaryKey: "BracketAppGroup") as? String,
            let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { return own }
        return container.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        #endif
    }()

    /// Moves what a version from before View JSON kept in the app's own folder. Comes before anything looks for it.
    static func adoptFiles() {
        let own = URL.applicationSupportDirectory
        guard url != own else { return }
        for name in ["Documents.plist", "Schema Drafts", "Schema Copies", "Downloaded Schemas"]
        where own.appending(path: name).exists && !url.appending(path: name).exists {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try? FileManager.default.moveItem(at: own.appending(path: name), to: url.appending(path: name))
        }
    }
}

#if !os(macOS)
/// Bracket's settings, for View JSON to use as well. An extension has settings of its own, which nobody
/// could see or change.
enum SharedSettings {
    private static let file = SharedFolder.url.appending(path: "Settings.plist")

    #if VIEW_JSON
    /// Takes on the app's settings as they were last saved. Comes before anything that reads one.
    static func load() {
        guard let own = Bundle.main.bundleIdentifier else { return }
        let values = (try? Data(contentsOf: file)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        // All at once, because a setting that's back to what it was at first isn't there anymore.
        UserDefaults.standard.setPersistentDomain(values ?? [:], forName: own)
    }
    #else
    private static var saving: Task<Void, Never>?

    /// Saves them now, and whenever they change. Bracket can stay open beside the app that someone uses View
    /// JSON in, so leaving it would be too late.
    static func keepSaved() {
        save()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                saving?.cancel()
                // Dragging in a color picker changes a theme many times a second.
                saving = Task {
                    guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
                    save()
                }
            }
        }
    }

    private static func save() {
        guard let app = Bundle.main.bundleIdentifier else { return }
        // The system keeps some of its own there, with dots in their names.
        let own = (UserDefaults.standard.persistentDomain(forName: app) ?? [:]).filter { !$0.key.contains(".") }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: own, format: .binary, options: 0) else { return }
        try? FileManager.default.createDirectory(at: SharedFolder.url, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
    #endif
}
#endif
