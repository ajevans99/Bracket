import AppIntents
import BracketCore
import Foundation
import UniformTypeIdentifiers

// Bracket's actions in Shortcuts. All but the last work without opening the app: they take text, or a
// file that Shortcuts reads as text, and give text back.

// MARK: Validate

struct ValidateJSONIntent: AppIntent {
    static let title: LocalizedStringResource = "Validate JSON"
    static let description = IntentDescription(
        "Checks that text is valid JSON. With a JSON Schema, also checks that it’s what the schema allows, and lists what isn’t and what the schema says about the rest.",
        categoryName: "Check", searchKeywords: ["schema", "lint", "check"], resultValueName: "Validation")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "JSON", inputOptions: String.IntentInputOptions(multiline: true, autocorrect: false, smartQuotes: false, smartDashes: false))
    var json: String

    @Parameter(
        title: "Schema", description: "A JSON Schema to check against. Without one, only the JSON itself is checked.", supportedContentTypes: [.json, .text])
    var schema: IntentFile?

    @Parameter(title: "Check Formats", description: "Whether text has to fit formats the schema gives, such as an email address or a date.", default: true)
    var checksFormats: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Validate \(\.$json) with \(\.$schema)") { \.$checksFormats }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<ValidationResult> {
        let schemaText = try schema.map { file in
            guard let (text, _) = FileEncoding.decode(file.data) else { throw IntentFailure("“\(file.filename)” isn’t text.") }
            return text.string
        }
        let validation = try await inBackground { [json, checksFormats] in
            try await JSONActions.validate(json, schema: schemaText, checksFormats: checksFormats)
        }
        return .result(value: ValidationResult(validation))
    }
}

struct ValidationResult: TransientAppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Validation"

    @Property(title: "Is Valid")
    var isValid: Bool

    @Property(title: "Number of Problems")
    var count: Int

    /// Such as `items[1].quantity: Must be at least 1.`
    @Property(title: "Problems")
    var problems: [String]

    @Property(title: "Paths")
    var paths: [String]

    /// What the schema says about the values that fit it, such as descriptions and custom keywords.
    @Property(title: "Annotations")
    var annotations: [AnnotationResult]

    init() {
        isValid = true
        count = 0
        problems = []
        paths = []
        annotations = []
    }

    init(_ validation: JSONActions.Validation) {
        self.init()
        isValid = validation.isValid
        count = validation.total
        problems = validation.problems.map(\.line)
        paths = validation.problems.map(\.path)
        annotations = validation.annotations.map(AnnotationResult.init)
    }

    var displayRepresentation: DisplayRepresentation {
        guard !isValid else { return DisplayRepresentation(title: "Valid", image: .init(systemName: "checkmark.circle")) }
        return DisplayRepresentation(
            title: count == 1 ? "1 problem" : "\(count) problems", subtitle: "\(problems.first ?? "")", image: .init(systemName: "exclamationmark.circle"))
    }
}

/// Something a schema says about a value, such as that it's deprecated.
struct AnnotationResult: TransientAppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Annotation"

    @Property(title: "Path")
    var path: String

    /// Such as `deprecated` or `x-unit`.
    @Property(title: "Keyword")
    var keyword: String

    @Property(title: "Value")
    var value: String

    init() {
        path = ""
        keyword = ""
        value = ""
    }

    init(_ annotation: ValueAnnotation) {
        self.init()
        path = annotation.path.expression
        keyword = annotation.keyword
        value = annotation.value
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(path.isEmpty ? keyword : "\(path): \(keyword)")", subtitle: "\(value)")
    }
}

// MARK: Get and set

struct GetJSONValueIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Value from JSON"
    static let description = IntentDescription(
        "Gets the value at a path, such as items[2].price or /items/2/price. Text comes without its quotation marks, and objects and arrays as JSON.",
        categoryName: "Read and Change", searchKeywords: ["path", "key", "pointer", "extract"], resultValueName: "Value")
    static let supportedModes: IntentModes = .background

    enum WhenMissing: String, AppEnum {
        case stop, nothing

        static let typeDisplayRepresentation: TypeDisplayRepresentation = "If Nothing Is There"
        static let caseDisplayRepresentations: [WhenMissing: DisplayRepresentation] = [.stop: "Stop with an Error", .nothing: "Return Nothing"]
    }

    @Parameter(title: "Path", inputOptions: String.IntentInputOptions(capitalizationType: .none, autocorrect: false, smartQuotes: false, smartDashes: false))
    var path: String

    @Parameter(title: "JSON", inputOptions: String.IntentInputOptions(multiline: true, autocorrect: false, smartQuotes: false, smartDashes: false))
    var json: String

    @Parameter(title: "If Nothing Is There", default: .stop)
    var whenMissing: WhenMissing

    static var parameterSummary: some ParameterSummary {
        Summary("Get \(\.$path) from \(\.$json)") { \.$whenMissing }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String?> {
        let value = try await inBackground { [json, path] in try JSONActions.value(in: json, at: path) }
        if value == nil, whenMissing == .stop { throw IntentFailure(JSONActions.missing(path, in: json).message) }
        return .result(value: value)
    }
}

