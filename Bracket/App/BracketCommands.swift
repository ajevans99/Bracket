import BracketCore
import Combine
import SwiftUI

extension FocusedValues {
    /// The document in the key window.
    @Entry var session: DocumentSession?
}

/// Format, Minify and Sort Keys, in the menu bar, the toolbar and the More menu.
struct FormatCommands: View {
    var session: DocumentSession?

    var body: some View {
        Section {
            Button("Format", systemImage: "text.alignleft") { session?.format(.pretty(Preferences.indent), name: String(localized: "Format")) }
                .keyboardShortcut("i", modifiers: [.control, .shift])
            Button("Minify", systemImage: "arrow.right.and.line.vertical.and.arrow.left") { session?.format(.minified, name: String(localized: "Minify")) }
                .keyboardShortcut("m", modifiers: [.control, .shift])
            Button("Sort Keys", systemImage: "arrow.up.arrow.down") { session?.format(sortsKeys: true, name: String(localized: "Sort Keys")) }
                .keyboardShortcut("s", modifiers: [.control, .shift])
        }
        .disabled(session?.canFormat != true)
    }
}

/// What's highlighted, and taking on a theme's file.
struct LookCommands: View {
    var session: DocumentSession?

    var body: some View {
        Section {
            Button("Highlight Rules…", systemImage: "highlighter") { session?.showsRules = true }
                .disabled(session == nil)
            if let session, session.isTheme {
                Button("Use as Theme", systemImage: "paintpalette") { session.useAsTheme() }
            }
        }
    }
}

/// Everything to do with the document's schema.
struct SchemaCommands: View {
    var session: DocumentSession?

    var body: some View {
        Section {
            Button("Attach Schema…", systemImage: "link") { session?.request(.schema) }
                .disabled(session == nil || session?.isSchema == true)
            #if !os(macOS)
            if let session, session.canAskForFolder, let url = session.fileURL {
                Button("Find Schema in Folder…", systemImage: "folder") { session.request(.folder(of: url)) }
            }
            #endif
            if let session, session.attached?.isDraft == true {
                Button("Save Schema…", systemImage: "square.and.arrow.down") { session.savesDraft = true }
            }
            if session?.attached != nil {
                Button("Detach Schema", systemImage: "minus.circle") { session?.detachSchema() }
            }
            Button("Validate", systemImage: "checkmark.circle") { session?.validate(isRequested: true) }
                .keyboardShortcut("b")
                .disabled(session?.tree == nil || (session?.attached == nil && session?.isSchema != true))
            Button("Draft Schema from Document…", systemImage: "wand.and.stars") { session?.showsDraft = true }
                .disabled(session?.tree == nil)
        }
        Section {
            Toggle(
                "Treat as JSON Schema", systemImage: "list.bullet.rectangle",
                isOn: Binding {
                    session?.isSchema ?? false
                } set: {
                    session?.setTreatsAsSchema($0)
                }
            )
            .disabled(session?.tree == nil)
        }
    }
}

/// Shows the schema through the tree until it's turned off.
struct XRayToggle: View {
    var session: DocumentSession?

    var body: some View {
        if let session {
            Toggle("X-Ray", systemImage: "square.on.square.intersection.dashed", isOn: Bindable(session).keepsXRay)
                .disabled(!session.canXRay)
                .help("Show what the schema allows instead of values. To look for a moment, hold Option (⌥).")
        } else {
            Button("X-Ray") {}.disabled(true)
        }
    }
}

struct CopyCommands: View {
    var session: DocumentSession?

    var body: some View {
        Section {
            Button("Copy Path", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { session?.copy(.path) }
                .keyboardShortcut("c", modifiers: [.command, .shift])
            Button("Copy JSON Pointer", systemImage: "arrow.turn.down.right") { session?.copy(.pointer) }
                .keyboardShortcut("c", modifiers: [.command, .option])
            Button("Copy Value", systemImage: "doc.on.doc") { session?.copy(.value) }
        }
        .disabled(session?.selection == nil)
    }
}

struct BracketCommands: Commands {
    @FocusedValue(\.session) private var session
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.newDocument) private var newDocument
    #endif

