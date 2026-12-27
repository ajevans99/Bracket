import BracketCore
import SwiftUI
import UniformTypeIdentifiers

/// View JSON's one screen. Everything in it is Bracket's own.
struct ViewerView: View {
    @Bindable var viewer: Viewer
    var close: () -> Void
    @State private var isChoosingFile = false

    var body: some View {
        NavigationStack {
            content
                .navigationTitle((viewer.name as NSString).deletingPathExtension)
                .windowSubtitle(viewer.session?.shownSchema?.name ?? "")
                .toolbarTitleDisplayMode(.inline)
                .toolbar { toolbar }
        }
        .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.json, .jsonSchema, .text, .data]) { result in
            if case .success(let url) = result { viewer.addSchema(at: url) }
        }
    }

    @ViewBuilder private var content: some View {
        switch viewer.state {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready(let session): SharedJSON(session: session)
        case .failed(let title, let message):
            ContentUnavailableView(title, systemImage: "curlybraces", description: Text(message))
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            if let session = viewer.session, session.subject == .schema {
                Button("Back", systemImage: "chevron.backward") { session.subject = .document }
            } else {
                Button("Close", systemImage: "xmark", action: close)
            }
        }
        if viewer.canCheck { ToolbarItem(placement: .primaryAction) { schemaMenu } }
        if let file = viewer.file { ToolbarItem(placement: .primaryAction) { ShareLink(item: file) } }
    }

    private var schemaMenu: some View {
        Menu("Schema", systemImage: "list.bullet.rectangle") {
            if viewer.isTooBigToCheck {
                Text("To check JSON over \(Limits.automaticValidation.formatted(.byteCount(style: .file))), share it with Bracket.")
            } else {
                Picker("Check With", selection: $viewer.schemaID) {
                    Text("No Schema").tag(Viewer.Schema.ID?.none)
                    ForEach(viewer.schemas) { Text($0.name).tag(Optional($0.id)) }
                }
                .pickerStyle(.inline)
                Button("Choose File…", systemImage: "folder") { isChoosingFile = true }
            }
        }
    }
}

/// The JSON as a tree, or as text where it isn't valid. A schema that's read takes its place.
private struct SharedJSON: View {
    @Bindable var session: DocumentSession

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { ContentBackground().ignoresSafeArea() }
            .modifier(DocumentStatus(session: session, isCompact: true))
            .modifier(NoticeOverlay(session: session))
            .sheet(isPresented: $session.showsNavigator) { NavigatorSheet(session: session) }
            .sheet(isPresented: $session.showsInspector) {
                InspectorView(session: session, isSheet: true)
                    .presentationDetents([.medium, .large])
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
            .onChange(of: session.showsNavigator) { _, isShown in
                if isShown { session.showsInspector = false }
            }
    }

    @ViewBuilder private var content: some View {
        if session.subject == .schema, let schema = session.shownSchema {
            AttachedSchemaView(session: session, schema: schema, isCompact: true, isShowing: true)
                .id(schema.id)
        } else if session.mode == .tree {
            TreeView(session: session)
        } else if session.isReadOnlyText {
            TextReader(source: session.analysis.source)
        } else {
            UnderBars { CodeEditor(model: session.editor, showsLineNumbers: false, isEditable: false) }
                .overlay(alignment: .top) { PinnedLines(model: session.editor, showsLineNumbers: false) }
        }
    }
}
