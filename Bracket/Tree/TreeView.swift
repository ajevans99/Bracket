import BracketCore
import SwiftUI

/// The document as a tree that opens and closes.
struct TreeView: View {
    @Bindable var session: DocumentSession
    @FocusState private var searchFocused: Bool
    @State private var isSearching = false
    @ScaledMetric(relativeTo: .body) private var scaledRowHeight = Self.rowHeight

    #if os(macOS)
    private static let rowHeight: CGFloat = 24
    #elseif os(visionOS)
    private static let rowHeight: CGFloat = 48
    #else
    private static let rowHeight: CGFloat = 38
    #endif

    var body: some View {
        content
            .searchable(text: $session.searchText, isPresented: $isSearching, placement: .toolbar, prompt: Text("Search keys and values"))
            .searchFocused($searchFocused)
            .autocorrectionDisabled()
            #if os(iOS)
        .searchToolbarBehavior(.minimize)
            #endif
            .onChange(of: session.searchRequests) {
                isSearching = true
                searchFocused = true
            }
    }

    @ViewBuilder private var content: some View {
        if let rows = session.rows {
            UnderBars {
                RowList(
                    count: rows.count,
                    rowHeight: scaledRowHeight,
                    version: AnyHashable(TreeVersion(rows: rows, issues: session.issues)),
                    selection: session.selection.flatMap { rows.row(of: $0) },
                    change: session.rowChange,
                    scrollRequests: session.scrollRequests,
                    onSelect: { session.select(rows[$0]) },
                    onActivate: { row in
                        if rows.isExpandable(rows[row]) {
                            session.toggle(row: row)
                        } else {
                            #if os(macOS)
                            session.showsInspector = true
                            #endif
                        }
                    },
                    onExpand: { expand(rows, $0, $1) },
                    onDelete: { session.remove(rows[$0]) },
                    actions: { session.actions(for: rows[$0]) }
                ) { row, isEmphasized in
                    TreeRow(rows: rows, node: rows[row], issues: session.issueNodes, isEmphasized: isEmphasized) { session.toggle(row: row) }
                }
            }
            .overlay {
                if session.searchTotal == 0 { ContentUnavailableView.search(text: session.searchText) }
            }
        } else if session.analysis.isBlank {
            ContentUnavailableView {
                Label("Empty Document", systemImage: "curlybraces")
            } description: {
                Text("Type or paste JSON as text to see its tree.")
            } actions: {
                Button("Show Text") { session.mode = .text }
            }
        } else if let issue = session.issues.first {
            ContentUnavailableView {
                Label("Not Valid JSON", systemImage: "exclamationmark.triangle")
            } description: {
                Text("\(issue.place): \(issue.message)")
            } actions: {
                if !session.isReadOnlyText { Button("Show in Text") { session.show(issue) } }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The arrow keys open and close a container, or move between it and what's in it.
    private func expand(_ rows: TreeRows, _ row: Int, _ opens: Bool) {
        let node = rows[row]
        if rows.isExpandable(node), rows.isExpanded(node) != opens {
            session.toggle(row: row)
        } else if opens, rows.isExpandable(node), row + 1 < rows.count {
            session.select(rows[row + 1])
        } else if !opens, let parent = rows.tree.parent(node) {
            session.select(parent)
        }
    }
}

/// What tells one state of the rows from another, without comparing them all.
nonisolated private struct TreeVersion: Hashable {
    private var tree: Int
    private var count: Int
    private var isFiltered: Bool
    private var issues: [Issue]

    init(rows: TreeRows, issues: [Issue]) {
        tree = rows.tree.source.bytes.withUnsafeBufferPointer { Int(bitPattern: $0.baseAddress) }
        count = rows.count
        isFiltered = rows.isFiltered
        self.issues = issues
    }
}

/// A key or index, and its value or how much is in it.
private struct TreeRow: View {
    var rows: TreeRows
    var node: JSONTree.Node
    var issues: Set<JSONTree.Node>
    var isEmphasized: Bool
    var toggle: () -> Void

    #if os(macOS)
    private static let indent: CGFloat = 16
    #else
    private static let indent: CGFloat = 18
    #endif

    var body: some View {
        let tree = rows.tree
        let kind = tree.kind(node)
        HStack(spacing: 6) {
            chevron
            key
                .layoutPriority(1)
            if kind.isContainer {
                Text(TreeCount.text(tree.childCount(node), kind))
                    .foregroundStyle(style(.secondary))
                if !rows.isExpanded(node), let summary = summary {
                    Text(summary)
                        .foregroundStyle(style(.tertiary))
                }
            } else {
                Text(verbatim: value)
                    .foregroundStyle(isEmphasized ? AnyShapeStyle(.white) : AnyShapeStyle(JSONPalette.color(for: kind)))
            }
            Spacer(minLength: 4)
            if issues.contains(node) {
                Image(systemName: isIssueInside ? "circle.fill" : "exclamationmark.circle.fill")
                    .font(isIssueInside ? .system(size: 6) : .body)
                    .foregroundStyle(isEmphasized ? .white : Color(JSONPalette.error))
                    .accessibilityLabel(isIssueInside ? "Contains problems" : "Has a problem")
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.leading, CGFloat(min(tree.depth(node), 40)) * Self.indent)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(rows.isExpandable(node) ? .isButton : [])
        .accessibilityValue(rows.isExpandable(node) ? (rows.isExpanded(node) ? Text("Expanded") : Text("Collapsed")) : Text(verbatim: ""))
        .accessibilityAction(named: rows.isExpanded(node) ? "Collapse" : "Expand", toggle)
    }

    private var isIssueInside: Bool { rows.tree.kind(node).isContainer && rows.tree.children(node).contains { issues.contains($0) } }

    @ViewBuilder private var chevron: some View {
        if rows.isExpandable(node) {
            Button(action: toggle) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(style(.secondary))
                    .rotationEffect(.degrees(rows.isExpanded(node) ? 90 : 0))
                    .frame(width: 16)
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
        } else {
            Color.clear.frame(width: 16)
        }
    }

    @ViewBuilder private var key: some View {
        if let key = rows.tree.key(node) {
            Text(verbatim: key.count > 200 ? key.prefix(200) + "…" : key)
                .fontWeight(.medium)
                .foregroundStyle(style(.primary, onSelection: 1))
        } else if node == JSONTree.root {
            Image(systemName: rows.tree.kind(node).symbolName)
                .foregroundStyle(style(.secondary))
        } else {
            Text(verbatim: "[\(rows.tree.ordinal(node))]")
                .monospacedDigit()
                .foregroundStyle(style(.secondary))
        }
    }

    private var value: String {
        let (text, isTruncated) = rows.tree.source.prefix(of: rows.tree.range(node), limit: 400)
        return isTruncated ? text + "…" : text
    }

    /// The first few plain values in a closed container, to tell items apart.
    private var summary: String? {
        let tree = rows.tree
        var parts: [String] = []
        for child in tree.children(node).prefix(8) where !tree.kind(child).isContainer {
            let (text, isTruncated) = tree.source.prefix(of: tree.range(child), limit: 40)
            let value = tree.kind(child) == .string && !isTruncated ? tree.string(child) ?? text : text + (isTruncated ? "…" : "")
            parts.append(tree.key(child).map { "\($0): \(value)" } ?? value)
            if parts.count == 3 { break }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "  ")
    }

    private func style(_ style: HierarchicalShapeStyle, onSelection opacity: Double = 0.75) -> AnyShapeStyle {
        isEmphasized ? AnyShapeStyle(.white.opacity(opacity)) : AnyShapeStyle(style)
    }
}

enum TreeCount {
    /// Such as “3 keys” or “12 items”.
    static func text(_ count: Int, _ kind: JSONKind) -> String {
        kind == .object
            ? (count == 1 ? String(localized: "1 key") : String(localized: "\(count.formatted()) keys"))
            : (count == 1 ? String(localized: "1 item") : String(localized: "\(count.formatted()) items"))
    }
}

extension JSONKind {
    var symbolName: String {
        switch self {
        case .object: "curlybraces"
        case .array: "square.stack"
        case .string: "textformat"
        case .number: "number"
        case .boolean: "checkmark.square"
        case .null: "circle.slash"
        }
    }

    var title: String {
        switch self {
        case .object: String(localized: "Object")
        case .array: String(localized: "Array")
        case .string: String(localized: "String")
        case .number: String(localized: "Number")
        case .boolean: String(localized: "Boolean")
        case .null: String(localized: "Null")
        }
    }
}
