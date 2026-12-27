import BracketCore
import SwiftUI
import UniformTypeIdentifiers

/// A document's window.
struct DocumentWindow: View {
    var document: JSONFileDocument
    #if os(macOS)
    @Environment(\.openDocument) private var openDocument
    @Environment(\.newDocument) private var newDocument
    @Environment(\.dismissWindow) private var dismissWindow
    #endif

    var body: some View {
        Group {
            if let session = document.session {
                SessionView(session: session)
            } else if let failure = document.failure {
                ContentUnavailableView("Couldn’t Open the Document", systemImage: "exclamationmark.triangle", description: Text(failure))
            } else {
                ProgressView("Opening…")
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: document.configuration.fileURL, initial: true) { _, url in document.session?.fileURL = url }
        #if os(macOS)
        .frame(minWidth: 680, minHeight: 400)
        .onAppear {
            DocumentOpener.openDocument = openDocument
            DocumentOpener.register(newDocument)
            // However the document was opened, the welcome window has done its job.
            dismissWindow(id: WelcomeWindow.id)
        }
        #else
        .background { OuterBarHider() }
        #endif
    }
}

#if !os(macOS)
/// Hides the navigation bar around the document when the document has its own.
///
/// When opening a file launches Bracket, SwiftUI puts the document in a navigation controller whose
/// bar repeats the title and Back button. Opened any other way, a document has no such bar.
private struct OuterBarHider: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { HiderView() }
    func updateUIView(_ view: UIView, context: Context) {}

    private final class HiderView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            let controllers = sequence(first: self as UIResponder, next: \.next)
            let document = controllers.lazy.compactMap { $0 as? UIDocumentViewController }.first
            document?.navigationController?.setNavigationBarHidden(true, animated: false)
        }
    }
}
#endif

/// What's in a document: its outline on the left, the document in the middle, details on the right.
struct SessionView: View {
    @Bindable var session: DocumentSession
    @SceneStorage("ShowsSidebar") private var showsSidebar = true
    @Environment(\.undoManager) private var undoManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    /// Whether the picker's titles would push other controls, and then the picker itself, into the
    /// toolbar's overflow menu, as they do in half of a small screen.
    @State private var isNarrow = false
    private let isCompact = false
    #else
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private var isCompact: Bool { horizontalSizeClass == .compact }
    #endif

    /// How wide a window is when the inspector goes beside the document. In a narrower one on iPad, it
    /// covers the document.
    nonisolated private static let inspectorWidth: CGFloat = {
        #if os(iOS)
        1_000
        #else
        0
        #endif
    }()

