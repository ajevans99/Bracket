import Foundation

/// What came of reading a file that a schema may be in.
public enum SchemaFileContents: Sendable {
    case tree(JSONTree)
    case absent
    /// Bracket can't read it. On some systems it also can't tell whether there is one.
    case noPermission(isThere: Bool)
    /// It isn't JSON.
    case unusable(reason: String)
}

/// Where the files that a schema refers to are read from.
public protocol SchemaSource: Sendable {
    func read(_ file: URL) async -> SchemaFileContents
    /// The copy of a file on the web that was downloaded, if there is one.
    func downloaded(_ address: URL) async -> (tree: JSONTree, file: URL)?
    /// The files in the folder that `file` is in and the ones inside that, by the `$id` in each. The `$id`s
    /// are as ``SchemaLocator/key(_:)`` has them.
    func files(around file: URL) async -> [String: URL]
}

/// Works out where on disk a schema with an address could be.
public enum SchemaLocator {
    public struct Candidate: Sendable, Hashable {
        public var file: URL
        /// Whether only its `$id` can tell that it's the one, because it's just a guess by name.
        public var needsID: Bool
    }

    /// An address to compare with others. Schemas are often called `http:` by one file and `https:` by another.
    public static func key(_ address: URL) -> String {
        let text = String(address.absoluteString.prefix { $0 != "#" })
        for scheme in ["https://", "http://"] where text.lowercased().hasPrefix(scheme) { return String(text.dropFirst(scheme.count)) }
        return text
    }

    public static func isWeb(_ address: URL) -> Bool {
        // Not a real place, but what a schema that isn't saved is called.
        ["http", "https"].contains(address.scheme?.lowercased()) && address.host() != SchemaDocument.unnamedAddress.host()
    }

    /// Whether two hosts are the same site: one of them is part of the other, such as `json.example.com` and
    /// `www.example.com`. Two parts of a third aren't, because `a.github.io` and `b.github.io` are strangers.
    public static func isSameSite(_ host: String, _ other: String) -> Bool {
        func site(_ host: String) -> String { host.lowercased().hasPrefix("www.") ? String(host.lowercased().dropFirst(4)) : host.lowercased() }
        let (host, other) = (site(host), site(other))
        return host == other || host.hasSuffix("." + other) || other.hasSuffix("." + host)
    }

    /// The places to look for a file on this device, best first.
    ///
    /// A schema whose `$id` is `https://example.com/schemas/order.json` calls the file beside it
    /// `https://example.com/schemas/address.json`. So an address that's near a known one is as near on disk.
    ///
    /// - Parameter parts: The files that are known, the first one first.
    public static func candidates(for address: URL, among parts: [SchemaPart]) -> [Candidate] {
        if address.isFileURL {
            // One on another computer would mean connecting to it.
            guard ["", "localhost", nil].contains(address.host()) else { return [] }
            return [Candidate(file: address.standardizedFileURL, needsID: false)]
        }
        guard isWeb(address) else { return [] }
        var result: [Candidate] = []
        func add(_ file: URL, needsID: Bool) {
            let candidate = Candidate(file: file.standardizedFileURL, needsID: needsID)
            if !result.contains(where: { $0.file == candidate.file }) { result.append(candidate) }
        }
        for part in parts where !part.isDownloaded {
            guard let file = part.file, let base = [part.id, part.address].compactMap(\.self).first(where: isWeb), base.host() == address.host(),
                base.port == address.port, let path = relativePath(from: base, to: address)
            else { continue }
            for name in names(path) { add(file.deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory), needsID: false) }
        }
        // What's around a download is every other one.
        if let file = parts.first(where: { !$0.isDownloaded })?.file, !address.lastPathComponent.isEmpty, address.lastPathComponent != "/" {
            for name in names(address.lastPathComponent) {
                add(file.deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory), needsID: true)
            }
        }
        return result
    }

    /// An `$id` often leaves out the ending that the file has.
    private static func names(_ path: String) -> [String] {
        (path as NSString).pathExtension.isEmpty ? [".schema.json", ".json", ".jsonschema", ""].map { path + $0 } : [path]
    }

    private static func relativePath(from base: URL, to address: URL) -> String? {
        let folder = base.pathComponents.dropLast()
        let target = address.pathComponents
        guard target.count > 1, !address.hasDirectoryPath else { return nil }
        let shared = zip(folder, target.dropLast()).prefix { $0 == $1 }.count
        return (Array(repeating: "..", count: folder.count - shared) + target.dropFirst(shared)).joined(separator: "/")
    }
}

