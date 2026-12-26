import BracketCore
import SwiftUI

/// The rules for highlighting: those for every document, and those that go with a schema.
struct HighlightRulesView: View {
    /// The document they're shown from, if there is one. Its schema can have rules of its own.
    var session: DocumentSession?
    @State private var editing: Editing?

    private struct Editing: Identifiable {
        var rule: HighlightRule
        /// `nil` for every document.
        var schema: String?
        var isNew: Bool
        var id: UUID { rule.id }
    }

    private struct Group: Identifiable {
        /// `nil` for every document.
        var schema: String?
        var title: String
        var id: String { schema ?? "" }
    }

    private var appearance: Appearance { .shared }

    private var groups: [Group] {
        var groups = [Group(title: String(localized: "All Documents"))]
        let current = session?.schemaKey
        if let current, let title = session?.schemaTitle {
            groups.insert(Group(schema: current, title: String(localized: "Documents That Use “\(title)”")), at: 0)
        }
        let others = appearance.rules.schemas.filter { $0.key != current && !$0.value.rules.isEmpty }.sorted { $0.value.name < $1.value.name }
        return groups + others.map { Group(schema: $0.key, title: String(localized: "Documents That Use “\($0.value.name)”")) }
    }

    var body: some View {
        Form {
            ForEach(groups) { group in
                Section {
                    ForEach(rules(group.schema)) { rule in row(rule, in: group) }
                        .onDelete { offsets in change(group.schema) { $0.remove(atOffsets: offsets) } }
                        .onMove { offsets, destination in change(group.schema) { $0.move(fromOffsets: offsets, toOffset: destination) } }
                    addMenu(group.schema)
                } header: {
                    Text(group.title)
                } footer: {
                    if group.id == groups.last?.id {
                        Text("The first rule that fits a value decides how it looks. Rules for a schema come before the ones for all documents.")
                            .settingsFooter()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { editing in
            RuleEditor(rule: editing.rule, isNew: editing.isNew) { rule in
                change(editing.schema) { rules in
                    if let index = rules.firstIndex(where: { $0.id == rule.id }) { rules[index] = rule } else { rules.append(rule) }
                }
            } onDelete: {
                change(editing.schema) { $0.removeAll { $0.id == editing.rule.id } }
            }
        }
    }

    private func row(_ rule: HighlightRule, in group: Group) -> some View {
        HStack(spacing: 10) {
            Button {
                editing = Editing(rule: rule, schema: group.schema, isNew: false)
            } label: {
                HStack(spacing: 10) {
                    EffectSample(effect: rule.effect)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(rule.summary)
                            .foregroundStyle(rule.isEnabled ? .primary : .secondary)
                        Text(rule.subject)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Edits the rule")
            Toggle(
                "On",
                isOn: Binding {
                    rule.isEnabled
                } set: { isOn in
                    change(group.schema) { rules in
                        if let index = rules.firstIndex(where: { $0.id == rule.id }) { rules[index].isEnabled = isOn }
                    }
                }
            )
            .labelsHidden()
        }
    }

    private func addMenu(_ schema: String?) -> some View {
        Menu("Add", systemImage: "plus") {
            Button("Rule…") { editing = Editing(rule: HighlightRule(effect: .teal), schema: schema, isNew: true) }
            Section("Starter Sets") {
                ForEach(HighlightRule.Starter.allCases, id: \.self) { set in
                    Button(set.title) { change(schema) { $0.append(contentsOf: set.rules) } }
                }
            }
        }
        #if os(macOS)
        .menuStyle(.button)
        .fixedSize()
        #endif
    }

    private func rules(_ schema: String?) -> [HighlightRule] {
        schema.map { appearance.rules.schemas[$0]?.rules ?? [] } ?? appearance.rules.everywhere
    }

    private func change(_ schema: String?, _ change: (inout [HighlightRule]) -> Void) {
        guard let schema else {
            change(&appearance.rules.everywhere)
            return
        }
        var group = appearance.rules.schemas[schema] ?? .init(name: session?.schemaTitle ?? schema, rules: [])
        change(&group.rules)
        appearance.rules.schemas[schema] = group.rules.isEmpty ? nil : group
    }
}

/// Edits one rule.
private struct RuleEditor: View {
    @State var rule: HighlightRule
    var isNew: Bool
    var onSave: (HighlightRule) -> Void
    var onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Keys", text: $rule.keys, prompt: Text("Any key"))
                        .codeField()
                    Picker("Value", selection: $rule.condition) {
                        ForEach(HighlightRule.Condition.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if rule.condition.takesValue {
                        TextField("Text or Number", text: $rule.value, prompt: Text(rule.condition == .equals ? "error, fatal" : ""))
                            .codeField()
                    }
                } footer: {
                    Text(rule.condition.help)
                        .settingsFooter()
                }
                Section {
                    Picker("Show As", selection: $rule.effect) {
                        ForEach(HighlightRule.Effect.allCases, id: \.self) { effect in
                            Label {
                                Text(effect.title)
                            } icon: {
                                if let tint = effect.tint { Image(systemName: "circle.fill").foregroundStyle(Color(tint)) }
                            }
                            .tag(effect)
                        }
                    }
                    LabeledContent("Example") { EffectSample(effect: rule.effect) }
                }
                if !isNew {
                    Section {
                        Button("Delete Rule", role: .destructive) {
                            onDelete()
                            dismiss()
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? "New Rule" : "Edit Rule")
            #if !os(macOS)
            .toolbarTitleDisplayMode(.inline)
            .toolbarRole(.navigationStack)
            .navigationBarBackButtonHidden()
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    #if os(macOS)
                    Button("Cancel") { dismiss() }
                    #else
                    Button("Close", systemImage: "xmark") { dismiss() }
                    #endif
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Add" : "Done") {
                        onSave(rule)
                        dismiss()
                    }
                    .disabled(!rule.isComplete)
                }
            }
        }
        #if os(macOS)
        .frame(width: 420, height: 380)
        #endif
    }
}

/// How an effect looks.
private struct EffectSample: View {
    var effect: HighlightRule.Effect

    var body: some View {
        Text(verbatim: "abc")
            .font(.callout.monospaced())
            .bold(effect == .bold)
            .foregroundStyle(effect == .dim ? JSONPalette.color(.punctuation) : .primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(effect.background.map { Color($0) } ?? .clear, in: .rect(cornerRadius: 5))
            .accessibilityLabel(effect.title)
    }
}

/// The rules on their own, over a document.
struct HighlightRulesSheet: View {
    var session: DocumentSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            HighlightRulesView(session: session)
                .navigationTitle("Highlight Rules")
                #if !os(macOS)
            .toolbarTitleDisplayMode(.inline)
            // Without these, the bar takes on the document's title and Back button.
            .toolbarRole(.navigationStack)
            .navigationBarBackButtonHidden()
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        #if os(macOS)
                        Button("Done") { dismiss() }
                        #else
                        Button("Done", systemImage: "checkmark") { dismiss() }
                        #endif
                    }
                }
        }
        #if os(macOS)
        .frame(width: 520, height: 520)
        #endif
    }
}

extension View {
    /// For text that has to stay exactly as it's typed.
    fileprivate func codeField() -> some View {
        autocorrectionDisabled()
            .monospaced()
            #if !os(macOS)
        .textInputAutocapitalization(.never)
            #endif
    }
}

extension HighlightRule {
    /// Whether it says enough to match something.
    var isComplete: Bool {
        let hasKeys = !keys.trimmingCharacters(in: .whitespaces).isEmpty
        switch condition {
        case .anything: return hasKeys
        case .greaterThan, .lessThan: return Double(value.trimmingCharacters(in: .whitespaces)) != nil
        case .equals, .contains: return !value.trimmingCharacters(in: .whitespaces).isEmpty
        case .isEmpty, .isNull, .differsFromDefault: return true
        }
    }

