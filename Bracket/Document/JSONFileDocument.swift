import BracketCore
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// Imported in Info.plist, for `.jsonschema` files.
    nonisolated static let jsonSchema = UTType(importedAs: "org.json-schema.schema", conformingTo: .json)
}

/// A JSON file open in a window.
///
/// SwiftUI owns the open and save panels, autosaving, versions and coordinated access. Reading
/// parses the file too, off the main actor, so the window's first frame has the document in it.
@Observable
nonisolated final class JSONFileDocument: Document {
    static let readableContentTypes: [UTType] = [.json, .jsonSchema, .text, .data]
    static let writableContentTypes: [UTType] = [.json, .jsonSchema, .plainText, .text, .data]

    @MainActor let configuration: URLDocumentConfiguration
    @MainActor private(set) var session: DocumentSession?
    @MainActor private(set) var failure: String?

    /// - Parameter text: What a new document starts with. A document being opened gets its text from
    ///   the reader.
    @MainActor init(configuration: URLDocumentConfiguration, text: String?) {
        self.configuration = configuration
        if let text { session = DocumentSession(contents: FileContents(text: SourceText(text)), fileURL: configuration.fileURL) }
    }

    func reader(configuration: sending ReadConfiguration) -> sending JSONFileReader { JSONFileReader() }

    func writer(configuration: sending WriteConfiguration) -> sending JSONFileWriter { JSONFileWriter() }

    @MainActor func apply(snapshot: sending FileContents, previous: sending FileContents?) async throws {
        failure = snapshot.failure
        guard snapshot.failure == nil else {
            session?.close()
            session = nil
            return
        }
        if let session {
            session.reload(snapshot)
        } else {
            session = DocumentSession(contents: snapshot, fileURL: configuration.fileURL)
        }
    }

    @MainActor func snapshot(contentType: UTType) async throws -> sending FileContents {
        guard let session else { throw CocoaError(.fileWriteUnknown) }
        return session.fileContents()
    }
}

/// What's in a file: its text and encoding, already parsed when it's been read for a window.
nonisolated struct FileContents: Sendable {
    var text: SourceText
    var encoding = FileEncoding.utf8
    var analysis: DocumentAnalysis?
    /// Why the file can't be shown. Errors thrown from a reader leave the window empty, so they're
    /// delivered as values instead.
    var failure: String?
}

nonisolated struct JSONFileReader: DocumentReader {
    @concurrent
    func read(from source: URL, progress: consuming Subprogress) async throws -> sending FileContents {
        await Self.read(source)
    }

    @concurrent
    static func read(_ url: URL) async -> FileContents {
        do {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard data.count < JSONTree.sizeLimit else {
                return FileContents(text: .empty, failure: String(localized: "Bracket can’t open files of 2 GB or more."))
            }
            guard let (text, encoding) = FileEncoding.decode(data) else {
                return FileContents(text: .empty, failure: String(localized: "“\(url.lastPathComponent)” isn’t UTF-8 or UTF-16 text."))
            }
            let analysis = try await DocumentAnalysis.make(text, fileName: url.lastPathComponent)
            return FileContents(text: text, encoding: encoding, analysis: analysis)
        } catch {
            return FileContents(text: .empty, failure: error.localizedDescription)
        }
    }
}

nonisolated struct JSONFileWriter: DocumentWriter {
    @concurrent
    func write(snapshot: sending FileContents, to destination: URL, previous: sending FileContents?, progress: consuming Subprogress) async throws {
        try snapshot.encoding.encode(snapshot.text).write(to: destination)
    }
}

/// What a new document starts with.
enum NewDocument {
    /// Text for the next new document, on the Mac, where nothing else can be passed along.
    static var pendingText: String?

    /// The text of a new document, or `nil` for one that's being opened.
    static func text(for configuration: URLDocumentConfiguration, _ context: DocumentCreationContext) -> String? {
        // On iPhone and iPad, a new document has the URL it's about to be saved at.
        if let url = configuration.fileURL, FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { return nil }
        defer { pendingText = nil }
        #if !os(macOS)
        switch context.creationSource {
        case .clipboard?: return clipboardText ?? ""
        case .sample?: return SampleDocument.order
        default: break
        }
        #endif
        return pendingText ?? ""
    }

    static var clipboardText: String? {
        #if os(macOS)
        NSPasteboard.general.string(forType: .string)
        #else
        UIPasteboard.general.string
        #endif
    }
}

#if !os(macOS)
extension DocumentCreationSource {
    static let clipboard = DocumentCreationSource(id: "clipboard")
    static let sample = DocumentCreationSource(id: "sample")
}
#endif
