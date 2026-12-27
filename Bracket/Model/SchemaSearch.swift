import BracketCore
import Foundation

/// What came of looking for a document's schema.
nonisolated enum SchemaSearch: Sendable, Equatable {
    case found(URL)
    /// It's there, or may be, in a folder that Bracket can't read.
    case needsFolder(URL)
    /// The document names a file that isn't there.
    case absent(URL)
    /// It's on the web, and wasn't downloaded.
    case web(URL)
    case nothing

    @concurrent
    static func run(for document: URL, naming name: String?) async -> SchemaSearch {
        // Starts using the folders someone allowed.
        _ = FolderAccess.shared.folders
        for candidate in SchemaFinder.candidates(for: document, naming: name) {
            let url = candidate.url
            let isAllowed = !LaunchOptions.asksForFolders || FolderAccess.shared.covers(url)
            if url.isReadable, isAllowed {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                if let id = candidate.id, self.id(of: url) != id { continue }
                return .found(url)
            }
            if url.exists { return .needsFolder(url) }
            guard candidate.isNamed, candidate.id == nil else { continue }
            #if !os(macOS)
            // Files outside of Bracket's folder can't be seen at all.
            if !FolderAccess.shared.covers(url) { return .needsFolder(url) }
            #endif
            return .absent(url)
        }
        guard let address = name.flatMap(SchemaFinder.webAddress) else { return .nothing }
        return SchemaDownloads.shared.download(of: address).map { .found($0.file) } ?? .web(address)
    }

    private static func id(of schema: URL) -> String? {
        guard let data = try? Data(contentsOf: schema, options: .mappedIfSafe), data.count <= 5_000_000,
            let text = FileEncoding.decode(data)?.text, let tree = try? JSONTree.parse(text),
            let id = tree.child(JSONTree.root, key: "$id").flatMap(tree.string)
        else { return nil }
        return String(id.prefix { $0 != "#" })
    }
}
