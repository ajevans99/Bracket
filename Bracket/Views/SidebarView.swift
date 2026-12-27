import BracketCore
import SwiftUI

/// The document, its schema, what's wrong with it, and its top level to jump around.
struct SidebarView: View {
    var session: DocumentSession
    /// Called after something is chosen, to put away the sheet the sidebar is in on iPhone.
    var onChoose: () -> Void = {}
    @AppStorage("ShowsProblems") private var showsProblems = true
    @AppStorage("ShowsUnusual") private var showsUnusual = true
    @AppStorage("ShowsContents") private var showsContents = true

    private enum Item: Hashable {
        case document, schema
        case schemaFile(SchemaFiles.Item.ID)
        case issue(Issue.ID)
        case oddity(DocumentSummary.Oddity.ID)
        case value(JSONTree.Node)
    }

    var body: some View {
        List(selection: selection) {
            Section {
                Label(session.fileName, systemImage: session.isSchema ? "list.bullet.rectangle" : "curlybraces")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .tag(Item.document)
            }
            // Where it's read-only, the schema is chosen outside of here.
            if session.isSchema {
                if !session.ownFiles.items.isEmpty { referencesSection }
            } else if !session.isReadOnly || session.attached != nil {
                schemaSection
            }
            if !session.issues.isEmpty { problemsSection }
            // From before the last change until there's a new one, so that what's below doesn't jump while typing.
            if session.tree != nil, let summary = session.summary?.summary, !summary.oddities.isEmpty { unusualSection(summary) }
            if !contents.isEmpty { contentsSection }
        }
        .listStyle(.sidebar)
    }

    /// Selecting here moves the document, and moving in the document selects here.
    private var selection: Binding<Item?> {
        Binding {
            if session.subject == .schema {
                guard let related = session.related else { return .schema }
                return session.schemaFiles?.items.first { related.isAt($0) }.map { .schemaFile($0.id) }
            }
            if let issue = session.selectedIssue { return .issue(issue) }
            if let oddity = session.selectedOddity { return .oddity(oddity) }
            // In the summary, a place stands for more than its first value.
            if session.mode == .summary { return .document }
            if let tree = session.tree, let selection = session.selection, let top = Self.topLevel(selection, in: tree), contents.contains(top) {
                return .value(top)
            }
            return .document
        } set: { item in
            switch item {
            case .document?:
                session.subject = .document
                session.select(session.tree == nil ? nil : JSONTree.root)
            case .schema?:
                session.related = nil
                session.subject = .schema
            case .schemaFile(let id)?: if let item = session.schemaFiles?.items.first(where: { $0.id == id }) { session.showSchemaFile(item) }
            case .issue(let id)?: if let issue = session.issues.first(where: { $0.id == id }) { session.show(issue) }
            case .oddity(let id)?: if let oddity = session.currentSummary?.summary.oddities.first(where: { $0.id == id }) { session.show(oddity) }
            case .value(let node)?: session.showPlace(of: node)
            case nil: return
            }
            onChoose()
        }
    }

    // MARK: Schema

