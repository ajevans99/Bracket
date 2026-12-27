import BracketCore
import Foundation
import Observation

/// What View JSON shows: the JSON that was shared, and the schemas to check it with.
@Observable
final class Viewer {
    typealias Schema = DocumentMemory.KnownSchema

    enum State {
        case loading
        case ready(DocumentSession)
        /// Why there's nothing to show.
        case failed(title: String, message: String)
    }

    private(set) var state = State.loading
    /// The name of what was shared.
    private(set) var name = ""
    /// What was shared, to share again. That's how to open it in Bracket, because the system doesn't let an
    /// action open its app.
    private(set) var file: URL?
    /// The likeliest first.
    private(set) var schemas: [Schema] = []
    /// Which of ``schemas`` is in use.
    var schemaID: Schema.ID? { didSet { if schemaID != oldValue { schemaChosen() } } }

    /// Bigger files take more memory than an extension gets.
    private static let sizeLimit = 5_000_000
    /// How many schemas to look through.
    private static let schemaLimit = 50
    @ObservationIgnored private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

    var session: DocumentSession? {
        if case .ready(let session) = state { session } else { nil }
    }

    /// Whether a schema can be used at all.
    var canCheck: Bool { session?.tree != nil && session?.isSchema == false }

    var isTooBigToCheck: Bool { session.map { $0.analysis.source.count > Limits.automaticValidation } ?? false }

    // MARK: Opening

    func open(_ items: [NSExtensionItem]) async {
        Self.deleteLeftovers()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let shared = try await SharedFile(items, in: folder)
            name = shared.url.lastPathComponent
            file = shared.url
            guard try Self.size(of: shared.url) <= Self.sizeLimit else { throw SharedFile.Failure.tooBig }
            let contents = await JSONFileReader.read(shared.url)
            if let failure = contents.failure {
                fail(String(localized: "Couldn’t Read the File"), failure)
            } else if contents.analysis?.tree == nil, !contents.text.beginsLikeJSON {
                fail(String(localized: "Not JSON"), Self.notJSON(shared))
            } else {
                show(contents)
                await findSchemas()
            }
        } catch SharedFile.Failure.tooBig {
            let limit = String(localized: "View JSON shows up to \(Self.sizeLimit.formatted(.byteCount(style: .file))).")
            // Safari doesn't hand over a page that's too big, so then there's nothing to share.
            let message = file == nil ? limit : String(localized: "\(limit) To open it, share it with Bracket.")
            state = .failed(title: String(localized: "Too Big to Show Here"), message: message)
        } catch {
            fail(String(localized: "Couldn’t Read This"), String(localized: "It isn’t text or a file that Bracket can read."))
        }
    }

    private static func size(of url: URL) throws -> Int { try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }

    /// Says why there's nothing to show. Bracket couldn't open it either, so there's nothing to share again.
    private func fail(_ title: String, _ message: String) {
        file = nil
        state = .failed(title: title, message: message)
    }

    private static func notJSON(_ shared: SharedFile) -> String {
        switch shared.source {
        case .file: String(localized: "“\(shared.url.lastPathComponent)” isn’t JSON.")
        case .text: String(localized: "The text you shared isn’t JSON.")
        case .page: String(localized: "This page isn’t JSON. If there’s JSON on it, select that and share the page again.")
        }
    }

    private func show(_ contents: FileContents) {
        let session = DocumentSession(contents: contents, fileURL: nil, sharedName: name)
        if session.tree != nil {
            session.mode = .tree
        } else if let mistake = session.issues.first {
            // There's no tree, and the text shows where it goes wrong.
            session.show(mistake)
        }
        state = .ready(session)
    }

    func close() {
        session?.close()
        try? FileManager.default.removeItem(at: folder)
    }

    /// Deletes what was shared before if it wasn't closed, such as when the app it was in quit. Something newer
    /// can still be showing in another window.
    private static func deleteLeftovers() {
        let folders = try? FileManager.default.contentsOfDirectory(at: .temporaryDirectory, includingPropertiesForKeys: [.creationDateKey])
        for folder in folders ?? [] {
            guard let date = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate, date.timeIntervalSinceNow < -86_400 else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: Schemas

    /// Finds the schemas that documents in Bracket use. It uses one by itself only if the JSON names it.
    private func findSchemas() async {
        guard canCheck, !isTooBigToCheck, let tree = session?.tree else { return }
        let found = await Self.sort(Array(DocumentMemory.knownSchemas().prefix(Self.schemaLimit)), for: tree)
        schemas += found.map(\.schema)
        if schemaID == nil, session?.attached == nil, let best = found.first, best.match.isNamed { schemaID = best.schema.id }
    }

    @concurrent
    private static func sort(_ schemas: [Schema], for tree: JSONTree) async -> [(schema: Schema, match: SchemaMatch)] {
        schemas.compactMap { schema in
            guard let text = read(schema), let parsed = try? JSONTree.parse(text) else { return nil }
            let address = SchemaDownloads.shared.download(at: schema.file)?.address
            let part = SchemaPart(address: address ?? schema.file, file: schema.file, isDownloaded: address != nil, tree: parsed)
            return (schema, SchemaMatch(SchemaDocument(part), for: tree))
        }
        .sorted { $0.match > $1.match }
    }

    nonisolated private static func read(_ schema: Schema) -> SourceText? {
        guard let data = try? Data(contentsOf: schema.readable), data.count <= Limits.schemaSize else { return nil }
        return FileEncoding.decode(data)?.text
    }

    private func schemaChosen() {
        guard let session else { return }
        guard let schema = schemas.first(where: { $0.id == schemaID }) else {
            session.detachSchema()
            return
        }
        if schema.copy == nil {
            session.attachSchema(at: schema.file)
        } else if let text = Self.read(schema) {
            session.attachSchema(text.string, name: schema.name, original: schema.file)
        } else {
            session.notify(String(localized: "“\(schema.name)” can’t be read."))
        }
    }

    /// Adds a schema from Files, and uses it.
    func addSchema(at url: URL) {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        let copy = folder.appending(path: "\(UUID().uuidString).json")
        do {
            guard try Self.size(of: url) <= Limits.schemaSize else {
                session?.notify(String(localized: "“\(url.lastPathComponent)” is too big to use here. To check with it, share this JSON with Bracket."))
                return
            }
            try FileManager.default.copyItem(at: url, to: copy)
            schemas.insert(Schema(name: url.lastPathComponent, file: url, copy: copy), at: 0)
            schemaID = schemas[0].id
        } catch {
            session?.notify(error.localizedDescription)
        }
    }
}