    var body: some View {
        layout
            .overlay(alignment: .top) { palette }
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: session.showsPalette)
            .modifier(SessionModals(session: session, isCompact: isCompact))
            .focusedSceneValue(\.session, session)
            .onChange(of: undoManager, initial: true) { _, manager in session.undoManager = manager }
            .onDisappear { session.close() }
            .task { showInitialPane() }
            .onGeometryChange(for: Bool.self) {
                $0.size.width >= Self.inspectorWidth
            } action: { hasRoom in
                session.restoreInspector(fits: hasRoom && !isCompact)
            }
    }

    @ViewBuilder private var layout: some View {
        if isCompact {
            // On iPhone the document fills the screen, and the sidebar is a sheet.
            #if !os(macOS)
            NavigationStack {
                detail
                    .toolbar { toolbarContent }
                    .toolbarTitleDisplayMode(.inline)
                    .windowSubtitle(schemaName)
            }
            #endif
        } else {
            NavigationSplitView(columnVisibility: columnVisibility) {
                SidebarView(session: session)
                    .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 400)
                    #if os(visionOS)
                .navigationTitle("Navigator")
                .toolbarTitleDisplayMode(.inline)
                    #endif
            } detail: {
                detail
                    #if !os(macOS)
                // On iPad the detail column's bar holds the document's title and controls;
                // items attached to the whole split view don't appear there. Without a title of
                // its own, the bar has none until something lays it out again.
                .navigationTitle((session.fileName as NSString).deletingPathExtension)
                .windowSubtitle(schemaName)
                .toolbar { toolbarContent }
                // Keeps the document's title at the leading edge, clear of the picker.
                .toolbarRole(.editor)
                    #else
                .onGeometryChange(for: Bool.self) { [showsSidebar] in
                    // Without the sidebar, the window's own buttons take some of the room.
                    $0.size.width < (showsSidebar ? 600 : 735)
                } action: {
                    isNarrow = $0
                }
                    #endif
            }
            #if os(macOS)
            .windowSubtitle(subtitle)
            .toolbar { toolbarContent }
            #endif
        }
    }

    #if !os(macOS)
    /// Says when it's the schema that's showing rather than the document.
    private var schemaName: String { session.subject == .schema ? session.shownSchema?.name ?? "" : "" }
    #endif

    private var detail: some View {
        DocumentContent(session: session, isCompact: isCompact)
            .modifier(InspectorPanel(session: session, isSheet: isCompact))
    }

    @ViewBuilder private var palette: some View {
        if session.showsPalette {
            ZStack(alignment: .top) {
                // A light scrim keeps the glass legible over text; clicking it dismisses.
                Rectangle()
                    .fill(.black.opacity(colorSchemeContrast == .increased ? 0.3 : 0.12))
                    .ignoresSafeArea()
                    .onTapGesture { session.hidePalette() }
                    .accessibilityHidden(true)
                CommandPalette(session: session)
                    .padding(.top, isCompact ? 12 : 64)
            }
        }
    }

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        // On iPhone the More menu holds the picker.
        if !isCompact {
            ToolbarItem(placement: Self.pickerPlacement) {
                #if os(macOS)
                if isNarrow, session.subject == .document {
                    ModePicker(session: session)
                        .pickerStyle(.segmented)
                        .labelStyle(.iconOnly)
                } else {
                    ModePicker(session: session)
                        .pickerStyle(.segmented)
                        .labelStyle(.titleOnly)
                }
                #else
                // Three titles don't fit beside the sidebar on iPad in portrait.
                if session.subject == .document {
                    ModePicker(session: session)
                        .pickerStyle(.segmented)
                        .labelStyle(.iconOnly)
                        .frame(width: 150)
                } else {
                    ModePicker(session: session)
                        .pickerStyle(.segmented)
                        .labelStyle(.titleOnly)
                        .frame(width: 180)
                }
                #endif
            }
            #if !os(visionOS)
            .visibilityPriority(.high)
            #endif
            #if !os(iOS)
            // On iPad it's in the More menu, which leaves room for the picker beside the sidebar.
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    FormatCommands(session: session)
                } label: {
                    Label("Format", systemImage: "text.alignleft")
                } primaryAction: {
                    session.format(.pretty(Preferences.indent), name: String(localized: "Format"))
                }
                .disabled(!session.canFormat)
                .help("Lay out the JSON with one value on each line (⌃⇧I)")
            }
            #endif
        }
        if isCompact, session.subject == .schema, session.schemaMode == .outline, session.shownSchema?.editor != nil {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit", systemImage: "pencil") { session.schemaMode = .text }
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                session.showsInspector.toggle()
            } label: {
                Label("Inspector", systemImage: "info.circle")
            }
            .help("Show or hide the inspector (⌃⌘I)")
        }
        #if !os(macOS)
        ToolbarItem(placement: .primaryAction) {
            DocumentMenu(session: session, isCompact: isCompact)
        }
        if isCompact, session.isEditingText {
            #if !os(visionOS)
            ToolbarSpacer(.fixed, placement: .primaryAction)
            #endif
            ToolbarItem(placement: .primaryAction) {
                Button("Done", systemImage: "checkmark") { Platform.releaseKeyboard() }
                    .prominentToolbarButton()
            }
        }
        #endif
    }

    /// On iPad, a principal item replaces the bar's title view, where the document's title menu
    /// still takes taps; with the editor role, secondary actions sit in the center instead.
    private static var pickerPlacement: ToolbarItemPlacement {
        #if os(macOS)
        .principal
        #else
        .secondaryAction
        #endif
    }

    private var columnVisibility: Binding<NavigationSplitViewVisibility> {
        Binding {
            showsSidebar ? .all : .detailOnly
        } set: {
            showsSidebar = $0 != .detailOnly
        }
    }

    #if os(macOS)
    private var subtitle: String {
        if session.subject == .schema, let schema = session.shownSchema { return schema.name }
        return session.analysis.source.count.formatted(.byteCount(style: .file))
    }
    #endif

    /// Opens what a screenshot asked for.
    private func showInitialPane() {
        guard let pane = LaunchOptions.initialPane else { return }
        Task {
            try? await Task.sleep(for: .seconds(1))
            switch pane {
            case "palette": session.showPalette()
            case "navigator": session.showsNavigator = true
            case "draft": session.showsDraft = true
            case "settings": session.showsSettings = true
            case "rules": session.showsRules = true
            case "schema": session.subject = .schema
            case "compare":
                let other = SampleDocument.order.replacing("shiped", with: "shipped").replacing("\"gift\": true,\n  ", with: "").replacing("120.0", with: "120")
                    .replacing("12.25 }", with: "12.25 },\n    { \"sku\": \"SHADE-3\", \"name\": \"Linen shade\", \"quantity\": 1, \"price\": 24.0 }")
                let model = ComparisonModel(
                    before: session.analysis.source, beforeName: session.fileName, after: .text(SourceText(other), name: "Order copy.json"))
                #if os(macOS)
                openWindow(id: ComparisonWindow.id, value: model.id)
                #else
                session.comparison = model
                #endif
            case "xray":
                session.mode = .tree
                session.keepsXRay = true
            case "problem": if let issue = session.issues.dropFirst().first { session.show(issue) }
            case let pointer where pointer.hasPrefix("/"):
                guard let node = session.tree?.node(atPointer: pointer) else { break }
                session.show(node)
                session.showsInspector = true
            default: break
            }
        }
    }
}

