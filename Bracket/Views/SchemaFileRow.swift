import BracketCore
import SwiftUI

extension SchemaFiles.Item {
    var isMissing: Bool { if case .missing = kind { true } else { false } }
}

extension AttachedSchema {
    /// Whether it's the editor for one of a schema's files.
    func isAt(_ item: SchemaFiles.Item) -> Bool {
        switch item.kind {
        case .file(let file): url?.stableFilePath == file.stableFilePath
        case .download(let address): webAddress.map(SchemaLocator.key) == SchemaLocator.key(address)
        case .missing: false
        }
    }
}

/// One of the files a schema is in, or what to do about one that isn't there.
struct SchemaFileRow: View {
    var session: DocumentSession
    var item: SchemaFiles.Item
    var isDownloading: Bool

    var body: some View {
        switch item.kind {
        case .file(let file):
            label("doc.text", detail: nil)
                .help(file.path(percentEncoded: false))
        case .download(let address):
            label("globe", detail: address.host())
                .help(address.absoluteString)
                .contextMenu {
                    if !session.isReadOnly { Button("Download Again") { session.downloadAgain(address) } }
                    Button("Copy Address") { Platform.copy(address.absoluteString) }
                    if !session.isReadOnly {
                        Button("Remove Download") {
                            if let download = SchemaDownloads.shared.download(of: address) { SchemaDownloads.shared.remove(download) }
                        }
                    }
                }
        case .missing(.web) where session.isReadOnly:
            label("globe", detail: String(localized: "Not downloaded"))
                .foregroundStyle(.secondary)
        case .missing(.web(let address)):
            DownloadButton(address: address, isDownloading: isDownloading) { session.downloadSchemaFile(address) }
        case .missing(.needsPermission):
            label("lock", detail: String(localized: "Needs permission"))
                .foregroundStyle(.secondary)
        case .missing(.notFound):
            label("exclamationmark.triangle", detail: String(localized: "Can’t be found"))
                .foregroundStyle(.secondary)
        case .missing(.unusable(_, let reason)):
            label("exclamationmark.triangle", detail: reason)
                .foregroundStyle(.secondary)
                .help(reason)
        }
    }

    private func label(_ symbolName: String, detail: String?) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: symbolName)
        }
        .lineLimit(1)
        .truncationMode(.middle)
    }
}

/// Offers to download a schema, and says where from. Nothing is downloaded any other way.
struct DownloadButton: View {
    var address: URL
    var isDownloading: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(SchemaPart.name(of: address))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    // In full, because it's the site that Bracket will connect to.
                    Text("Download from \(address.host() ?? "")")
                        .font(.caption)
                        .foregroundStyle(.tint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                if isDownloading { ProgressView().controlSize(.mini) } else { Image(systemName: "arrow.down.circle") }
            }
        }
        .buttonStyle(.plain)
        .disabled(isDownloading)
        .help("Bracket connects to \(address.host() ?? "") and downloads this schema, and any others it needs from there.")
    }
}
