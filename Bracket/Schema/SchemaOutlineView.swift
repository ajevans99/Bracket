import BracketCore
import SwiftUI

/// The schema attached to a document, as an outline or as text. It's edited in its own window.
struct AttachedSchemaView: View {
    var session: DocumentSession

    var body: some View {
        if let schema = session.attached {
            VStack(spacing: 0) {
                if let message = schema.message { banner(message, schema) }
                switch schema.state {
                case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed:
                    ContentUnavailableView {
                        Label("Couldn’t Read the Schema", systemImage: "exclamationmark.triangle")
                    } actions: {
                        Button("Attach Another Schema…") { session.request(.schema) }
                    }
                case .ready(let document):
                    if session.schemaMode == .text {
                        TextReader(source: document.tree.source)
                    } else if let outline = schema.outline {
                        SchemaOutlineView(outline: outline)
                    }
                }
            }
        }
    }

    private func banner(_ message: String, _ schema: AttachedSchema) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .accessibilityHidden(true)
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            #if os(macOS)
            if let url = schema.url {
                Button("Open Schema") { DocumentOpener.open([url]) }
                    .controlSize(.small)
            }
            #endif
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// A schema as a list of what it describes: names, types and descriptions, opened as they're read.
struct SchemaOutlineView: View {
    @Bindable var outline: SchemaOutlineModel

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
