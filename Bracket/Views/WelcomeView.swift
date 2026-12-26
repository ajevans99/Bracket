#if os(macOS)
import AppKit
import BracketCore
import SwiftUI
import UniformTypeIdentifiers

/// Shows the welcome window when Bracket has nothing else to show.
///
/// `AppDelegate` shows it when Bracket launches without opening or restoring a document, in place
/// of the open panel AppKit would show, and when the Dock icon is clicked with no windows open.
/// Opening a window needs SwiftUI's `openWindow` action, which only views and commands get from
/// their environment; `BracketCommands` hands it over when the menu is built.
enum WelcomeWindow {
    static let id = "welcome"

    private static var openWindow: OpenWindowAction?
    private static var showsWhenReady = false

    static func register(_ action: OpenWindowAction) {
        openWindow = action
        if showsWhenReady {
            showsWhenReady = false
            DispatchQueue.main.async { action(id: id) }
        }
    }

    static func show() {
        if let openWindow {
            openWindow(id: id)
        } else {
            showsWhenReady = true
        }
    }
}

/// Opens and makes documents from places without SwiftUI's document actions.
enum DocumentOpener {
    static var openDocument: OpenDocumentAction?
    private static var newDocument: NewDocumentAction?

    static func register(_ action: NewDocumentAction) { newDocument = action }

    static func open(_ urls: [URL]) {
        for url in urls {
            if let openDocument {
                Task {
                    do { try await openDocument(at: url) } catch { NSApp.presentError(error) }
                }
            } else {
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                    if let error { NSApp.presentError(error) }
                }
            }
        }
    }

    static func newFromClipboard() {
        guard let text = Platform.clipboardText else {
            NSSound.beep()
            return
        }
        open(newDocumentWith: text)
    }

    static func open(newDocumentWith text: String) {
        NewDocument.pendingText = text
        if let newDocument { newDocument(contentType: .json) } else { NSDocumentController.shared.newDocument(nil) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Otherwise AppKit shows an open panel when Bracket launches with nothing to open or
        // restore. The welcome window takes its place, and File > Open… still shows the panel.
        UserDefaults.standard.register(defaults: ["NSShowAppCentricOpenPanelInsteadOfUntitledFile": false])
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if LaunchOptions.opensSample {
            DispatchQueue.main.async { WelcomeView.openSample() }
            return
        }
        // A default launch is one that opens no files and restores no windows.
        let isDefaultLaunch = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? false
        if isDefaultLaunch {
            WelcomeWindow.show()
        } else {
            // Restored state can hold no windows (the welcome window isn't restored), and an
            // opened file's window appears well within this.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                if !NSApp.windows.contains(where: \.isVisible) { WelcomeWindow.show() }
            }
        }
    }

    /// Waits for changes to attached schemas to be written.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard AttachedSchema.hasUnsaved else { return .terminateNow }
        Task {
            await AttachedSchema.saveAll()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// The Dock icon was clicked, or the app was opened again while running.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // AppKit brings back a minimized window itself.
        guard !hasVisibleWindows, !NSApp.windows.contains(where: \.isMiniaturized) else { return true }
        WelcomeWindow.show()
        return false
    }
}

/// Recent documents, ways to start one, and a place to drop files.
struct WelcomeView: View {
    @Environment(\.openDocument) private var openDocument
    @Environment(\.newDocument) private var newDocument
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var recents: [URL] = []
    @State private var selection: URL?
    @State private var isDropTargeted = false

    var body: some View {
        HStack(spacing: 0) {
            intro
                .frame(width: 300)
            Divider()
            recentList
                .frame(width: 360)
                .frame(maxHeight: .infinity)
        }
        .frame(height: 420)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(.tint, lineWidth: 3)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            DocumentOpener.open(files)
            return !files.isEmpty
        } isTargeted: {
            isDropTargeted = $0
        }
        .onAppear {
            recents = NSDocumentController.shared.recentDocumentURLs
            DocumentOpener.openDocument = openDocument
            DocumentOpener.register(newDocument)
        }
        // The system can take a moment to deliver the list.
        .task {
            try? await Task.sleep(for: .milliseconds(500))
            recents = NSDocumentController.shared.recentDocumentURLs
        }
    }

    private var intro: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 20)
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 128, height: 128)
                .accessibilityHidden(true)
            Text("Bracket")
                .font(.largeTitle.weight(.semibold))
                .padding(.top, 8)
            Text("Version \(AppVersion.description)")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            Spacer(minLength: 16)
            VStack(spacing: 8) {
                Button {
                    NSDocumentController.shared.openDocument(nil)
                } label: {
                    Label("Open…", systemImage: "folder").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                Button {
                    newDocument(contentType: .json)
                } label: {
                    Label("New Document", systemImage: "plus").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                Button {
                    DocumentOpener.newFromClipboard()
                } label: {
                    Label("New from Clipboard", systemImage: "doc.on.clipboard").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
            }
            .controlSize(.large)
            .padding(.horizontal, 40)
            Text("Or drag a JSON file here.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 10)
            Button("Open Sample", action: Self.openSample)
                .buttonStyle(.link)
                .font(.caption)
                .padding(.top, 6)
            Spacer(minLength: 20)
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder private var recentList: some View {
        if recents.isEmpty {
            ContentUnavailableView("No Recent Documents", systemImage: "clock", description: Text("Documents you open appear here."))
        } else {
            List(selection: $selection) {
                Section("Recent") {
                    ForEach(recents, id: \.self) { url in
                        RecentRow(url: url)
                            .tag(url)
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: URL.self) { urls in
                Button("Open") { DocumentOpener.open(Array(urls)) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) }
            } primaryAction: { urls in
                DocumentOpener.open(Array(urls))
            }
        }
    }

    /// Opens the sample order with its schema attached.
    static func openSample() {
        do {
            let order = try SampleDocument.make(in: .applicationSupportDirectory.appending(path: "Sample"))
            let schema = order.deletingLastPathComponent().appending(path: SampleDocument.schemaName)
            DocumentMemory.update(order) { $0.schema = .file(DocumentMemory.link(to: schema)) }
            DocumentOpener.open([order])
        } catch {
            NSApp.presentError(error)
        }
    }
}

private struct RecentRow: View {
    var url: URL

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "curlybraces")
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(Self.folder(of: url))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .padding(.vertical, 3)
        .help(url.path(percentEncoded: false))
    }

    /// The folder holding `url`, with the home folder shown as `~`. In the sandbox,
    /// `NSHomeDirectory()` is the app's container, so the real home comes from the user database.
    private static func folder(of url: URL) -> String {
        let folder = url.deletingLastPathComponent().path(percentEncoded: false)
        guard let home, folder.hasPrefix(home) else { return folder }
        return "~" + folder.dropFirst(home.count)
    }

    private static let home: String? = {
        guard let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir else { return nil }
        return String(cString: directory)
    }()
}
#endif
