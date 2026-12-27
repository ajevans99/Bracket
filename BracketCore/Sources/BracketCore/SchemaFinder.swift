import Foundation

/// Where a document's schema may be, going by the document itself and its name.
public enum SchemaFinder {
    public struct Candidate: Sendable, Hashable {
        public var url: URL
        /// Whether the document names it in `$schema`. Otherwise its own name suggests it.
        public var isNamed: Bool
        /// The `$id` the file must have, for a document that names its schema by a web address.
        public var id: String?
    }

    /// The places to look, best first.
    ///
    /// - Parameter name: The document's `$schema`.
    public static func candidates(for document: URL, naming name: String?) -> [Candidate] {
        let folder = document.deletingLastPathComponent()
        let fileName = document.lastPathComponent.lowercased()
        guard !fileName.hasSuffix(".schema.json"), !fileName.hasSuffix(".jsonschema") else { return [] }
        var result: [Candidate] = []
        if let name, let candidate = named(name, in: folder) { result.append(candidate) }
        let stem = document.deletingPathExtension().lastPathComponent
        for suffix in [".schema.json", ".jsonschema"] {
            result.append(Candidate(url: folder.appending(path: stem + suffix, directoryHint: .notDirectory), isNamed: false, id: nil))
        }
        return result.filter { $0.url.standardizedFileURL != document.standardizedFileURL }
    }

    /// The address on the web that a document's `$schema` is, if it's one.
    public static func webAddress(_ name: String) -> URL? {
        guard !name.contains("json-schema.org/"), let url = URL(string: String(name.prefix { $0 != "#" })), SchemaLocator.isWeb(url),
            url.host()?.isEmpty == false
        else { return nil }
        return url
    }

    private static func named(_ name: String, in folder: URL) -> Candidate? {
        let address = String(name.prefix { $0 != "#" })
        // JSON Schema's own address means that the document is a schema.
        guard !address.isEmpty, !address.contains("json-schema.org/") else { return nil }
        if let url = URL(string: address), let scheme = url.scheme?.lowercased(), scheme.count > 1 {
            if scheme == "file" {
                // One on another computer would mean connecting to it.
                guard ["", "localhost", nil].contains(url.host()) else { return nil }
                return Candidate(url: url.standardizedFileURL, isNamed: true, id: nil)
            }
            // A file beside the document with that name and `$id` is the same schema.
            guard scheme == "http" || scheme == "https", !url.pathExtension.isEmpty else { return nil }
            return Candidate(url: folder.appending(path: url.lastPathComponent, directoryHint: .notDirectory), isNamed: true, id: address)
        }
        let path = String(address.prefix { $0 != "?" }).replacing("\\", with: "/")
        let decoded = path.removingPercentEncoding ?? path
        guard !decoded.hasSuffix("/") else { return nil }
        let url = decoded.hasPrefix("/") ? URL(filePath: decoded) : folder.appending(path: decoded, directoryHint: .notDirectory)
        return Candidate(url: url.standardizedFileURL, isNamed: true, id: nil)
    }
}