    var body: some Commands {
        #if os(macOS)
        let _ = WelcomeWindow.register(openWindow)
        let _ = DocumentOpener.register(newDocument)
        CommandGroup(after: .newItem) {
            Button("New from Clipboard") { DocumentOpener.newFromClipboard() }
                .keyboardShortcut("n", modifiers: [.command, .option])
        }
        #endif
        CommandGroup(before: .saveItem) {
            Button("Compare With…") { session?.request(.comparison) }
                .disabled(session?.tree == nil)
        }
        CommandGroup(after: .pasteboard) { CopyCommands(session: session) }
        CommandGroup(after: .textEditing) {
            // In the text, the system's Find commands work as they do everywhere.
            Button("Search Document…") { session?.startSearch() }
                #if os(macOS)
            .keyboardShortcut("f")
                #endif
                .disabled(session?.tree == nil || session?.editorShowing != nil)
        }
        CommandGroup(before: .sidebar) {
            Section {
                Button("Text") { show(.text) }
                    .keyboardShortcut("1")
                Button("Tree") { show(.tree) }
                    .keyboardShortcut("2")
                if session?.isSchema == true {
                    Button("Outline") { show(.outline) }
                        .keyboardShortcut("3")
                } else {
                    Button("Summary") { show(.summary) }
                        .keyboardShortcut("3")
                }
            }
            .disabled(session == nil)
            Section {
                Button("Expand") { session?.setExpanded(true) }
                    .keyboardShortcut("]", modifiers: [.command, .option])
                Button("Collapse") { session?.setExpanded(false) }
                    .keyboardShortcut("[", modifiers: [.command, .option])
                Button("Expand All") { session?.setAllExpanded(true) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                Button("Collapse All") { session?.setAllExpanded(false) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            }
            .disabled(session?.canExpand != true)
            Section { XRayToggle(session: session) }
        }
        CommandGroup(after: .sidebar) {
            Button(session?.showsInspector == true ? "Hide Inspector" : "Show Inspector") { session?.showsInspector.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .control])
                .disabled(session == nil)
        }
        CommandMenu("Go") {
            Button("Jump To…") { session?.showPalette() }
                .keyboardShortcut("k")
                .disabled(session?.tree == nil)
            Button("Go to Definition") { session?.goToDefinition() }
                .keyboardShortcut("j", modifiers: [.command, .control])
                .disabled(session?.isShowingSchema != true)
            Divider()
            Button("Next Problem") { session?.stepIssue(1) }
                .keyboardShortcut("'")
                .disabled(session?.issues.isEmpty ?? true)
            Button("Previous Problem") { session?.stepIssue(-1) }
                .keyboardShortcut("'", modifiers: [.command, .shift])
                .disabled(session?.issues.isEmpty ?? true)
        }
        CommandMenu("JSON") {
            FormatCommands(session: session)
            Divider()
            SchemaCommands(session: session)
            Divider()
            LookCommands(session: session)
        }
    }

    private func show(_ mode: DocumentSession.Mode) {
        session?.subject = .document
        session?.mode = mode
    }
}

#if !os(macOS)
/// The toolbar's More menu on iPhone, iPad and Apple Vision Pro: what the Mac's menu bar offers.
struct DocumentMenu: View {
    @Bindable var session: DocumentSession
    var isCompact: Bool
    @Environment(\.undoManager) private var undoManager
    @State private var canUndo = false
    @State private var canRedo = false

    var body: some View {
        Menu {
            if isCompact {
                ModePicker(session: session)
                    .pickerStyle(.palette)
            }
            ControlGroup {
                Button("Undo", systemImage: "arrow.uturn.backward") { activeUndoManager?.undo() }
                    .disabled(!canUndo)
                Button("Redo", systemImage: "arrow.uturn.forward") { activeUndoManager?.redo() }
                    .disabled(!canRedo)
            }
            Section {
                Button("Jump To…", systemImage: "arrow.turn.down.right") { session.showPalette() }
                    .disabled(session.tree == nil)
                Button("Search…", systemImage: "magnifyingglass") { session.startSearch() }
                if session.isShowingSchema {
                    Button("Go to Definition", systemImage: "arrow.turn.right.down") { session.goToDefinition() }
                }
                if isCompact {
                    Button("Navigator", systemImage: "sidebar.left") { session.showsNavigator = true }
                }
            }
            #if os(iOS)
            FormatCommands(session: session)
            #else
            if isCompact { FormatCommands(session: session) }
            #endif
            Menu("Schema", systemImage: "list.bullet.rectangle") { SchemaCommands(session: session) }
            Menu("Copy", systemImage: "doc.on.doc") { CopyCommands(session: session) }
            Section {
                if session.canExpand {
                    Button("Expand All", systemImage: "arrow.up.and.line.horizontal.and.arrow.down") { session.setAllExpanded(true) }
                    Button("Collapse All", systemImage: "arrow.down.and.line.horizontal.and.arrow.up") { session.setAllExpanded(false) }
                }
                Button("Compare With…", systemImage: "arrow.left.arrow.right") { session.request(.comparison) }
                    .disabled(session.tree == nil)
            }
            LookCommands(session: session)
            Section {
                Button("Settings", systemImage: "gear") { session.showsSettings = true }
            }
        } label: {
            Label("More", systemImage: "ellipsis")
        }
        .onReceive(Self.undoChanges) { notification in
            guard let manager = notification.object as? UndoManager, manager === activeUndoManager else { return }
            updateUndo()
        }
        .onChange(of: activeUndoManager.map(ObjectIdentifier.init)) { updateUndo() }
    }

    /// The document's, or the attached schema's while its text is showing.
    private var activeUndoManager: UndoManager? { session.schemaUndoManager ?? undoManager }

    private func updateUndo() {
        canUndo = activeUndoManager?.canUndo ?? false
        canRedo = activeUndoManager?.canRedo ?? false
    }

    private static let undoChanges = Publishers.MergeMany(
        [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange]
            .map { NotificationCenter.default.publisher(for: $0) })
}
#endif
