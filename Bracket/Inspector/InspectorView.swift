import BracketCore
import SwiftUI

/// The window's trailing inspector: the selected value and what its schema says about it, or the
/// selected line of a schema's outline.
struct InspectorView: View {
    var session: DocumentSession
    /// On iPhone the inspector is a sheet, with a bar of its own.
    var isSheet = false
    @AppStorage("InspectorPane") private var pane = Pane.value

    enum Pane: String {
        case value, document
    }

    var body: some View {
        #if os(macOS)
        content
        #else
        if isSheet {
            NavigationStack {
                content
                    .navigationTitle(title)
                    .toolbarTitleDisplayMode(.inline)
                    // Without these, the bar takes on the document's title and Back button.
                    .toolbarRole(.navigationStack)
                    .navigationBarBackButtonHidden()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", systemImage: "xmark") {
                                // Commits what's being typed.
                                Platform.releaseKeyboard()
                                session.showsInspector = false
                            }
                        }
                    }
            }
        } else {
            content
        }
        #endif
    }

    private var title: String {
        if let line = outline?.selectedLine { return line.item.name }
        if pane == .value, let summary, let row = summary.selectedRow { return PlaceInspector.title(summary.summary, row) ?? session.fileName }
        guard pane == .value, let tree = session.tree, let selection = session.selection, selection < tree.count else { return session.fileName }
        return tree.key(selection) ?? (selection == JSONTree.root ? session.fileName : String(localized: "Item \(tree.ordinal(selection).formatted())"))
    }

    private var outline: SchemaOutlineModel? { session.outlineShowing }
    /// The summary, while it's showing.
    private var summary: SummaryModel? { session.subject == .document && session.mode == .summary ? session.currentSummary : nil }

    @ViewBuilder private var content: some View {
        if let outline {
            if let line = outline.selectedLine {
                RuleInspector(schema: outline.schema, line: line, isSheet: isSheet)
            } else {
                ContentUnavailableView("No Selection", systemImage: "list.bullet.rectangle", description: Text("Select a line to see its rules."))
                    .frame(maxHeight: .infinity)
            }
        } else {
            Group {
                switch pane {
                case .value:
                    if let summary, let row = summary.selectedRow {
                        PlaceInspector(session: session, model: summary, summary: summary.summary, row: row, isSheet: isSheet)
                    } else if let tree = session.tree, let selection = session.selection, selection < tree.count {
                        ValueInspector(session: session, tree: tree, node: selection, isSheet: isSheet)
                    } else {
                        ContentUnavailableView("No Selection", systemImage: "curlybraces", description: Text("Select a value to see its details."))
                            .frame(maxHeight: .infinity)
                    }
                case .document: DocumentInspector(session: session)
                }
            }
            .safeAreaBar(edge: .top, spacing: 0) {
                Picker("Inspector", selection: $pane) {
                    Text("Value").tag(Pane.value)
                    Text("Document").tag(Pane.document)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, isSheet ? 20 : 12)
                .padding(.vertical, 8)
            }
        }
    }
}

// MARK: - A value

private struct ValueInspector: View {
    var session: DocumentSession
    var tree: JSONTree
    var node: JSONTree.Node
    var isSheet: Bool
    @State private var preview: ContentPreview?

