import Foundation
import Testing

@testable import BracketCore

@Suite("Remembering documents")
struct DocumentRecordTests {
    /// Files on disk, because what bookmarks do can't be made up.
    private final class Folder {
        let url = URL.temporaryDirectory.appending(path: "Bracket-\(UUID().uuidString)").resolvingSymlinksInPath()
        var records = DocumentRecords()

        init() throws { try FileManager.default.createDirectory(at: url.appending(path: "sub"), withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: url) }

        func path(_ name: String) -> String { url.appending(path: name).path(percentEncoded: false) }

        func remember(_ name: String) throws -> DocumentRecord {
            try Data("{}".utf8).write(to: url.appending(path: name))
            let record = DocumentRecord(path: path(name), bookmark: try url.appending(path: name).bookmarkData())
            _ = records.save(record)
            return record
        }

        func move(_ name: String, to other: String) throws { try FileManager.default.moveItem(atPath: path(name), toPath: path(other)) }

        func find(_ name: String) -> DocumentRecord.ID? {
            records.record(at: path(name), exists: FileManager.default.fileExists(atPath:)) { bookmark in
                var isStale = false
                return (try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale))?.resolvingSymlinksInPath().path(percentEncoded: false)
            }?.id
        }
    }

    @Test func followsAFileThatsRenamedOrMoved() throws {
        let folder = try Folder()
        let (first, second) = (try folder.remember("a.json"), try folder.remember("b.json"))
        try folder.move("a.json", to: "renamed.json")
        try folder.move("b.json", to: "sub/b.json")
        #expect(folder.find("renamed.json") == first.id)
        #expect(folder.find("sub/b.json") == second.id)
    }

    @Test("A file that an app replaces while saving is still known by its path")
    func replaced() throws {
        let folder = try Folder()
        let record = try folder.remember("a.json")
        try Data("[1]".utf8).write(to: folder.url.appending(path: "a.json"), options: .atomic)
        #expect(folder.find("a.json") == record.id)
    }

    @Test("A copy isn't the document, and neither is a new file with another name")
    func others() throws {
        let folder = try Folder()
        _ = try folder.remember("a.json")
        try FileManager.default.copyItem(atPath: folder.path("a.json"), toPath: folder.path("copy.json"))
        #expect(folder.find("copy.json") == nil)
        #expect(folder.find("missing.json") == nil)
    }

    @Test func makesRoomWithoutLosingDrafts() {
        var records = DocumentRecords()
        let draft = DocumentRecord(path: "/draft", used: .distantPast, schema: .draft("d.json", isEdited: true))
        _ = records.save(draft)
        var removed: [String] = []
        for index in 0..<(DocumentRecords.limit + 1) {
            removed += records.save(DocumentRecord(path: "/\(index)", used: Date(timeIntervalSince1970: Double(index)))).map(\.path)
        }
        #expect(removed == ["/0", "/1"])
        #expect(records.records.count == DocumentRecords.limit)
        #expect(records.records.first?.id == draft.id)
    }

    @Test func aNewRecordForAPathReplacesTheOld() {
        var records = DocumentRecords()
        let old = DocumentRecord(path: "/a", schema: .draft("old.json", isEdited: true))
        _ = records.save(old)
        #expect(records.save(DocumentRecord(path: "/a")).map(\.id) == [old.id])
        #expect(records.records.count == 1)
    }
}

@Suite("Finding a document's schema")
struct SchemaFinderTests {
    private func find(_ document: String, _ name: String?) -> [String] {
        SchemaFinder.candidates(for: URL(filePath: "/data/orders/\(document)"), naming: name).map {
            $0.url.path(percentEncoded: false) + ($0.isNamed ? " named" : "") + ($0.id.map { " with \($0)" } ?? "")
        }
    }

    private static let beside = ["/data/orders/may.schema.json", "/data/orders/may.jsonschema"]

    @Test(
        "By $schema",
        arguments: [
            ("./order.schema.json", "/data/orders/order.schema.json named"), ("order.schema.json#", "/data/orders/order.schema.json named"),
            ("../schemas/order.json", "/data/schemas/order.json named"), ("my%20schemas/order.json", "/data/orders/my schemas/order.json named"),
            ("/shared/order.json", "/shared/order.json named"), ("file:///shared/order.json", "/shared/order.json named"),
            ("https://example.com/v1/order.json", "/data/orders/order.json named with https://example.com/v1/order.json"),
        ])
    func named(name: String, expected: String) { #expect(find("may.json", name) == [expected] + Self.beside) }

    @Test(
        "Names that lead nowhere",
        arguments: [
            nil, "", "#", "https://json-schema.org/draft/2020-12/schema", "https://example.com/order", "urn:example:order", "schemas/",
            "file://server/order.json",
        ])
    func unnamed(name: String?) { #expect(find("may.json", name) == Self.beside) }

    @Test func aSchemaHasNoSchemaBesideIt() {
        #expect(find("order.schema.json", nil).isEmpty)
        #expect(find("order.jsonschema", nil).isEmpty)
        // It can't be its own.
        #expect(find("may.json", "may.json") == Self.beside)
    }
}
