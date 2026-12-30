import Foundation

/// Human-readable diagnostics from the package, separate from schema keywords and document text.
/// String tables work with SwiftPM on both Darwin and Linux. English keys are also the fallback.
enum CoreStrings {
    /// Allows a scoped locale in tests without changing process-wide preferences.
    @TaskLocal static var language: String?

    struct Message {
        let english: String
        let localized: String

        init(verbatim: String) {
            english = verbatim
            localized = verbatim
        }

        fileprivate init(english: String, localized: String) {
            self.english = english
            self.localized = localized
        }
    }

    static func text(_ key: String, _ arguments: String...) -> String {
        render(template(key), arguments)
    }

    /// Retain the original English message as a stable deduplication identity. A translation must
    /// not change how many validation problems are reported when two rules make the same demand.
    static func message(_ key: String, _ arguments: Message...) -> Message {
        let english = render(key, arguments.map(\.english))
        let translation = template(key)
        let localized =
            translation == key && arguments.allSatisfy { $0.english == $0.localized }
            ? english : render(translation, arguments.map(\.localized))
        return Message(english: english, localized: localized)
    }

    static func join(_ messages: [Message], separator: String) -> Message {
        Message(
            english: messages.map(\.english).joined(separator: separator),
            localized: messages.map(\.localized).joined(separator: template(separator)))
    }

    private static func template(_ key: String) -> String {
        let bundle: Bundle =
            language.flatMap { language in
                // SwiftPM can canonicalize resource folder spelling (for example zh-Hans → zh-hans).
                Bundle.module.localizations.first { $0.caseInsensitiveCompare(language) == .orderedSame }
            }.flatMap { Bundle.module.url(forResource: $0, withExtension: "lproj") }.flatMap(Bundle.init(url:)) ?? .module
        return bundle.localizedString(forKey: key, value: key, table: "Diagnostics")
    }

    private static func render(_ template: String, _ arguments: [String]) -> String {
        guard !arguments.isEmpty else { return template }
        // Arguments are opaque strings: numbers and user-provided values retain their exact spelling.
        return String(format: template, arguments: arguments.map { $0 as CVarArg })
    }
}