struct SetJSONValueIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Value in JSON"
    static let description = IntentDescription(
        "Changes the value at a path and leaves the rest as it was, spacing included. Adds a key that isn’t there yet.",
        categoryName: "Read and Change", searchKeywords: ["path", "key", "edit", "replace"], resultValueName: "JSON")
    static let supportedModes: IntentModes = .background

    enum Kind: String, AppEnum {
        case automatic, text, json

        static let typeDisplayRepresentation: TypeDisplayRepresentation = "Kind of Value"
        static let caseDisplayRepresentations: [Kind: DisplayRepresentation] = [
            .automatic: DisplayRepresentation(title: "Automatic", subtitle: "JSON if it reads as JSON, and text otherwise"), .text: "Text", .json: "JSON",
        ]

        fileprivate var value: JSONActions.ValueKind {
            switch self {
            case .automatic: .automatic
            case .text: .text
            case .json: .json
            }
        }
    }

    @Parameter(title: "Path", inputOptions: String.IntentInputOptions(capitalizationType: .none, autocorrect: false, smartQuotes: false, smartDashes: false))
    var path: String

    @Parameter(title: "New Value", inputOptions: String.IntentInputOptions(autocorrect: false, smartQuotes: false, smartDashes: false))
    var value: String

    @Parameter(title: "JSON", inputOptions: String.IntentInputOptions(multiline: true, autocorrect: false, smartQuotes: false, smartDashes: false))
    var json: String

    @Parameter(title: "Kind of Value", default: .automatic)
    var kind: Kind

    static var parameterSummary: some ParameterSummary {
        Summary("Set \(\.$path) to \(\.$value) in \(\.$json)") { \.$kind }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: try await inBackground { [value, kind = kind.value, json, path] in try JSONActions.set(value, as: kind, in: json, at: path) })
    }
}

// MARK: Format

struct FormatJSONIntent: AppIntent {
    static let title: LocalizedStringResource = "Format JSON"
    static let description = IntentDescription(
        "Lays out JSON with one value on each line, or removes the space between values. Values stay exactly as they were written.",
        categoryName: "Read and Change", searchKeywords: ["pretty print", "minify", "indent", "sort"], resultValueName: "JSON")
    static let supportedModes: IntentModes = .background

    enum Layout: String, AppEnum {
        case twoSpaces, fourSpaces, tabs, minified

        static let typeDisplayRepresentation: TypeDisplayRepresentation = "Layout"
        static let caseDisplayRepresentations: [Layout: DisplayRepresentation] = [
            .twoSpaces: "Indented by 2 Spaces", .fourSpaces: "Indented by 4 Spaces", .tabs: "Indented by Tabs", .minified: "Minified",
        ]

        fileprivate var style: JSONFormatter.Style {
            switch self {
            case .twoSpaces: .pretty(.twoSpaces)
            case .fourSpaces: .pretty(.fourSpaces)
            case .tabs: .pretty(.tab)
            case .minified: .minified
            }
        }
    }

    @Parameter(title: "JSON", inputOptions: String.IntentInputOptions(multiline: true, autocorrect: false, smartQuotes: false, smartDashes: false))
    var json: String

    @Parameter(title: "Layout", default: .twoSpaces)
    var layout: Layout

    @Parameter(title: "Sort Keys", default: false)
    var sortsKeys: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Format \(\.$json) \(\.$layout)") { \.$sortsKeys }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: try await inBackground { [json, style = layout.style, sortsKeys] in try JSONActions.format(json, style: style, sortsKeys: sortsKeys) })
    }
}

// MARK: Compare

struct CompareJSONIntent: AppIntent {
    static let title: LocalizedStringResource = "Compare JSON"
    static let description = IntentDescription(
        "Lists the values that were added, removed, or changed. Spacing and the order of keys don’t count.",
        categoryName: "Check", searchKeywords: ["diff", "difference", "changes"], resultValueName: "Comparison")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Before", inputOptions: String.IntentInputOptions(multiline: true, autocorrect: false, smartQuotes: false, smartDashes: false))
    var before: String

    @Parameter(title: "After", inputOptions: String.IntentInputOptions(multiline: true, autocorrect: false, smartQuotes: false, smartDashes: false))
    var after: String

    static var parameterSummary: some ParameterSummary { Summary("Compare \(\.$before) with \(\.$after)") }

    func perform() async throws -> some IntentResult & ReturnsValue<ComparisonResult> {
        .result(value: ComparisonResult(try await inBackground { [before, after] in try JSONActions.compare(before, after) }))
    }
}