/// The document as text, a tree or an outline, or the schema attached to it.
private struct DocumentContent: View {
    var session: DocumentSession
    var isCompact: Bool
    /// Its editor stays once it's been opened, for the same reasons as the document's.
    @State private var openedSchema: AttachedSchema.ID?
    /// How far text moves as one file gives way to another. A hint of direction is enough.
    private static let travel: CGFloat = 60

    var body: some View {
        VStack(spacing: 0) {
            if session.subject == .document {
                ReaderBanner(session: session)
                TreeBanner(session: session)
            }
            ZStack {
                // The editor stays in the hierarchy whatever else is showing, because it owns the
                // text and the scroll position.
                if !session.isReadOnlyText {
                    editor
                        .opacity(showsEditor ? 1 : 0)
                        .offset(x: session.subject == .document ? 0 : -Self.travel)
                        .allowsHitTesting(showsEditor)
                        .accessibilityHidden(!showsEditor)
                }
                if let schema = session.attached, session.subject == .schema || openedSchema == schema.id {
                    let isShowing = session.subject == .schema && session.related == nil
                    AttachedSchemaView(session: session, schema: schema, isCompact: isCompact, isShowing: isShowing)
                        .opacity(isShowing ? 1 : 0)
                        // The document is to its left, and the schema's other files to its right.
                        .offset(x: isShowing ? 0 : session.subject == .document ? Self.travel : -Self.travel)
                        .allowsHitTesting(isShowing)
                        .id(schema.id)
                }
                if session.subject == .schema, let schema = session.related {
                    AttachedSchemaView(session: session, schema: schema, isCompact: isCompact, isShowing: true)
                        .id(schema.id)
                        .transition(.offset(x: Self.travel).combined(with: .opacity))
                }
                if session.subject == .document {
                    switch session.mode {
                    case .text: if session.isReadOnlyText { TextReader(source: session.analysis.source) }
                    case .tree: TreeView(session: session)
                    case .outline: if let outline = session.outline { SchemaOutlineView(outline: outline, onDefinition: { session.goToDefinition() }) }
                    case .summary: SummaryView(session: session, isCompact: isCompact)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: session.subject == .schema ? session.attached?.id : nil) { _, opened in
            if let opened { openedSchema = opened }
        }
        .background { ContentBackground().ignoresSafeArea() }
        .modifier(DocumentStatus(session: session, isCompact: isCompact))
        .modifier(NoticeOverlay(session: session))
        .modifier(FileDrop(session: session))
    }

    private var showsEditor: Bool { session.subject == .document && session.mode == .text }

    private var editor: some View {
        UnderBars {
            #if os(macOS)
            CodeEditor(model: session.editor)
            #else
            CodeEditor(model: session.editor, showsLineNumbers: !isCompact)
            #endif
        }
        .overlay(alignment: .top) { PinnedLines(model: session.editor, showsLineNumbers: !isCompact) }
        .modifier(SuggestionOverlay(model: session.editor))
    }
}

/// Switches between the document's text, its tree, and its summary or, for a schema, its outline.
struct ModePicker: View {
    @Bindable var session: DocumentSession

    var body: some View {
        if session.subject == .document {
            Picker("Show", selection: $session.mode) {
                Label("Text", systemImage: "doc.plaintext").tag(DocumentSession.Mode.text)
                Label("Tree", systemImage: "list.bullet.indent").tag(DocumentSession.Mode.tree)
                if session.isSchema {
                    Label("Outline", systemImage: "list.bullet.rectangle").tag(DocumentSession.Mode.outline)
                } else {
                    Label("Summary", systemImage: "square.3.layers.3d").tag(DocumentSession.Mode.summary)
                }
            }
            .help(
                session.isSchema ? "Show the document as text, as a tree, or as an outline" : "Show the document as text, as a tree, or with every item at once"
            )
        } else {
            Picker("Show", selection: $session.schemaMode) {
                Label("Outline", systemImage: "list.bullet.rectangle").tag(DocumentSession.Mode.outline)
                Label("Text", systemImage: "doc.plaintext").tag(DocumentSession.Mode.text)
            }
            .help("Show the schema as an outline or as text")
        }
    }
}

/// Why the tree isn't showing all of the document as it is, and how to go back.
private struct TreeBanner: View {
    var session: DocumentSession

    var body: some View {
        if session.mode == .tree, session.tree != nil {
            if let filter = session.filter, let total = session.searchTotal {
                banner("line.3.horizontal.decrease") {
                    Text("\(filter.title): \(total.formatted()) found")
                } action: {
                    Button("Show All") { session.clearFilter() }
                }
            }
            if session.keepsXRay, session.canXRay {
                banner("square.on.square.intersection.dashed") {
                    Text("Showing what’s allowed")
                } action: {
                    Button("Show Values") { session.keepsXRay = false }
                }
            }
        }
    }

    private func banner(_ symbol: String, text: () -> Text, action: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            text()
                .lineLimit(3)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            action()
        }
        .font(.callout)
        .controlSize(.small)
        .buttonStyle(.bordered)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
        .overlay(alignment: .bottom) { VStack(spacing: 0) { Divider() } }
    }
}

/// Why a document's text can't be edited, and what to do about it.
private struct ReaderBanner: View {
    var session: DocumentSession

    var body: some View {
        if session.mode == .text, let reason = session.readerReason {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "lock")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                switch reason {
                case .size:
                    Text("Documents over \(Limits.editorSize.formatted(.byteCount(style: .file))) can’t be edited as text. You can change values in the tree.")
                    Spacer(minLength: 8)
                    Button("Show Tree") { session.mode = .tree }
                case .longLine:
                    Text("This document has a very long line. Format it to edit it as text.")
                    Spacer(minLength: 8)
                    Button("Format") { session.format(.pretty(Preferences.indent), name: String(localized: "Format")) }
                        .disabled(session.tree == nil)
                }
            }
            .font(.callout)
            .controlSize(.small)
            .buttonStyle(.bordered)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.bar)
            .overlay(alignment: .bottom) { VStack(spacing: 0) { Divider() } }
        }
    }
}

