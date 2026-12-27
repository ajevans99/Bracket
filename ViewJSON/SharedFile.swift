import BracketCore
import Foundation
import UniformTypeIdentifiers

/// What was shared, as a file. It's read like a document's, and can be shared again.
struct SharedFile {
    enum Source {
        case file, text, page
    }

    enum Failure: Error {
        case nothing, tooBig
    }

    var url: URL
    var source: Source

    /// Takes the first thing in `items` that could be JSON, and keeps it in `folder`.
    init(_ items: [NSExtensionItem], in folder: URL) async throws {
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            func has(_ type: UTType) -> Bool { provider.hasItemConformingToTypeIdentifier(type.identifier) }
            if has(.json) || has(.plainText) && has(.fileURL) {
                url = try await Self.copy(from: provider, as: has(.json) ? .json : .plainText, to: folder)
                source = .file
                return
            }
            if has(.plainText) {
                url = try Self.write(try await Self.text(from: provider), to: folder, name: String(localized: "Shared Text") + ".json")
                source = .text
                return
            }
            if has(.propertyList) {
                let (text, name) = try await Self.page(from: provider)
                url = try Self.write(text, to: folder, name: name)
                source = .page
                return
            }
        }
        throw Failure.nothing
    }

    private static func write(_ text: String, to folder: URL, name: String) throws -> URL {
        let url = folder.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private static func copy(from provider: NSItemProvider, as type: UTType, to folder: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                // The system deletes the file when this returns.
                continuation.resume(
                    with: Result {
                        guard let url else { throw error ?? Failure.nothing }
                        let copy = folder.appending(path: url.lastPathComponent)
                        try FileManager.default.copyItem(at: url, to: copy)
                        return copy
                    })
            }
        }
    }

    private static func text(from provider: NSItemProvider) async throws -> String {
        let data = try await data(from: provider, as: .plainText)
        // The share sheet archives text it was given as an object, which `loadObject` can't read.
        if let text = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSString.self, from: data) { return text as String }
        guard let text = FileEncoding.decode(data)?.text.string else { throw Failure.nothing }
        return text
    }

    /// The page Safari is showing, as Page.js returns it.
    private static func page(from provider: NSItemProvider) async throws -> (text: String, name: String) {
        let data = try await data(from: provider, as: .propertyList)
        let results =
            (try? NSKeyedUnarchiver.unarchivedObject(ofClasses: [NSDictionary.self, NSString.self, NSNumber.self], from: data))
            ?? (try? PropertyListSerialization.propertyList(from: data, format: nil))
        guard let page = (results as? NSDictionary)?[NSExtensionJavaScriptPreprocessingResultsKey] as? NSDictionary, let text = page["text"] as? String
        else { throw Failure.nothing }
        if page["isTooBig"] as? Bool == true { throw Failure.tooBig }
        return (text, (page["address"] as? String).flatMap(SharedName.fileName(forPage:)) ?? String(localized: "Page") + ".json")
    }

    private static func data(from provider: NSItemProvider, as type: UTType) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                continuation.resume(with: Result { if let data { data } else { throw error ?? Failure.nothing } })
            }
        }
    }
}