    private var schemaSection: some View {
        Section("Schema") {
            if let schema = session.attached {
                SchemaRow(session: session, schema: schema)
                    .tag(Item.schema)
                    .contextMenu {
                        if !session.isReadOnly {
                            Button(schema.unavailable == nil ? "Attach Another Schema…" : "Locate Schema…") { session.request(.schema) }
                            Button("Detach Schema") { session.detachSchema() }
                        }
                    }
                files(schema.files)
            } else {
                suggestion
                Button {
                    session.request(.schema)
                } label: {
                    Label("Attach Schema…", systemImage: "plus")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Validate this document with a JSON Schema as you type")
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !session.isReadOnly, let url = urls.first(where: \.isFileURL) else { return }
            session.replacingDraft { session.attachSchema(at: url) }
        }
    }

    /// The other files of a schema that's open as a document.
    private var referencesSection: some View {
        Section("References") { files(session.ownFiles) }
    }

    @ViewBuilder private func files(_ files: SchemaFiles) -> some View {
        ForEach(files.items) { item in
            SchemaFileRow(session: session, item: item, isDownloading: files.downloading.contains(item.address))
                .tag(Item.schemaFile(item.id))
                .selectionDisabled(item.isMissing)
        }
        if !session.isReadOnly, let file = files.blocked.first {
            Button {
                session.request(.folder(of: file))
            } label: {
                Label("Allow Folder…", systemImage: "folder")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .help("Let Bracket read the folder that the schema’s other files are in")
        }
    }

    /// The schema the document leads to, when it can't be used yet.
    @ViewBuilder private var suggestion: some View {
        switch session.suggestion {
        case .allowFolder(let url)?:
            Button {
                session.request(.folder(of: url))
            } label: {
                Label("Use “\(url.lastPathComponent)”…", systemImage: "folder")
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .help("Let Bracket read the folder this schema is in")
        case .download(let address)?:
            DownloadButton(address: address, isDownloading: session.isDownloadingSchema) { session.downloadNamedSchema(address) }
        case .absent(let name)?:
            Label("“\(name)” can’t be found.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .help("The document names this schema in $schema.")
        case nil: EmptyView()
        }
    }

    // MARK: Problems

    private var problemsSection: some View {
        Section(isExpanded: $showsProblems) {
            ForEach(session.issues.prefix(200)) { issue in
                IssueRow(issue: issue)
                    .tag(Item.issue(issue.id))
            }
            if session.issueCount > 200 {
                Text("And \((session.issueCount - 200).formatted()) more")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Problems (\(session.issueCount.formatted()))")
        }
    }

    // MARK: Unusual values

    private static let unusualLimit = 50

    /// What's found while making the summary, listed like problems because they're also worth a look.
    private func unusualSection(_ summary: DocumentSummary) -> some View {
        Section(isExpanded: $showsUnusual) {
            ForEach(summary.oddities.prefix(Self.unusualLimit)) { oddity in
                OddityRow(summary: summary, oddity: oddity)
                    .tag(Item.oddity(oddity.id))
            }
            if summary.oddities.count > Self.unusualLimit {
                Text("And \((summary.oddities.count - Self.unusualLimit).formatted()) more")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Unusual (\(summary.oddities.count.formatted()))")
        }
    }

    // MARK: Contents

    private static let contentsLimit = 200

    /// The document's top-level values, when there are few enough to list.
    private var contents: [JSONTree.Node] {
        guard let tree = session.tree, tree.kind(JSONTree.root).isContainer else { return [] }
        return Array(tree.children(JSONTree.root).prefix(Self.contentsLimit))
    }

    private var contentsSection: some View {
        Section(isExpanded: $showsContents) {
            if let tree = session.tree {
                ForEach(contents, id: \.self) { node in
                    ContentsRow(tree: tree, node: node)
                        .tag(Item.value(node))
                }
                if tree.childCount(JSONTree.root) > Self.contentsLimit {
                    Text("And \((tree.childCount(JSONTree.root) - Self.contentsLimit).formatted()) more")
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Contents")
        }
    }

    private static func topLevel(_ node: JSONTree.Node, in tree: JSONTree) -> JSONTree.Node? {
        guard node != JSONTree.root, node < tree.count else { return nil }
        var node = node
        while let parent = tree.parent(node), parent != JSONTree.root { node = parent }
        return node
    }
}

private struct SchemaRow: View {
    var session: DocumentSession
    var schema: AttachedSchema

    var body: some View {
        HStack(spacing: 6) {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(schema.name)
                    if schema.unavailable == nil, let host = schema.webAddress?.host() {
                        Text(host)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if schema.unavailable != nil {
                        Text(schema.document == nil ? "Can’t be found" : "Using a saved copy")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: "list.bullet.rectangle")
            }
            .lineLimit(1)
            .truncationMode(.middle)
            Spacer(minLength: 4)
            status
        }
        .help(schema.unavailable ?? schema.message ?? schema.name)
    }

    @ViewBuilder private var status: some View {
        if schema.message != nil || schema.unavailable != nil {
            Image(systemName: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .accessibilityLabel(schema.document == nil || schema.message != nil ? "Can’t validate" : "Missing")
        } else if session.isValidating || schema.document == nil {
            ProgressView().controlSize(.mini)
        }
    }
}

private struct IssueRow: View {
    var issue: Issue

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(issue.message)
                    .lineLimit(3)
                Text(issue.place)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        } icon: {
            Image(systemName: issue.severity == .error ? "exclamationmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(Color(JSONPalette.color(for: issue.severity)))
        }
        .accessibilityElement(children: .combine)
    }
}

private struct OddityRow: View {
    var summary: DocumentSummary
    var oddity: DocumentSummary.Oddity

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: summary.message(oddity))
                    .lineLimit(4)
                Text(verbatim: place)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        } icon: {
            Image(systemName: DocumentSummary.Oddity.symbolName)
        }
        .accessibilityElement(children: .combine)
    }

    /// Exactly where, when there's one.
    private var place: String { oddity.count == 1 ? summary.tree.path(oddity.node).expression : summary.path(oddity.place) }
}

private struct ContentsRow: View {
    var tree: JSONTree
    var node: JSONTree.Node

    var body: some View {
        let kind = tree.kind(node)
        Label(tree.key(node) ?? "[\(tree.ordinal(node))]", systemImage: kind.symbolName)
            .lineLimit(1)
            .truncationMode(.middle)
            .badge(kind.isContainer ? Text(tree.childCount(node).formatted(.number.notation(.compactName))).monospacedDigit() : nil)
    }
}

#if !os(macOS)
/// The sidebar on iPhone.
struct NavigatorSheet: View {
    var session: DocumentSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SidebarView(session: session) { dismiss() }
                .navigationTitle("Navigator")
                .toolbarTitleDisplayMode(.inline)
                // Without these, the bar takes on the document's title and Back button.
                .toolbarRole(.navigationStack)
                .navigationBarBackButtonHidden()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") { dismiss() }
                    }
                }
        }
        // It covers the document's.
        .modifier(NoticeOverlay(session: session))
        .modifier(FileChooser(session: session))
        .presentationDetents([.medium, .large])
    }
}
#endif
