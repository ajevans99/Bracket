import BracketCore
import SwiftUI

/// The attached schema, as an outline or as text to edit.
struct AttachedSchemaView: View {
    var session: DocumentSession
    var schema: AttachedSchema
    var isCompact: Bool
    /// Whether it's in front. Behind the document, only its editor stays.
    var isShowing: Bool

    var body: some View {
        VStack(spacing: 0) {
            if isShowing { SchemaBanner(session: session, schema: schema, isCompact: isCompact) }
            ZStack {
                if let editor = schema.editor {
                    textEditor(editor)
                        .opacity(session.schemaMode == .text ? 1 : 0)
                        .allowsHitTesting(session.schemaMode == .text)
                        .accessibilityHidden(!isShowing || session.schemaMode != .text)
                }
                if isShowing, session.schemaMode == .outline || schema.editor == nil { content }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func textEditor(_ editor: EditorModel) -> some View {
        UnderBars {
            #if os(macOS)
            CodeEditor(model: editor, isEditable: !schema.isReadOnly, ownUndoManager: schema.undoManager)
            #else
            CodeEditor(model: editor, showsLineNumbers: !isCompact, isEditable: !schema.isReadOnly, ownUndoManager: schema.undoManager)
            #endif
        }
        .overlay(alignment: .top) { PinnedLines(model: editor, showsLineNumbers: !isCompact) }
        .modifier(SuggestionOverlay(model: editor))
    }

    @ViewBuilder private var content: some View {
        switch schema.state {
        case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            ContentUnavailableView {
                Label("Couldn’t Read the Schema", systemImage: "exclamationmark.triangle")
            } actions: {
                if schema.editor != nil { Button("Show Text") { session.schemaMode = .text } }
                if schema.unavailable == nil, schema === session.attached, !session.isReadOnly {
                    Button("Attach Another Schema…") { session.request(.schema) }
                }
            }
        case .ready(let document):
            if session.schemaMode == .text {
                TextReader(source: document.main.source)
            } else if let outline = schema.outline {
                SchemaOutlineView(outline: outline, onDefinition: { session.goToDefinition() }, onEdit: { session.schemaMode = .text })
            }
        }
    }
}

/// What there is to know, or decide, about the attached schema.
private struct SchemaBanner: View {
    var session: DocumentSession
    var schema: AttachedSchema
    var isCompact: Bool

    var body: some View {
        if let unavailable = schema.unavailable {
            banner(unavailableText(unavailable), isWarning: true, isWide: true) {
                if isAttached { Button("Locate…") { session.request(.schema) } }
                if schema.text != nil { Button("Save Copy…") { session.savesDraft = true } }
            }
        } else if schema.conflict != nil {
            banner("This schema was also changed in another app or window. Your changes aren’t saved.", isWarning: true, isWide: true) {
                Button("Keep Mine") { schema.keepMine() }
                Button("Use Theirs") { schema.useFile() }
            }
        } else if let error = schema.saveError {
            banner("Couldn’t save the schema. \(error)", isWarning: true, isWide: true) {
                Button("Try Again") { Task { await schema.save() } }
            }
        } else if let message = schema.message, session.schemaMode == .outline || schema.editor == nil {
            // In the text, what's wrong is marked where it is.
            banner("\(message)", isWarning: true) {}
        } else if let address = schema.webAddress, let date = SchemaDownloads.shared.download(of: address)?.date {
            banner("Downloaded from \(address.host() ?? "") on \(date.formatted(date: .abbreviated, time: .omitted)).", isWarning: false) {
                if !session.isReadOnly { Button("Download Again") { session.downloadAgain(address) } }
            }
        } else if schema.isReadOnly, !schema.isBuiltIn {
            banner("Bracket doesn’t have permission to change this file.", isWarning: false) {
                if isAttached { Button("Attach Again…") { session.request(.schema) } }
            }
        } else if schema.isDraft {
            banner(
                session.fileURL == nil ? "This draft isn’t saved." : "This draft is kept with “\(session.fileName)”. Save it to use it anywhere else.",
                isWarning: false
            ) {
                Button("Save…") { session.savesDraft = true }
            }
        }
    }

    private var isAttached: Bool { schema === session.attached }

    private func unavailableText(_ message: String) -> LocalizedStringKey {
        if schema.hasUnsavedEdits { return "\(message) Your changes aren’t saved." }
        guard schema.document != nil else { return "\(message)" }
        guard let copied = schema.link?.copied else { return "\(message) Bracket is using a saved copy." }
        return "\(message) Bracket is using a copy from \(copied.formatted(date: .abbreviated, time: .omitted))."
    }

    /// - Parameter isWide: Whether the message needs the actions below it on iPhone.
    private func banner(
        _ message: LocalizedStringKey, isWarning: Bool, isWide: Bool = false, @ViewBuilder actions: () -> some View
    ) -> some View {
        let isStacked = isWide && isCompact
        let layout =
            isStacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if isWarning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .accessibilityHidden(true)
                }
                // Without a fixed height, which AppKit would measure at the narrowest width and
                // stretch the window's content to fit.
                Text(message)
            }
            if !isStacked { Spacer(minLength: 8) }
            HStack(spacing: 8, content: actions)
                .controlSize(.small)
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
        .overlay(alignment: .bottom) { VStack(spacing: 0) { Divider() } }
    }
}

/// A schema as a list of what it describes: names, types and descriptions, opened as they're read.
struct SchemaOutlineView: View {
    @Bindable var outline: SchemaOutlineModel
    /// Goes to what the selection's reference leads to.
    var onDefinition: (() -> Void)?
    /// Shows the selection in the text, for a schema that's edited here.
    var onEdit: (() -> Void)?

