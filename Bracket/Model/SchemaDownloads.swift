import BracketCore
import CryptoKit
import Foundation
import Synchronization

extension Notification.Name {
    /// A schema was downloaded, or a download was removed.
    nonisolated static let downloadsChanged = Notification.Name("DownloadsChanged")
}

/// Schemas from the web, kept on this device.
///
/// This is the only part of Bracket that connects to anything, and it only does so when someone chooses to
/// download a schema. After that the copy is used, until it's downloaded again or removed.
nonisolated final class SchemaDownloads: Sendable {
    static let shared = SchemaDownloads()

    struct Download: Codable, Identifiable, Hashable, Sendable {
        var address: URL
        var fileName: String
        var date: Date
        var size: Int
        var id: String { SchemaLocator.key(address) }
        var name: String { SchemaPart.name(of: address) }
        var host: String { address.host() ?? "" }
        var file: URL { SchemaDownloads.folder.appending(path: fileName, directoryHint: .notDirectory) }
    }

    struct Failure: LocalizedError {
        var errorDescription: String?
    }

    /// The most a schema can be. The biggest that's published is about this.
    static let sizeLimit = 10_000_000
    private static let folder = SharedFolder.url.appending(path: "Downloaded Schemas", directoryHint: .isDirectory)
    private static let index = folder.appending(path: "Downloads.plist")

    private let state = Mutex<[String: Download]?>(nil)

    private func withDownloads<Result>(_ body: (inout [String: Download]) -> Result) -> Result {
        state.withLock { state in
            var downloads = state ?? Self.load()
            defer { state = downloads }
            return body(&downloads)
        }
    }

    private static func load() -> [String: Download] {
        (try? Data(contentsOf: index)).flatMap { try? PropertyListDecoder().decode([String: Download].self, from: $0) } ?? [:]
    }

    private static func save(_ downloads: [String: Download]) { try? PropertyListEncoder().encode(downloads).write(to: index, options: .atomic) }

    var all: [Download] { withDownloads { $0.values.sorted { ($0.host, $0.name) < ($1.host, $1.name) } } }

    func download(of address: URL) -> Download? { withDownloads { $0[SchemaLocator.key(address)] } }

    /// The download that a file is, if it's one.
    func download(at file: URL) -> Download? {
        guard Self.holds(file) else { return nil }
        return withDownloads { $0.values.first { $0.fileName == file.lastPathComponent } }
    }

    /// Whether a file is a download, or was before someone removed it.
    static func holds(_ file: URL) -> Bool { file.deletingLastPathComponent().stableFilePath == folder.stableFilePath }

    /// Finds out which there are again. The app can change that while View JSON is around.
    func readAgain() { state.withLock { $0 = nil } }

    func remove(_ download: Download) {
        withDownloads { downloads in
            downloads[download.id] = nil
            Self.save(downloads)
        }
        try? FileManager.default.removeItem(at: download.file)
        NotificationCenter.default.post(name: .downloadsChanged, object: nil)
    }

    /// Downloads a schema, or downloads it again.
    @concurrent
    func fetch(_ address: URL) async throws -> Download {
        guard SchemaLocator.isWeb(address), var components = URLComponents(url: address, resolvingAgainstBaseURL: true) else {
            throw Failure(errorDescription: String(localized: "“\(address.absoluteString)” isn’t a web address."))
        }
        components.fragment = nil
        let address = components.url ?? address
        // Many schemas are called `http:`, and are there with `https:` too.
        components.scheme = "https"
        guard let url = components.url, let host = url.host() else { throw Failure(errorDescription: String(localized: "This address can’t be used.")) }
        let data = try await Self.read(url, host: host)
        guard let text = FileEncoding.decode(data)?.text, let tree = try? JSONTree.parse(text), [.object, .boolean].contains(tree.kind(JSONTree.root)) else {
            throw Failure(errorDescription: String(localized: "What \(host) has at this address isn’t a schema."))
        }
        let name = SHA256.hash(data: Data(SchemaLocator.key(address).utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
        let download = Download(address: address, fileName: name, date: .now, size: data.count)
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try Data(text.bytes).write(to: download.file, options: .atomic)
        withDownloads { downloads in
            downloads[download.id] = download
            Self.save(downloads)
        }
        return download
    }

    private static func read(_ url: URL, host: String) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("application/schema+json, application/json;q=0.9, */*;q=0.5", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request, delegate: RedirectGuard(host: host))
        guard let response = response as? HTTPURLResponse else { throw Failure(errorDescription: String(localized: "\(host) didn’t answer.")) }
        switch response.statusCode {
        case 200: break
        case 300..<400:
            let other = response.value(forHTTPHeaderField: "Location").flatMap { URL(string: $0, relativeTo: url)?.host() } ?? String(localized: "another site")
            throw Failure(errorDescription: String(localized: "\(host) leads to \(other), so nothing was downloaded."))
        case 404, 410: throw Failure(errorDescription: String(localized: "\(host) doesn’t have this schema."))
        default: throw Failure(errorDescription: String(localized: "\(host) answered with an error (\(String(response.statusCode)))."))
        }
        let tooBig = Failure(errorDescription: String(localized: "This schema is over \(sizeLimit.formatted(.byteCount(style: .file)))."))
        guard response.expectedContentLength <= Int64(sizeLimit) else { throw tooBig }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            guard data.count <= sizeLimit else { throw tooBig }
        }
        return data
    }

    /// Follows a site's redirects to itself, such as from `json.example.com` to `www.example.com`. Another
    /// site isn't the one that someone chose to connect to.
    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        let host: String
        init(host: String) { self.host = host }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            let isAllowed = request.url?.scheme == "https" && request.url?.host().map { SchemaLocator.isSameSite(host, $0) } == true
            completionHandler(isAllowed ? request : nil)
        }
    }
}
