import SwiftUI
import UniformTypeIdentifiers

/// The folders Bracket can read, to add to and remove from.
struct FolderSettings: View {
    @State private var folders = FolderAccess.shared.folders
    @State private var isChoosing = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                ForEach(folders) { folder in
                    FolderRow(folder: folder)
                }
                .onDelete { offsets in
                    for folder in offsets.map({ folders[$0] }) { FolderAccess.shared.remove(folder) }
                }
                Button("Add Folder…") { isChoosing = true }
            } footer: {
                Text(
                    "Bracket reads the files in these folders to find schemas for your documents, and the files that schemas refer to. A document’s schema is the one it names in $schema, or one with its name, such as “Order.schema.json” for “Order.json”."
                )
                .settingsFooter()
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) { result in
            do {
                try FolderAccess.shared.allow(result.get())
            } catch {
                self.error = error.localizedDescription
            }
        }
        .fileDialogMessage("Choose a folder that Bracket can read.")
        .fileDialogConfirmationLabel("Allow")
        .alert("Couldn’t Add the Folder", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
        } message: {
            Text(error ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: .foldersChanged)) { _ in folders = FolderAccess.shared.folders }
    }
}

private struct FolderRow: View {
    var folder: FolderAccess.Folder

    var body: some View {
        HStack {
            Label(FolderAccess.name(of: folder.url), systemImage: "folder")
                .lineLimit(1)
                .truncationMode(.middle)
            #if os(macOS)
            Spacer()
            Button("Remove", systemImage: "minus.circle") { FolderAccess.shared.remove(folder) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Stop reading this folder")
            #endif
        }
        #if os(macOS)
        .help(folder.url.path(percentEncoded: false))
        #endif
    }
}
