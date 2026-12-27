import BracketCore
import Foundation

/// Keys for preferences, and what they're set to.
nonisolated enum Preferences {
    static let indentKey = "Indent"
    /// Whether `format` in a schema is enforced; on unless turned off.
    static let checksFormatsKey = "ChecksFormats"

    static let closesPairsKey = "ClosesPairs"
    static let suggestsWhileTypingKey = "SuggestsWhileTyping"

    /// Whether typing a bracket or quotation mark adds the closing one.
    static var closesPairs: Bool { isOn(closesPairsKey) }

    static var suggestsWhileTyping: Bool { isOn(suggestsWhileTypingKey) }

    static var indent: JSONFormatter.Indent {
        UserDefaults.standard.string(forKey: indentKey).flatMap(JSONFormatter.Indent.init) ?? .twoSpaces
    }

    /// Read with `bool(forKey:)`, which also understands a launch argument's "NO".
    static var checksFormats: Bool { isOn(checksFormatsKey) }

    /// On unless turned off.
    private static func isOn(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) == nil || UserDefaults.standard.bool(forKey: key) }
}

extension JSONFormatter.Indent {
    var title: String {
        switch self {
        case .twoSpaces: String(localized: "2 Spaces")
        case .fourSpaces: String(localized: "4 Spaces")
        case .tab: String(localized: "Tab")
        }
    }
}

/// What Bracket does with documents too big to treat like the rest. Measurements are in
/// docs/decisions/0003-editing-and-large-files.md.
nonisolated enum Limits {
    /// The most text Bracket edits as text, in bytes. Bigger documents are shown as text and edited
    /// as a tree.
    #if os(macOS)
    static let editorSize = 50_000_000
    #else
    static let editorSize = 5_000_000
    #endif
    /// The longest line it edits as text. Text systems lay out a line all at once.
    static let editorLine = 50_000
    /// The longest line it colors, in characters. Each change to a line colors it again.
    static let coloredLine = 5_000
    /// The most text that's read to suggest what to type, in UTF-16 units. It's read for each key.
    static let suggestions = 2_000_000
    #if VIEW_JSON
    // The system stops an extension that uses much more memory than 100 MB. Validating takes about 20
    // times a document's size, and 40 times its schema's.
    static let automaticValidation = 2_000_000
    static let schemaSize = 1_000_000
    #else
    /// The biggest document validated without being asked.
    static let automaticValidation = 5_000_000
    /// The most text that the files of a schema can have in all.
    static let schemaSize = Int.max
    #endif
    /// Bytes that take a moment to validate, about 0.1 seconds.
    static let quickValidation = 200_000
}