struct ComparisonResult: TransientAppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Comparison"

    @Property(title: "Is the Same")
    var isSame: Bool

    @Property(title: "Number of Differences")
    var count: Int

    /// Such as `price: 10 → 12`.
    @Property(title: "Changed")
    var changed: [String]

    @Property(title: "Added")
    var added: [String]

    @Property(title: "Removed")
    var removed: [String]

    init() {
        isSame = true
        count = 0
        changed = []
        added = []
        removed = []
    }

    init(_ comparison: JSONActions.Comparison) {
        self.init()
        isSame = comparison.total == 0
        count = comparison.total
        changed = comparison.changed
        added = comparison.added
        removed = comparison.removed
    }

    var displayRepresentation: DisplayRepresentation {
        guard !isSame else { return DisplayRepresentation(title: "No differences", image: .init(systemName: "equal.circle")) }
        return DisplayRepresentation(
            title: count == 1 ? "1 difference" : "\(count) differences", subtitle: "\((changed + added + removed).first ?? "")",
            image: .init(systemName: "arrow.left.arrow.right"))
    }
}

// MARK: Draft a schema

struct DraftSchemaIntent: AppIntent {
    static let title: LocalizedStringResource = "Draft Schema from JSON"
    static let description = IntentDescription(
        "Writes a JSON Schema that describes a sample. It’s a starting point: a sample shows what’s there, not what’s allowed.",
        categoryName: "Check", searchKeywords: ["generate", "infer"], resultValueName: "Schema")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "JSON", inputOptions: String.IntentInputOptions(multiline: true, autocorrect: false, smartQuotes: false, smartDashes: false))
    var json: String

    @Parameter(title: "Title")
    var schemaTitle: String?

    @Parameter(title: "Require Keys That Are Always Present", default: true)
    var requiresKeys: Bool

    @Parameter(title: "Recognize Formats", description: "Whether to look for dates, email addresses, and other formats in text.", default: true)
    var detectsFormats: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Draft a schema from \(\.$json)") {
            \.$schemaTitle
            \.$requiresKeys
            \.$detectsFormats
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let schema = try await inBackground { [json, schemaTitle, requiresKeys, detectsFormats] in
            try JSONActions.draftSchema(from: json, title: schemaTitle, requiresKeys: requiresKeys, detectsFormats: detectsFormats)
        }
        return .result(value: schema)
    }
}

// MARK: New document

struct NewDocumentIntent: AppIntent {
    static let title: LocalizedStringResource = "New Document from Clipboard"
    static let description = IntentDescription(
        "Opens a new document in Bracket with the text on the clipboard, or text you give it.",
        categoryName: "Open", searchKeywords: ["paste", "create"])
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Text", description: "What to put in the document instead of what’s on the clipboard.")
    var text: String?

    static var parameterSummary: some ParameterSummary {
        Summary("New document from the clipboard") { \.$text }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let text = text ?? Platform.clipboardText, !text.isEmpty else { throw IntentFailure("There’s no text on the clipboard.") }
        #if os(macOS)
        DocumentOpener.open(newDocumentWith: text)
        #else
        try DocumentOpener.open(newDocumentWith: text)
        #endif
        return .result()
    }
}

// MARK: Shortcuts that come ready to use

struct BracketShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: NewDocumentIntent(),
            phrases: ["New \(.applicationName) document from the clipboard", "Open the clipboard in \(.applicationName)", "Paste in \(.applicationName)"],
            shortTitle: "New from Clipboard", systemImageName: "doc.on.clipboard")
        AppShortcut(
            intent: ValidateJSONIntent(), phrases: ["Validate JSON with \(.applicationName)", "Check JSON with \(.applicationName)"],
            shortTitle: "Validate JSON", systemImageName: "checkmark.circle")
        AppShortcut(
            intent: FormatJSONIntent(), phrases: ["Format JSON with \(.applicationName)"], shortTitle: "Format JSON", systemImageName: "text.alignleft")
        AppShortcut(
            intent: CompareJSONIntent(), phrases: ["Compare JSON with \(.applicationName)"], shortTitle: "Compare JSON",
            systemImageName: "arrow.left.arrow.right")
    }

    static let shortcutTileColor: ShortcutTileColor = .teal
}

// MARK: Errors

/// An error that Shortcuts shows as it's written.
nonisolated struct IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    var message: String

    init(_ message: String) { self.message = message }

    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

/// Does an action's work off the main actor, and says what went wrong in its own words. Shortcuts
/// replaces other errors with one that says nothing.
@concurrent
nonisolated private func inBackground<Value: Sendable>(_ action: @Sendable () async throws -> Value) async throws -> Value {
    do {
        return try await action()
    } catch let error as any LocalizedError {
        throw IntentFailure(error.errorDescription ?? error.localizedDescription)
    }
}