/// Files dropped on the document. An empty document takes on a file's text; otherwise the file opens
/// in a window of its own.
private struct FileDrop: ViewModifier {
    var session: DocumentSession
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                guard let first = files.first else { return false }
                if session.analysis.isBlank {
                    session.insertContents(of: first)
                    return true
                }
                #if os(macOS)
                DocumentOpener.open(files)
                return true
                #else
                session.notify(String(localized: "To validate with a schema, choose Attach Schema."))
                return false
                #endif
            } isTargeted: {
                isTargeted = $0
            }
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(.tint, lineWidth: 3)
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// The alerts, sheets and file panels of a document window, all presented from one place because a
/// view can present only one at a time.
private struct SessionModals: ViewModifier {
    @Bindable var session: DocumentSession
    var isCompact: Bool

    /// Whether a sheet that can ask for a file covers the document.
    private var isCovered: Bool { session.showsNavigator || session.showsDraft || (isCompact && session.showsInspector) }

    func body(content: Content) -> some View {
        content
            .modifier(FileChooser(session: session, isActive: !isCovered))
            .sheet(isPresented: $session.showsDraft) { SchemaDraftSheet(session: session) }
            .sheet(isPresented: $session.showsRules) { HighlightRulesSheet(session: session) }
            #if !os(macOS)
        .sheet(item: $session.comparison) { ComparisonSheet(model: $0) }
        .sheet(isPresented: $session.showsSettings) { SettingsSheet(session: session) }
        .sheet(isPresented: $session.showsNavigator) { NavigatorSheet(session: session) }
        // On iPhone the inspector is a sheet: the one `inspector` presents there doesn't show
        // a navigation bar.
        .sheet(isPresented: isCompact ? $session.showsInspector : .constant(false)) {
            InspectorView(session: session, isSheet: true)
            .modifier(FileChooser(session: session))
            .presentationDetents([.medium, .large])
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        // The keyboard and the inspector would cover each other, so whichever came last stays.
        .onChange(of: session.showsInspector) { _, isShown in
            if isCompact, isShown { Platform.releaseKeyboard() }
        }
        .onChange(of: session.isEditingText) { _, isFocused in
            if isCompact, isFocused { session.showsInspector = false }
        }
        // You can use the document behind the inspector, but nothing it shows appears over it.
        .onChange(of: session.showsNavigator || session.showsSettings || session.showsDraft || session.showsRules || session.comparison != nil) { _, isShown in
            if isCompact, isShown { session.showsInspector = false }
        }
            #endif
    }
}

/// Shows the panels the session asks for: to choose a file, to save a draft, and to confirm discarding
/// one. A view that a sheet covers can't present
/// one, so each sheet that asks for files has its own.
struct FileChooser: ViewModifier {
    var session: DocumentSession
    var isActive = true
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: isChoosingFile, allowedContentTypes: contentTypes) { result in
                guard case .success(let url) = result else { return }
                fileChosen(url)
            }
            .fileDialogMessage(message)
            .fileDialogConfirmationLabel(confirmation)
            .fileDialogDefaultDirectory(folder)
            // One view presents only one of these.
            .background {
                Color.clear
                    .fileExporter(
                        isPresented: isSavingDraft, item: session.shownSchema?.text.map(SchemaFile.init), contentTypes: [.json],
                        defaultFilename: session.shownSchema?.name
                    ) { result in
                        guard case .success(let url) = result, session.related == nil else { return }
                        session.attachSchema(at: url)
                    }
                    .fileExporterFilenameLabel("Save As:")
                    .fileDialogConfirmationLabel("Save")
            }
            .confirmationDialog("Discard the draft schema?", isPresented: isAskingAboutDraft, titleVisibility: .visible) {
                // Once the question is gone, because this shows a panel.
                Button("Save Draft…") { Task { session.savesDraft = true } }
                Button("Discard Draft", role: .destructive) { session.discardDraft() }
            } message: {
                Text("You changed “\(session.attached?.name ?? "")”, and it isn’t saved as a file.")
            }
    }

    private var isSavingDraft: Binding<Bool> {
        Binding {
            isActive && session.savesDraft
        } set: { isShown in
            if isActive, !isShown { session.savesDraft = false }
        }
    }

    private var isAskingAboutDraft: Binding<Bool> {
        Binding {
            isActive && session.asksAboutDraft
        } set: { isShown in
            if isActive, !isShown { session.asksAboutDraft = false }
        }
    }

    private var isChoosingFile: Binding<Bool> {
        Binding {
            isActive && session.fileRequest != nil
        } set: { isShown in
            if isActive, !isShown { session.finishFileRequest() }
        }
    }

    private var contentTypes: [UTType] {
        if case .folder = session.lastFileRequest { [.folder] } else { [.json, .jsonSchema, .text, .data] }
    }

    private var confirmation: Text {
        switch session.lastFileRequest {
        case .schema: Text("Attach")
        case .comparison: Text("Compare")
        case .folder: Text("Allow")
        }
    }

    /// Where the panel starts.
    private var folder: URL? {
        guard case .folder(let file) = session.lastFileRequest else { return nil }
        return isForParts(file) ? session.schemaFiles?.folderToAllow : file.deletingLastPathComponent()
    }

    private func isForParts(_ file: URL) -> Bool { session.schemaFiles?.blocked.contains(file) == true }

    private var message: Text {
        switch session.lastFileRequest {
        case .schema:
            if let attached = session.attached, attached.unavailable != nil { return Text("Locate “\(attached.name)”, or choose another schema.") }
            if let named = session.namedSchema { return Text("Choose a schema for “\(session.fileName)”. It names “\(named)”.") }
            return Text("Choose a schema to validate “\(session.fileName)” with.")
        case .comparison: return Text("Choose a file to compare with “\(session.fileName)”.")
        case .folder(let file) where isForParts(file):
            return Text("Choose the folder that has “\(file.lastPathComponent)” and the schema’s other files in it, so Bracket can read them.")
        case .folder(let file):
            return Text(
                "Choose the folder “\(file.lastPathComponent)” is in. Bracket can then read the files there, to find schemas for your documents.")
        }
    }

    private func fileChosen(_ url: URL) {
        switch session.lastFileRequest {
        case .schema: session.attachSchema(at: url)
        case .folder(let file): session.allowFolder(url, for: file)
        case .comparison:
            let model = ComparisonModel(before: session.fileContents().text, beforeName: session.fileName, after: .file(url))
            #if os(macOS)
            openWindow(id: ComparisonWindow.id, value: model.id)
            #else
            session.comparison = model
            #endif
        }
    }
}

