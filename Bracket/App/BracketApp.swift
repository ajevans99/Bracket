import BracketCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct BracketApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #else
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif

    init() {
        #if !os(macOS)
        Platform.disableSmartPunctuation()
        SharedFolder.adoptFiles()
        SharedSettings.keepSaved()
        #endif
        #if os(visionOS)
        SampleDocument.addOnFirstLaunch()
        #endif
    }

    var body: some Scene {
        DocumentGroup { (document: JSONFileDocument) in
            DocumentWindow(document: document)
        } makeDocument: { configuration, context in
            JSONFileDocument(configuration: configuration, text: NewDocument.text(for: configuration, context))
        }
        #if os(macOS)
        .defaultSize(width: 1160, height: 760)
        // The welcome window shows instead of an untitled document.
        .defaultLaunchBehavior(.suppressed)
        #endif
        .commands {
            #if os(macOS)
            SidebarCommands()
            #endif
            BracketCommands()
            #if os(macOS)
            AboutAndHelpCommands()
            #endif
        }

        #if os(macOS)
        // Also listed in the Window menu. Never restored: it's shown only when nothing else is.
        Window("Welcome to Bracket", id: WelcomeWindow.id) {
            WelcomeView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .windowBackgroundDragBehavior(.enabled)
        .defaultLaunchBehavior(LaunchOptions.opensSample ? .suppressed : .presented)
        .restorationBehavior(.disabled)
        .keyboardShortcut("1", modifiers: [.command, .shift])

        // Never restored: the file being compared was granted for this run only.
        WindowGroup("Comparison", id: ComparisonWindow.id, for: UUID.self) { $id in
            ComparisonView(id: id)
        }
        .defaultSize(width: 980, height: 640)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Settings {
            SettingsView()
        }
        #else
        DocumentGroupLaunchScene("Bracket") {
            // Two at most: SwiftUI moves more into a menu, where they can't create documents.
            NewDocumentButton("New Document", contentType: .json)
            NewDocumentButton("New from Sample", contentType: .json, source: .sample)
        } background: {
            LaunchBackground()
        }
        #endif
    }
}

#if !os(macOS)
/// Behind the title when Bracket opens on iPhone and iPad.
private struct LaunchBackground: View {
    var body: some View {
        // Light enough in light mode for the system's black title.
        LinearGradient(colors: [.accentColor.opacity(0.75), .accentColor.opacity(0.4)], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }
}
#endif
