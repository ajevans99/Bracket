import BracketCore
import SwiftUI
import UniformTypeIdentifiers

/// Drafts a schema from the document, to edit, save, copy, or validate with right away.
struct SchemaDraftSheet: View {
    var session: DocumentSession
    @State private var options = Options()
    /// Options chosen after the draft was edited, until someone says the edits can go.
    @State private var newOptions: Options?
    @State private var draft: AttachedSchema?
    @State private var isAskingToReplace = false
    @State private var isAskingToClose = false
    @State private var isSaving = false
    @Environment(\.dismiss) private var dismiss

    private struct Options: Hashable {
        var requiresKeys = true
        var detectsFormats = true
    }

    private var isTyping: Bool { draft?.editor?.isFocused ?? false }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                #if os(iOS)
                // Leaves the text what little room there is above the keyboard.
                if !isTyping { header }
                #else
                header
                #endif
                editor
            }
            .padding([.horizontal, .bottom])
            #if os(macOS)
            .padding(.top)
            #else
            // Behind the keyboard too, which shows what's under its rounded corners.
            .background { Color(uiColor: .systemGroupedBackground).ignoresSafeArea() }
            .animation(.snappy(duration: 0.2), value: isTyping)
            #endif
            .navigationTitle("Draft Schema")
            #if !os(macOS)
            .toolbarTitleDisplayMode(.inline)
            // Without these, the bar takes on the document's title and Back button.
            .toolbarRole(.navigationStack)
            .navigationBarBackButtonHidden()
            #endif
            .toolbar { toolbarContent }
        }
        .interactiveDismissDisabled(draft?.isEdited ?? false)
        #if os(macOS)
        .frame(width: 560, height: 600)
        #endif
        .fileExporter(
            isPresented: $isSaving, item: draft?.text.map(SchemaFile.init), contentTypes: [.json], defaultFilename: session.draftName
        ) { result in
            guard case .success(let url) = result else { return }
            if !session.isSchema { session.attachSchema(at: url) }
            dismiss()
        }
        .fileExporterFilenameLabel("Save As:")
        .fileDialogConfirmationLabel("Save")
        .task(id: options) {
            guard let tree = session.tree else { return }
            var maker = SchemaDraft(title: session.fileURL?.deletingPathExtension().lastPathComponent)
            maker.requiresKeys = options.requiresKeys
            maker.detectsFormats = options.detectsFormats
            guard let text = await Self.make(maker, tree), !Task.isCancelled else { return }
            if let draft {
                draft.replaceDraft(text)
            } else {
                let made = AttachedSchema(draft: text, name: session.draftName)
                made.load()
                draft = made
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 10) {
                Toggle("Require keys that are always present", isOn: option(\.requiresKeys))
                Divider()
                Toggle("Recognize dates, email addresses, and other formats", isOn: option(\.detectsFormats))
            }
            #if os(macOS)
            .toggleStyle(DraftToggleStyle())
            #endif
            .padding(12)
            .background(Self.cardStyle, in: .rect(cornerRadius: Self.cardRadius))
            .confirmationDialog("Replace your changes?", isPresented: $isAskingToReplace, titleVisibility: .visible) {
                Button("Draft Again", role: .destructive) { if let newOptions { options = newOptions } }
            } message: {
                Text("Changing this drafts the schema again, without what you changed.")
            }
            Text("A draft describes only what this document has. Add descriptions, limits, and allowed values to finish it.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
        }
    }

    private var editor: some View {
        ZStack {
            if let draft, let editor = draft.editor {
                #if os(macOS)
                CodeEditor(model: editor, ownUndoManager: draft.undoManager)
                #else
                CodeEditor(model: editor, showsLineNumbers: false, ownUndoManager: draft.undoManager)
                #endif
            } else if let text = draft?.text {
                TextReader(source: SourceText(text))
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Self.cardStyle)
        .clipShape(.rect(cornerRadius: Self.cardRadius))
    }

    #if os(macOS)
    private static let cardStyle = AnyShapeStyle(.background.secondary)
    private static let cardRadius: CGFloat = 8
    #elseif os(visionOS)
    private static let cardStyle = AnyShapeStyle(.regularMaterial)
    private static let cardRadius: CGFloat = 16
    #else
    private static let cardStyle = AnyShapeStyle(Color(uiColor: .secondarySystemGroupedBackground))
    private static let cardRadius: CGFloat = 20
    #endif

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Group {
                #if os(macOS)
                Button("Cancel", action: close)
                #else
                Button("Close", systemImage: "xmark", action: close)
                #endif
            }
            .confirmationDialog("Discard your changes?", isPresented: $isAskingToClose, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { dismiss() }
            } message: {
                Text("To keep the draft, attach it or save it.")
            }
        }
        #if os(macOS)
        ToolbarItem { Button("Copy", action: copy).disabled(draft == nil) }
        ToolbarItem { Button("Save…") { isSaving = true }.disabled(draft == nil) }
        #else
        ToolbarItem(placement: .primaryAction) {
            Menu("More", systemImage: "ellipsis") {
                ControlGroup {
                    Button("Undo", systemImage: "arrow.uturn.backward") { draft?.undoManager.undo() }
                    Button("Redo", systemImage: "arrow.uturn.forward") { draft?.undoManager.redo() }
                }
                Button("Copy", systemImage: "doc.on.doc", action: copy)
                Button("Save to Files…", systemImage: "folder") { isSaving = true }
            }
            .disabled(draft == nil)
        }
        #endif
        ToolbarItem(placement: .confirmationAction) {
            if isTyping, Self.hasOnscreenKeyboard {
                Button("Done", systemImage: "checkmark") { Platform.releaseKeyboard() }
            } else {
                Button("Attach") {
                    if let draft { session.attachDraft(draft) }
                    dismiss()
                }
                .disabled(draft == nil || session.isSchema)
                .help("Validate this document with the draft, without saving it as a file")
            }
        }
    }

    #if os(iOS)
    private static let hasOnscreenKeyboard = true
    #else
    private static let hasOnscreenKeyboard = false
    #endif

    /// An option, which asks before it replaces edits.
    private func option(_ path: WritableKeyPath<Options, Bool>) -> Binding<Bool> {
        Binding {
            options[keyPath: path]
        } set: { value in
            var changed = options
            changed[keyPath: path] = value
            guard draft?.isEdited == true else {
                options = changed
                return
            }
            newOptions = changed
            isAskingToReplace = true
        }
    }

    private func close() {
        if draft?.isEdited == true { isAskingToClose = true } else { dismiss() }
    }

    private func copy() {
        guard let text = draft?.text else { return }
        Platform.copy(text, as: .json)
    }

    @concurrent
    private static func make(_ options: SchemaDraft, _ tree: JSONTree) async -> String? {
        try? options.make(from: tree, indent: Preferences.indent)
    }
}

#if os(macOS)
/// A switch at the trailing edge, like a form's.
private struct DraftToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
                .accessibilityHidden(true)
            Spacer()
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
    }
}
#endif