/// The inspector beside the document. Apple Vision Pro has no inspector column, so there it's a
/// panel at the trailing edge. On iPhone it's a sheet, which ``SessionModals`` presents.
private struct InspectorPanel: ViewModifier {
    @Bindable var session: DocumentSession
    var isSheet: Bool

    func body(content: Content) -> some View {
        #if os(visionOS)
        HStack(spacing: 0) {
            content
            if session.showsInspector, !isSheet {
                Divider()
                InspectorView(session: session)
                    .frame(width: 340)
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.snappy, value: session.showsInspector)
        #else
        content
            .inspector(isPresented: isSheet ? .constant(false) : $session.showsInspector) {
                // Even while it's hidden, the sheet's title and Close button would join the window's bar.
                if !isSheet {
                    InspectorView(session: session)
                        .inspectorColumnWidth(min: 260, ideal: 300, max: 440)
                }
            }
        #endif
    }
}

/// A short message over the bottom of the document. It goes away by itself.
struct NoticeOverlay: ViewModifier {
    var session: DocumentSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let notice = session.notice {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(notice.message)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Dismiss", systemImage: "xmark") { session.dismissNotice(notice.id) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .frame(maxWidth: 460)
                    .panelGlass(in: .rect(cornerRadius: 14))
                    // Above the status bar.
                    .padding(.bottom, 46)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: notice.id) {
                        try? await Task.sleep(for: .seconds(6))
                        session.dismissNotice(notice.id)
                    }
                }
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: session.notice)
    }
}
