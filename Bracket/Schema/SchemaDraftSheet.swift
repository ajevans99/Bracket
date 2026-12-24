import BracketCore
import SwiftUI
import UniformTypeIdentifiers

/// Drafts a schema from the document, to save, copy, or validate with right away.
struct SchemaDraftSheet: View {
    var session: DocumentSession
    @State private var requiresKeys = true
    @State private var detectsFormats = true
    @State private var draft: String?
    @State private var isSaving = false
    @Environment(\.dismiss) private var dismiss

    private struct Options: Hashable {
        var requiresKeys: Bool
        var detectsFormats: Bool
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Form {
                    Section {
                        Toggle("Require keys that are always present", isOn: $requiresKeys)
                        Toggle("Recognize dates, email addresses, and other formats", isOn: $detectsFormats)
                    } footer: {
                        Text("A draft describes only what this document has. Add descriptions, limits, and allowed values to finish it.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Section {
                        ZStack {
                            if let draft {
                                CodeText(draft.count > 20_000 ? draft.prefix(20_000) + "…" : draft)
                            } else {
                                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                            }
                        }
                    }
                }
                .formStyle(.grouped)
            }
            .navigationTitle("Draft Schema")
            #if !os(macOS)
            .toolbarTitleDisplayMode(.inline)
            // Without these, the bar takes on the document's title and Back button.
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
                #if os(macOS)
                ToolbarItem { Button("Copy", action: copy).disabled(draft == nil) }
                ToolbarItem { Button("Save…") { isSaving = true }.disabled(draft == nil) }
                #else
                ToolbarItem(placement: .primaryAction) {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Copy", systemImage: "doc.on.doc", action: copy)
                        Button("Save to Files…", systemImage: "folder") { isSaving = true }
                    }
                    .disabled(draft == nil)
                }
                #endif
                ToolbarItem(placement: .confirmationAction) {
                    Button("Attach") {
                        if let draft { session.attachDraft(draft) }
                        dismiss()
                    }
                    .disabled(draft == nil || session.isSchema)
                    .help("Validate this document with the draft, without saving it")
                }
            }
        }
        #if os(macOS)
        .frame(width: 560, height: 600)
        #endif
        .fileExporter(isPresented: $isSaving, item: draft.map(SchemaFile.init), contentTypes: [.json], defaultFilename: fileName) { result in
            guard case .success(let url) = result else { return }
            if !session.isSchema { session.attachSchema(at: url) }
            dismiss()
        }
        .task(id: Options(requiresKeys: requiresKeys, detectsFormats: detectsFormats)) {
            guard let tree = session.tree else { return }
            var options = SchemaDraft(title: session.fileURL?.deletingPathExtension().lastPathComponent)
            options.requiresKeys = requiresKeys
            options.detectsFormats = detectsFormats
            let made = await Self.make(options, tree)
            if !Task.isCancelled { draft = made }
        }
    }

    private var fileName: String {
        (session.fileURL?.deletingPathExtension().lastPathComponent ?? String(localized: "Untitled")) + ".schema.json"
    }

    private func copy() {
        guard let draft else { return }
        Platform.copy(draft, as: .json)
    }

    @concurrent
    private static func make(_ options: SchemaDraft, _ tree: JSONTree) async -> String? {
        try? options.make(from: tree, indent: Preferences.indent)
    }
}

/// A draft, for saving as a file.
nonisolated private struct SchemaFile: Transferable {
    var text: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { Data($0.text.utf8) }
    }
}