    var body: some View {
        let schemas = session.schemas(for: node)
        let contents = contents(schemas)
        Form {
            Section {
                if !isSheet { header }
                if tree.keyRange(node) != nil { KeyField(session: session, tree: tree, node: node).id(identity) }
                LabeledContent("Type") { TypeMenu(session: session, tree: tree, node: node) }
                ValueEditor(session: session, tree: tree, node: node).id(identity)
            }
            MeaningSection(meaning: tree.recognized(node), notes: session.notes?[node] ?? [])
            ForEach(session.issues.filter { $0.node == node }) { issue in
                IssueSection(session: session, issue: issue)
            }
            if contents != nil, let preview { ContentSection(preview: preview) }
            if let (schema, applying) = schemas, let rule = schema.described(applying).first {
                RuleSections(schema: schema, node: rule, others: applying.certain, matches: applying.matches, heading: String(localized: "Schema")) {
                    session.showRule(at: rule)
                }
            }
            if node != JSONTree.root {
                Section("Location") {
                    CopyRow(title: String(localized: "Path"), text: tree.path(node).expression)
                    CopyRow(title: String(localized: "JSON Pointer"), text: tree.path(node).pointer)
                }
            }
        }
        .formStyle(.grouped)
        .task(id: contents) {
            let new = if let contents { await ContentPreview.make(contents) } else { ContentPreview?.none }
            if !Task.isCancelled { preview = new }
        }
    }

    private func contents(_ schemas: (schema: SchemaDocument, applying: ApplyingSchemas)?) -> ContentPreview.Source? {
        guard tree.kind(node) == .string, let (schema, applying) = schemas, let rule = schema.contentRule(in: applying.certain), let text = tree.string(node)
        else { return nil }
        return ContentPreview.Source(text: text, rule: rule)
    }

    /// Changes with the value, so fields start over with it.
    private var identity: String { "\(node) \(tree.range(node)) \(tree.source.count)" }

    private var header: some View {
        Label {
            Text(tree.key(node) ?? (node == JSONTree.root ? session.fileName : String(localized: "Item \(tree.ordinal(node).formatted())")))
                .font(.headline)
                .lineLimit(2)
                .textSelection(.enabled)
        } icon: {
            Image(systemName: tree.kind(node).symbolName)
                .foregroundStyle(.secondary)
        }
    }
}

private struct KeyField: View {
    var session: DocumentSession
    var tree: JSONTree
    var node: JSONTree.Node
    @State private var key = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        LabeledContent("Key") {
            TextField("Key", text: $key)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                #if !os(macOS)
            .textInputAutocapitalization(.never)
                #endif
                .focused($isFocused)
                .onSubmit(commit)
                .onChange(of: isFocused) { _, focused in if !focused { commit() } }
        }
        .disabled(!session.canEditTree)
        .onAppear { key = tree.key(node) ?? "" }
    }

    private func commit() {
        guard key != tree.key(node), session.canEditTree else { return }
        session.rename(node, to: key)
    }
}

/// The value's type, and a menu to change it.
private struct TypeMenu: View {
    var session: DocumentSession
    var tree: JSONTree
    var node: JSONTree.Node

    var body: some View {
        Menu(tree.kind(node).title) {
            ForEach(JSONKind.allCases, id: \.self) { kind in
                Button(kind.title, systemImage: kind.symbolName) { convert(to: kind) }
                    .disabled(kind == tree.kind(node))
            }
        }
        .fixedSize()
        .disabled(!session.canEditTree)
    }

    /// Keeps as much of the value as the new type can hold.
    private func convert(to kind: JSONKind) {
        let text = tree.string(node) ?? tree.text(node)
        let json: String
        switch kind {
        case .string: json = tree.kind(node).isContainer || tree.kind(node) == .null ? "\"\"" : JSONText.quoted(text)
        case .number: json = ValueEditor.isNumber(text) ? text : text == "true" ? "1" : "0"
        case .boolean: json = ["true", "1"].contains(text) ? "true" : "false"
        case .null: json = "null"
        case .object: json = "{}"
        case .array: json = tree.kind(node) == .null || tree.kind(node) == .object ? "[]" : "[\(tree.text(node))]"
        }
        session.setValue(json, of: node)
    }
}

/// Shows a value in full, and changes it.
private struct ValueEditor: View {
    var session: DocumentSession
    var tree: JSONTree
    var node: JSONTree.Node
    @State private var text = ""
    @FocusState private var isFocused: Bool

    /// Longer text is shown in part, and edited in the document.
    private static let limit = 20_000

