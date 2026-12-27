import Foundation

/// What's remembered about a document: the schema it uses, and what its window showed.
public struct DocumentRecord: Codable, Sendable, Identifiable, Hashable {
    /// A schema in a file.
    public struct SchemaLink: Codable, Sendable, Hashable {
        public var path: String
        /// Finds the file after it's renamed or moved, and grants access to it.
        public var bookmark: Data?
        /// Whether the document or its folder led to the schema, rather than someone choosing it.
        public var isAutomatic: Bool
        /// The document's `$schema` when the schema was found, to look again if that changes.
        public var named: String?
        /// When the copy that stands in for a missing file was made.
        public var copied: Date?

        public init(path: String, bookmark: Data?, isAutomatic: Bool = false, named: String? = nil, copied: Date? = nil) {
            self.path = path
            self.bookmark = bookmark
            self.isAutomatic = isAutomatic
            self.named = named
            self.copied = copied
        }

        public var name: String { (path as NSString).lastPathComponent }
    }

    public enum Schema: Codable, Sendable, Hashable {
        case file(SchemaLink)
        /// One that isn't saved as a file, by the name of the file it's kept in.
        case draft(String, isEdited: Bool)
        /// Someone detached it, so none is looked for.
        case detached
    }

    /// What the window showed.
    public struct View: Codable, Sendable, Hashable {
        public var mode: String
        /// The keys and indexes that lead to the selected value.
        public var selection: [String]
        public var showsInspector: Bool

        public init(mode: String, selection: [String], showsInspector: Bool) {
            self.mode = mode
            self.selection = selection
            self.showsInspector = showsInspector
        }
    }

    public let id: UUID
    public var path: String
    /// Finds the document after it's renamed or moved.
    public var bookmark: Data?
    public var used: Date
    /// `nil` when nobody has chosen one.
    public var schema: Schema?
    public var view: View?

    public init(path: String, bookmark: Data? = nil, used: Date = .now, schema: Schema? = nil, view: View? = nil) {
        id = UUID()
        self.path = path
        self.bookmark = bookmark
        self.used = used
        self.schema = schema
        self.view = view
    }

    /// What the schema is called. A draft goes by its document's name.
    public var schemaName: String? {
        switch schema {
        case .file(let schema)?: schema.name
        case .draft?: Self.draftName(for: (path as NSString).lastPathComponent)
        case .detached?, nil: nil
        }
    }

    public static func draftName(for document: String) -> String { (document as NSString).deletingPathExtension + ".schema.json" }

    /// Whether losing the record loses someone's work.
    var holdsDraft: Bool { if case .draft = schema { true } else { false } }
}

/// The documents Bracket remembers, most of them by where they are.
///
/// A document is found by its path. If there's no record for that, it may have been renamed or moved, and
/// then a record whose own file is gone has a bookmark that leads to it. Neither is enough by itself: a
/// path doesn't follow a file, and a bookmark can lose one that an app replaced while saving.
public struct DocumentRecords: Codable, Sendable, Hashable {
    public static let limit = 300
    public private(set) var records: [DocumentRecord] = []

    public init() {}

    /// - Parameters:
    ///   - exists: Whether there's a file at a path.
    ///   - resolve: Where a bookmark leads now, or `nil` if it leads nowhere.
    public func record(at path: String, exists: (String) -> Bool, resolve: (Data) -> String?) -> DocumentRecord? {
        if let record = records.first(where: { $0.path == path }) { return record }
        return records.first { record in
            guard let bookmark = record.bookmark, !exists(record.path) else { return false }
            return resolve(bookmark) == path
        }
    }

    /// The documents with a schema that Bracket has the text of, the last used first. Of those that use the
    /// same one, only the first is there.
    public var withSchemas: [DocumentRecord] {
        var known = Set<String>()
        return records.sorted { $0.used > $1.used }.filter { record in
            switch record.schema {
            case .file(let schema)?: schema.copied != nil && known.insert(schema.path).inserted
            case .draft?: true
            case .detached?, nil: false
            }
        }
    }

    /// Removes the record for a path, for a new file that takes the place of one that's gone.
    public mutating func remove(at path: String) -> [DocumentRecord] {
        let removed = records.filter { $0.path == path }
        records.removeAll { $0.path == path }
        return removed
    }

    /// Adds a record or replaces it, and any other for the same path.
    ///
    /// - Returns: The records that made room for it, with their files to delete.
    public mutating func save(_ record: DocumentRecord) -> [DocumentRecord] {
        var removed = records.filter { $0.id != record.id && $0.path == record.path }
        records.removeAll { $0.id == record.id || $0.path == record.path }
        records.append(record)
        // A file can be attached again and a draft can't, so drafts stay.
        while records.count > Self.limit, let oldest = records.filter({ !$0.holdsDraft && $0.id != record.id }).min(by: { $0.used < $1.used }) {
            records.removeAll { $0.id == oldest.id }
            removed.append(oldest)
        }
        return removed
    }
}
