import SwiftUI

/// The schemas that were downloaded, to see where they're from and remove them.
struct DownloadSettings: View {
    @State private var downloads = SchemaDownloads.shared.all

    var body: some View {
        Form {
            Section {
                if downloads.isEmpty {
                    Text("No Downloaded Schemas")
                        .foregroundStyle(.secondary)
                }
                ForEach(downloads) { download in
                    DownloadRow(download: download)
                }
                .onDelete { offsets in
                    for download in offsets.map({ downloads[$0] }) { SchemaDownloads.shared.remove(download) }
                }
            } footer: {
                Text(
                    "Bracket downloads a schema only when you choose Download. It keeps a copy on this device, and uses that until you download it again or remove it."
                )
                .settingsFooter()
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: .downloadsChanged)) { _ in downloads = SchemaDownloads.shared.all }
        .onAppear { downloads = SchemaDownloads.shared.all }
    }
}

private struct DownloadRow: View {
    var download: SchemaDownloads.Download

    var body: some View {
        HStack {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(download.name)
                    Text("\(download.host), \(download.date.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .truncationMode(.middle)
            } icon: {
                Image(systemName: "globe")
            }
            #if os(macOS)
            Spacer()
            Button("Remove", systemImage: "minus.circle") { SchemaDownloads.shared.remove(download) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Remove this download")
            #endif
        }
        #if os(macOS)
        .help(download.address.absoluteString)
        #endif
    }
}