    var body: some View {
        ScrollViewReader { proxy in
            List(selection: $outline.selection) {
                ForEach(outline.lines) { line in
                    SchemaLine(line: line, isExpanded: outline.expanded.contains(line.id)) { outline.toggle(line.id) }
                        .tag(line.id)
                        .listRowSeparator(.hidden)
                        #if !os(macOS)
                    // Like the tree's. The system's solid color hides Required and shows
                    // through the sidebars, and its white text needs that color behind it.
                    .foregroundStyle(Color(uiColor: .label), Color(uiColor: .secondaryLabel))
                    .listRowBackground(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(line.id == outline.selection ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.clear))
                            .padding(.horizontal, 6)
                    )
                        #endif
                        .id(line.id)
                        .contextMenu {
                            if let onEdit {
                                Button("Show in Text") {
                                    outline.selection = line.id
                                    onEdit()
                                }
                            }
                            if let onDefinition, outline.schema.target(of: line.item.node) != nil {
                                Button("Go to Definition") {
                                    outline.selection = line.id
                                    onDefinition()
                                }
                            }
                            Button("Copy JSON Pointer") { Platform.copy(outline.schema.tree.path(line.item.node).pointer) }
                            if line.isExpandable {
                                Button(outline.expanded.contains(line.id) ? "Collapse" : "Expand") { outline.toggle(line.id) }
                            }
                            Divider()
                            Button("Expand All") { outline.expandAll() }
                            Button("Collapse All") { outline.collapseAll() }
                        }
                }
            }
            .scrollContentBackground(.hidden)
            #if os(macOS)
            .listStyle(.inset)
            .onKeyPress(.rightArrow) { setExpanded(true) }
            .onKeyPress(.leftArrow) { setExpanded(false) }
            #else
            .listStyle(.plain)
            #endif
            .onChange(of: outline.scrollRequests, initial: true) {
                guard let selection = outline.selection else { return }
                Task { proxy.scrollTo(selection, anchor: .center) }
            }
        }
    }

    #if os(macOS)
    private func setExpanded(_ isExpanded: Bool) -> KeyPress.Result {
        guard let line = outline.selectedLine, line.isExpandable else { return .ignored }
        outline.setExpanded(line.id, isExpanded)
        return .handled
    }
    #endif
}

private struct SchemaLine: View {
    var line: SchemaOutlineModel.Line
    var isExpanded: Bool
    var toggle: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if line.isExpandable {
                Button(action: toggle) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 16, height: 16)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "Collapse" : "Expand")
            } else {
                Color.clear.frame(width: 16, height: 1)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: line.item.name)
                        .fontWeight(isKey ? .medium : .regular)
                        .italic(line.item.role == .pattern)
                        .foregroundStyle(isKey || line.item.role == .root ? .primary : .secondary)
                    Text(verbatim: line.summary.type)
                        .foregroundStyle(.secondary)
                    if line.item.isRequired {
                        Text("Required")
                            .font(.caption)
                            .foregroundStyle(.tint)
                    }
                    ForEach(line.summary.flags, id: \.self) { flag in
                        Text(flag)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .lineLimit(1)
                if let detail {
                    Text(verbatim: detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, CGFloat(line.depth) * 18)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var isKey: Bool { [.property, .definition].contains(line.item.role) }

    private var detail: String? {
        if let description = line.summary.description { return description }
        if !line.summary.allowedValues.isEmpty { return line.summary.allowedValues.prefix(8).joined(separator: ", ") }
        return line.item.role == .definition ? nil : line.summary.title == line.item.name ? nil : line.summary.title
    }
}
