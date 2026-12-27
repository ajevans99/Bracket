import BracketCore
import SwiftUI

enum AppVersion {
    static let description: String = {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }()
}

/// The settings themselves, the same on every platform.
private struct SettingsSections: View {
    @AppStorage(Preferences.indentKey) private var indent = JSONFormatter.Indent.twoSpaces
    @AppStorage(Preferences.checksFormatsKey) private var checksFormats = true
    @AppStorage(Preferences.closesPairsKey) private var closesPairs = true
    @AppStorage(Preferences.suggestsWhileTypingKey) private var suggestsWhileTyping = true

    var body: some View {
        Section {
            Picker("Indent with", selection: $indent) {
                ForEach(JSONFormatter.Indent.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        } footer: {
            footer("Format and the Tab key use this.")
        }
        Section {
            Toggle("Close brackets and quotes", isOn: $closesPairs)
            Toggle("Suggest keys and values", isOn: $suggestsWhileTyping)
        } footer: {
            footer("Suggestions come from the document’s schema.")
        }
        Section {
            Toggle("Check formats", isOn: $checksFormats)
        } footer: {
            footer(
                "When a schema gives a format, such as an email address or a date, Bracket reports text that doesn’t fit it. JSON Schema leaves this up to each app."
            )
        }
        .onChange(of: checksFormats) { NotificationCenter.default.post(name: .checksFormatsChanged, object: nil) }
    }

    private func footer(_ text: LocalizedStringKey) -> some View { Text(text).settingsFooter() }
}

extension Notification.Name {
    static let checksFormatsChanged = Notification.Name("ChecksFormatsChanged")
}

#if os(macOS)
/// Bracket > Settings (⌘,).
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gear") {
                Form { SettingsSections() }
                    .formStyle(.grouped)
                    .scrollDisabled(true)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Tab("Colors", systemImage: "paintpalette") {
                AppearanceSettings()
                    .frame(height: 560)
            }
            Tab("Highlights", systemImage: "highlighter") {
                HighlightRulesView()
                    .frame(height: 480)
            }
            Tab("Folders", systemImage: "folder") {
                FolderSettings()
                    .frame(height: 320)
            }
            Tab("Downloads", systemImage: "arrow.down.circle") {
                DownloadSettings()
                    .frame(height: 320)
            }
        }
        .frame(width: 480)
    }
}
#else
/// Settings on iPhone, iPad and Apple Vision Pro, with what the Mac's About panel and Help menu
/// offer.
struct SettingsSheet: View {
    var session: DocumentSession?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink("Colors") { page(AppearanceSettings(), "Colors") }
                    NavigationLink("Highlight Rules") { page(HighlightRulesView(session: session), "Highlight Rules") }
                    NavigationLink("Folders") { page(FolderSettings(), "Folders") }
                    NavigationLink("Downloads") { page(DownloadSettings(), "Downloads") }
                }
                SettingsSections()
                Section("About") {
                    LabeledContent("Version", value: AppVersion.description)
                    Link("Bracket Help", destination: ProjectLinks.help)
                    Link("Report an Issue", destination: ProjectLinks.newIssue)
                    NavigationLink("Acknowledgements") { AcknowledgementsView().toolbarRole(.navigationStack) }
                }
            }
            .navigationTitle("Settings")
            .toolbarTitleDisplayMode(.inline)
            // Without these, each page takes on the document's bar.
            .toolbarRole(.navigationStack)
            .navigationBarBackButtonHidden()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
    }

    private func page(_ content: some View, _ title: LocalizedStringKey) -> some View {
        content
            .navigationTitle(title)
            .toolbarTitleDisplayMode(.inline)
            .toolbarRole(.navigationStack)
    }
}

private struct AcknowledgementsView: View {
    var body: some View {
        List {
            Section {
                Text("Bracket is released under the MIT License.")
                Link("View the Source on GitHub", destination: ProjectLinks.repository)
            }
            ForEach(Acknowledgement.all, id: \.name) { acknowledgement in
                Section {
                    Text(acknowledgement.license)
                        .font(.footnote)
                        .textSelection(.enabled)
                } header: {
                    Link(acknowledgement.name, destination: acknowledgement.url)
                }
            }
        }
        .navigationTitle("Acknowledgements")
    }
}
#endif