    var body: some View {
        switch tree.kind(node) {
        case .string:
            if tree.range(node).count > Self.limit {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: tree.source.prefix(of: tree.range(node), limit: 2_000).text + "…")
                        .textSelection(.enabled)
                    Text("Showing the start of \(tree.range(node).count.formatted(.byteCount(style: .file))) of text.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                TextField("Value", text: $text, prompt: Text("Empty"), axis: .vertical)
                    .labelsHidden()
                    .lineLimit(1...12)
                    .autocorrectionDisabled()
                    .focused($isFocused)
                    .onSubmit(commit)
                    .onChange(of: isFocused) { _, focused in if !focused { commit() } }
                    .disabled(!session.canEditTree)
                    .onAppear { text = tree.string(node) ?? "" }
                    #if !os(macOS)
                .submitLabel(.done)
                .textInputAutocapitalization(.never)
                .onChange(of: text, finishOnReturn)
                    #endif
            }
        case .number:
            LabeledContent("Value") {
                TextField("Value", text: $text)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    #if !os(macOS)
                .keyboardType(.numbersAndPunctuation)
                    #endif
                    .focused($isFocused)
                    .onSubmit(commit)
                    .onChange(of: isFocused) { _, focused in if !focused { commit() } }
                    .disabled(!session.canEditTree)
                    .onAppear { text = tree.text(node) }
            }
        case .boolean:
            Toggle(
                "Value",
                isOn: Binding {
                    tree.boolean(node) ?? false
                } set: {
                    session.setValue($0 ? "true" : "false", of: node)
                }
            )
            .disabled(!session.canEditTree)
        case .null: EmptyView()
        case .object, .array:
            LabeledContent(tree.kind(node) == .object ? "Keys" : "Items", value: tree.childCount(node).formatted())
            LabeledContent("Size", value: tree.range(node).count.formatted(.byteCount(style: .file)))
        }
    }

    #if !os(macOS)
    /// Return adds a line to a field that grows. Here it means Done, as it does on the Mac.
    private func finishOnReturn(_ old: String, _ new: String) {
        guard isFocused, new.count == old.count + 1 else { return }
        let inserted = zip(new, old).first { $0 != $1 }?.0 ?? new.last
        guard inserted?.isNewline == true else { return }
        text = old
        isFocused = false
    }
    #endif

    private func commit() {
        guard session.canEditTree else { return }
        if tree.kind(node) == .number {
            let typed = text.trimmingCharacters(in: .whitespaces)
            guard typed != tree.text(node) else { return }
            guard Self.isNumber(typed) else {
                text = tree.text(node)
                session.notify(String(localized: "“\(typed)” isn’t a number JSON allows. To store it as text, change the type to String."))
                return
            }
            session.setValue(typed, of: node)
        } else if text != tree.string(node) {
            session.setValue(JSONText.quoted(text), of: node)
        }
    }

    static func isNumber(_ text: String) -> Bool { (try? JSONTree.parse(text))?.kind(JSONTree.root) == .number }
}

/// What a value stands for, and what the schema says about having it.
private struct MeaningSection: View {
    var meaning: RecognizedValue?
    var notes: ValueNotes

    var body: some View {
        if meaning != nil || !notes.isEmpty {
            Section {
                switch meaning {
                case .color(let color, let opacity)?:
                    LabeledContent("Color") {
                        HStack(spacing: 6) {
                            ColorSwatch(color: color, opacity: opacity)
                            if opacity < 1 { Text(opacity, format: .percent.precision(.fractionLength(0))) }
                        }
                    }
                case .date(let date, let hasTime)?:
                    LabeledContent("Date") {
                        Text(ReadableDate.text(date, hasTime: hasTime))
                            .textSelection(.enabled)
                    }
                    if hasTime { LabeledContent("When") { Text(date, format: .relative(presentation: .named)) } }
                case .link(let url)? where Platform.opensLinks:
                    Button("Open Link") { Platform.open(url) }
                        .linkButtonStyle()
                        .help(url.absoluteString)
                case .link?, nil: EmptyView()
                }
                if notes.contains(.isDeprecated) { note("The schema says not to use this key anymore.", "strikethrough") }
                if notes.contains(.isUnknown) { note("The schema allows this key, and doesn’t list it.", "questionmark.circle") }
                if notes.contains(.isDefault) { note("This is the default, so it could be left out.", "equal.circle") }
                if notes.contains(.differsFromDefault) { note("This isn’t the default.", "notequal.circle") }
            }
        }
    }