/// Finds the files a schema is in, by following its references and those of each file it finds.
public enum SchemaCollector {
    /// The most files a schema can be in.
    public static let limit = 500

    /// - Parameter sizeLimit: The most text the files can have in all, in bytes. Those that don't fit are missing.
    /// - Throws: Only `CancellationError`.
    public static func collect(_ main: SchemaPart, from source: some SchemaSource, sizeLimit: Int = .max) async throws -> SchemaDocument {
        var parts = [main]
        var missing: [URL: MissingPart] = [:]
        var nearby: [String: URL]?
        while true {
            try Task.checkCancellation()
            let document = SchemaDocument(parts[0], others: Array(parts.dropFirst()), missing: missing)
            let wanted = document.missingParts.filter { missing[$0.address] == nil }.map(\.address)
            guard !wanted.isEmpty, parts.count < limit else { return document }
            for address in wanted where parts.count < limit {
                try Task.checkCancellation()
                if let reason = await find(address, source, sizeLimit, &parts, &nearby) { missing[address] = reason }
            }
        }
    }

    /// Adds the file with an address to `parts`. Returns why not if it can't.
    private static func find(
        _ address: URL, _ source: some SchemaSource, _ sizeLimit: Int, _ parts: inout [SchemaPart], _ nearby: inout [String: URL]?
    ) async -> MissingPart? {
        var isBlocked: URL?
        for candidate in SchemaLocator.candidates(for: address, among: parts) {
            switch await source.read(candidate.file) {
            case .absent: continue
            case .noPermission(let isThere):
                // For an address on the web it's only a guess that there's a file.
                if isBlocked == nil, isThere || address.isFileURL { isBlocked = candidate.file }
            case .unusable(let reason):
                if !candidate.needsID { return .unusable(name: candidate.file.lastPathComponent, reason: reason) }
            case .tree(let tree):
                let part = SchemaPart(address: address, file: candidate.file, tree: tree)
                if !address.isFileURL {
                    let id = part.id.map(SchemaLocator.key)
                    guard id == SchemaLocator.key(address) || (id == nil && !candidate.needsID) else { continue }
                }
                return add(part, to: &parts, sizeLimit)
            }
        }
        if !address.isFileURL, !parts[0].isDownloaded, let main = parts[0].file {
            if nearby == nil { nearby = await source.files(around: main) }
            if let file = nearby?[SchemaLocator.key(address)], case .tree(let tree) = await source.read(file) {
                return add(SchemaPart(address: address, file: file, tree: tree), to: &parts, sizeLimit)
            }
        }
        if let (tree, file) = await source.downloaded(address) {
            return add(SchemaPart(address: address, file: file, isDownloaded: true, tree: tree), to: &parts, sizeLimit)
        }
        if let isBlocked { return .needsPermission(isBlocked) }
        if SchemaLocator.isWeb(address) { return .web(address) }
        return .notFound(name: address.scheme == "urn" ? address.absoluteString : SchemaPart.name(of: address))
    }

    private static func add(_ part: SchemaPart, to parts: inout [SchemaPart], _ sizeLimit: Int) -> MissingPart? {
        guard part.tree.kind(JSONTree.root) == .object || part.tree.kind(JSONTree.root) == .boolean else {
            return .unusable(name: part.name, reason: "It isn’t a JSON Schema.")
        }
        if let known = parts.firstIndex(where: { $0.file != nil && $0.file?.standardizedFileURL == part.file?.standardizedFileURL }) {
            parts[known].aliases.append(part.address)
        } else if parts.reduce(part.tree.source.count, { $0 + $1.tree.source.count }) > sizeLimit {
            return .unusable(name: part.name, reason: "With it, the schema is too big to use here.")
        } else {
            parts.append(part)
        }
        return nil
    }
}