    /// Such as “Is error, fatal”.
    var summary: String {
        switch condition {
        case .anything: String(localized: "Is anything")
        case .equals: String(localized: "Is \(value)")
        case .contains: String(localized: "Contains \(value)")
        case .greaterThan: String(localized: "Is more than \(value)")
        case .lessThan: String(localized: "Is less than \(value)")
        case .isEmpty: String(localized: "Is empty text")
        case .isNull: String(localized: "Is null")
        case .differsFromDefault: String(localized: "Isn’t the default")
        }
    }

    /// The keys it's for.
    var subject: String {
        let keys = keys.trimmingCharacters(in: .whitespaces)
        return keys.isEmpty ? String(localized: "Any key") : keys
    }
}

extension HighlightRule.Condition {
    var title: LocalizedStringKey {
        switch self {
        case .anything: "Is Anything"
        case .equals: "Is"
        case .contains: "Contains"
        case .greaterThan: "Is More Than"
        case .lessThan: "Is Less Than"
        case .isEmpty: "Is Empty Text"
        case .isNull: "Is Null"
        case .differsFromDefault: "Isn’t the Default"
        }
    }

    var help: LocalizedStringKey {
        switch self {
        case .anything: "Separate keys with commas. Use * for any text, such as *_id."
        case .equals: "Separate keys, and values, with commas. Use * for any text in a key, such as *_id. Capital letters matter in keys, and not in values."
        case .differsFromDefault: "For documents with a schema that gives default values."
        default: "Separate keys with commas. Use * for any text in a key, such as *_id."
        }
    }
}

extension HighlightRule.Effect {
    var title: LocalizedStringKey {
        switch self {
        case .red: "Red"
        case .orange: "Orange"
        case .yellow: "Yellow"
        case .green: "Green"
        case .teal: "Teal"
        case .blue: "Blue"
        case .purple: "Purple"
        case .pink: "Pink"
        case .bold: "Bold"
        case .dim: "Dim"
        }
    }
}

extension HighlightRule.Starter {
    var title: LocalizedStringKey {
        switch self {
        case .logs: "Logs"
        case .responses: "API Responses"
        case .configuration: "Configuration"
        case .translations: "Translations"
        }
    }
}