    private func note(_ text: LocalizedStringKey, _ symbol: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).foregroundStyle(.secondary)
        }
        .foregroundStyle(.secondary)
    }
}

/// What's wrong with a value, and the rule it breaks.
private struct IssueSection: View {
    var session: DocumentSession
    var issue: Issue

    var body: some View {
        Section("Problem") {
            Label {
                Text(issue.message)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } icon: {
                Image(systemName: issue.severity == .error ? "exclamationmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(Color(JSONPalette.color(for: issue.severity)))
            }
            if let alternatives = issue.problem?.alternatives, !alternatives.isEmpty {
                DisclosureGroup("Why not each option") {
                    ForEach(alternatives) { alternative in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(alternative.message)
                            Text(alternative.path.isRoot ? String(localized: "Top level") : alternative.path.expression)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            ForEach(session.fixes(for: issue)) { fix in
                Button(fix.title) { session.apply(fix) }
                    .linkButtonStyle()
            }
            if let address = session.missingAddress(for: issue) {
                Button("Download from \(address.host() ?? "")") { session.downloadSchemaFile(address) }
                    .linkButtonStyle()
                    .disabled(session.schemaFiles?.downloading.isEmpty == false)
            }
            if let rule = issue.problem?.rule, !rule.isStandard, let text = ruleText(rule) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Rule")
                        .foregroundStyle(.secondary)
                    CodeText(text)
                }
                Button("Show Rule in Schema") { session.showRule(rule) }
                    .linkButtonStyle()
            }
        }
    }

    /// The rule as the schema has it, such as `"minimum": 1`.
    private func ruleText(_ rule: Problem.Rule) -> String? {
        guard let schema = session.attached?.document, let node = schema.node(of: rule) else { return nil }
        let tree = schema.tree
        let value = JSONFormatter(style: .pretty(.twoSpaces)).string(tree, node: node)
        return "\"\(rule.keyword)\": " + (value.count > 600 ? value.prefix(600) + "…" : value)
    }
}

// MARK: - A rule

/// A line of a schema's outline in full.
private struct RuleInspector: View {
    var schema: SchemaDocument
    var line: SchemaOutlineModel.Line
    var isSheet: Bool

    var body: some View {
        Form {
            if line.item.role == .definitionGroup {
                Section { Text("Schemas that others refer to by name.").foregroundStyle(.secondary) }
            } else {
                if !isSheet {
                    Section {
                        Text(line.item.name)
                            .font(.headline)
                            .textSelection(.enabled)
                    }
                }
                RuleSections(schema: schema, node: line.item.node, isRequired: line.item.isRequired)
                Section("Source") {
                    if let part = schema.otherPart(of: line.item.node) { LabeledContent("File", value: part.name) }
                    CodeText(source)
                    CopyRow(title: String(localized: "JSON Pointer"), text: pointer)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var pointer: String {
        let pointer = schema.tree.path(line.item.node).pointer
        return pointer.isEmpty ? "/" : pointer
    }

    private var source: String {
        let text = JSONFormatter(style: .pretty(.twoSpaces)).string(schema.tree, node: line.item.node)
        return text.count > 4_000 ? text.prefix(4_000) + "…" : text
    }
}

/// What a schema says about the values it applies to.
struct RuleSections: View {
    var schema: SchemaDocument
    var node: JSONTree.Node
    /// More that applies to the same value, such as the choice it fits.
    var others: [JSONTree.Node] = []
    /// The names of the choices it fits.
    var matches: [String] = []
    var heading: String?
    var isRequired = false
    var show: (() -> Void)?

    var body: some View {
        let summary = schema.summary(of: node, with: others)
        let matches = matches.filter { $0 != summary.title }
        Section {
            if let title = summary.title, heading != nil { Text(title).fontWeight(.medium) }
            if let description = summary.description {
                Text(description)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            LabeledContent("Type", value: summary.type)
            if !matches.isEmpty { LabeledContent("Matches", value: matches.formatted(.list(type: .and))) }
            if isRequired { LabeledContent("Required", value: String(localized: "Yes")) }
            ForEach(summary.constraints, id: \.self) { constraint in
                LabeledContent(constraint.name) {
                    Text(verbatim: constraint.value)
                        .font(constraint.isCode ? .callout.monospaced() : nil)
                        .textSelection(.enabled)
                }
            }
            if let value = summary.defaultValue { LabeledContent("Default", value: value) }
            ForEach(summary.flags, id: \.self) { flag in
                Label(flag, systemImage: flag == "Deprecated" ? "exclamationmark.triangle" : "lock")
            }
            if let show {
                Button("Show in Schema", action: show)
                    .linkButtonStyle()
            }
        } header: {
            if let heading { Text(heading) }
        }
        if !summary.allowedValues.isEmpty { values(String(localized: "Allowed Values"), summary.allowedValues) }
        if !summary.examples.isEmpty { values(String(localized: "Examples"), summary.examples) }
        if !summary.custom.isEmpty {
            Section("Custom Keywords") {
                ForEach(summary.custom, id: \.self) { keyword in
                    LabeledContent(keyword.name) {
                        Text(verbatim: keyword.value)
                            .font(keyword.isCode ? .callout.monospaced() : nil)
                            .lineLimit(8)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func values(_ title: String, _ values: [String]) -> some View {
        Section(title) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                Text(verbatim: value)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }
        }
    }
}

// MARK: - The document

private struct DocumentInspector: View {
    var session: DocumentSession

    var body: some View {
        Form {
            Section {
                LabeledContent("Size", value: session.analysis.source.count.formatted(.byteCount(style: .file)))
                LabeledContent("Encoding", value: session.encoding.name)
                if let tree = session.tree {
                    LabeledContent("Values", value: tree.count.formatted())
                    LabeledContent("Levels", value: tree.depth.formatted())
                }
            }
            if let schema = session.analysis.schema {
                Section("Schema") {
                    LabeledContent("Dialect", value: schema.dialect.name)
                    if case .supported(isDeclared: false) = schema.dialect {
                        Text("This schema doesn’t say which draft it uses, so Bracket reads it as Draft 2020-12.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    if !schema.dialect.isSupported {
                        Text(
                            "Bracket checks and validates only with Draft 2020-12. You can still edit this schema and read its outline."
                        )
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
                    LabeledContent("Schemas", value: schema.schemas.count.formatted())
                }
            } else if let attached = session.attached {
                Section("Schema") {
                    LabeledContent("Name", value: attached.name)
                    if let document = attached.document { LabeledContent("Dialect", value: document.dialect.name) }
                    if let message = attached.unavailable ?? attached.message {
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Button("Detach Schema") { session.detachSchema() }
                        .linkButtonStyle()
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Pieces

/// Something short with a button to copy it.
struct CopyRow: View {
    var title: String
    var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: text)
                    .font(.callout.monospaced())
                    .lineLimit(3)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                Button("Copy \(title)", systemImage: "doc.on.doc") { Platform.copy(text) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Copy")
            }
        }
    }
}

/// JSON set as code.
struct CodeText: View {
    var json: String

    init(_ json: String) { self.json = json }

    var body: some View {
        Text(JSONPalette.highlighted(json))
            .font(.callout.monospaced())
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
