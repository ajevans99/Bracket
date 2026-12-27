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
        if let shown = session.shownRows {
            let isXRay = session.isXRay
            UnderBars {
                RowList(
                    count: shown.count,
                    rowHeight: scaledRowHeight,
                    version: AnyHashable(
                        TreeVersion(
                            rows: shown, issues: session.issues, notes: session.notesVersion, appearance: Appearance.shared.version,
                            matcher: session.matcher, isXRay: isXRay, xray: session.xrayVersion)),
                    selection: session.selection.flatMap { shown.rows.row(of: $0) }.map(shown.index),
                    change: session.rowChange,
                    scrollRequests: session.scrollRequests,
                    canSelect: { shown.treeRow(at: $0) != nil },
                    onSelect: { if case .value(let node) = shown[$0] { session.select(node) } },
                    onActivate: { rowActivated(shown, $0) },
                    onExpand: { if let row = shown.treeRow(at: $0) { expand(shown.rows, row, $1) } },
                    onDelete: { if case .value(let node) = shown[$0] { session.remove(node) } },
                    actions: { actions(shown[$0]) }
                ) { index, isEmphasized in
                    row(shown, index, isEmphasized: isEmphasized, isXRay: isXRay)
                }
            }
            .overlay {
                if session.searchTotal == 0 { ContentUnavailableView.search(text: session.searchText) }
            }
            #if os(macOS)
            .modifier(XRayKey(session: session))
            #endif
        } else {
            TreeUnavailable(session: session, description: Text("Type or paste JSON as text to see its tree."))
        }
    }

    @ViewBuilder private func row(_ shown: XRayRows, _ index: Int, isEmphasized: Bool, isXRay: Bool) -> some View {
        switch shown[index] {
        case .value(let node):
            TreeRow(
                rows: shown.rows, node: node, issues: session.issueNodes, notes: session.notes?[node] ?? [], matcher: session.matcher,
                isEmphasized: isEmphasized, xray: isXRay ? session.xray(of: node) : nil
            ) { if let row = shown.treeRow(at: index) { session.toggle(row: row) } }
        case .unset(let key, let object):
            UnsetRow(key: key, allowance: session.allowance(for: key), depth: shown.rows.tree.depth(object) + 1) {
                session.add(key, to: object)
            }
            .disabled(!session.canEditTree)
        case .more(let count, let object):
            Button(count == 1 ? "1 more key" : "\(count.formatted()) more keys") { session.listAllKeys(of: object) }
                .buttonStyle(.borderless)
                .foregroundStyle(.tint)
                .padding(.leading, TreeRow.leading(depth: shown.rows.tree.depth(object) + 1) + 22)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private func rowActivated(_ shown: XRayRows, _ index: Int) {
        switch shown[index] {
        case .value(let node) where shown.rows.isExpandable(node): if let row = shown.treeRow(at: index) { session.toggle(row: row) }
        case .value:
            #if os(macOS)
            session.showsInspector = true
            #else
            // With nothing to edit, a tap can only mean a closer look.
            if session.isReadOnly { session.showsInspector = true }
            #endif
        case .unset(let key, let object): session.add(key, to: object)
        case .more(_, let object): session.listAllKeys(of: object)
        }
    }

    private func actions(_ row: XRayRows.Row) -> [ValueAction] {
        switch row {
        case .value(let node): session.actions(for: node)
        case .unset(let key, let object):
            session.canEditTree ? [ValueAction(title: String(localized: "Add “\(key.name)”"), symbolName: "plus") { session.add(key, to: object) }] : []
        case .more: []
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

/// Why there's no tree, or nothing made from it, to show: the document is empty, isn't JSON, or is being read.
struct TreeUnavailable: View {
    var session: DocumentSession
    /// What to do about an empty document.
    var description: Text

    var body: some View {
        if session.analysis.isBlank {
            ContentUnavailableView {
                Label("Empty Document", systemImage: "curlybraces")
            } description: {
                description
            } actions: {
                Button("Show Text") { session.mode = .text }
            }
        } else if session.tree == nil, let issue = session.issues.first {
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
}

/// What tells one state of the rows from another, without comparing them all.
nonisolated private struct TreeVersion: Hashable {
    private var tree: Int
    private var count: Int
    private var isFiltered: Bool
    private var issues: [Issue]
    private var notes: Int
    private var appearance: Int
    private var matcher: HighlightMatcher
    private var isXRay: Bool
    private var xray: Int

    init(rows: XRayRows, issues: [Issue], notes: Int, appearance: Int, matcher: HighlightMatcher, isXRay: Bool, xray: Int) {
        tree = rows.rows.tree.source.bytes.withUnsafeBufferPointer { Int(bitPattern: $0.baseAddress) }
        count = rows.count
        isFiltered = rows.rows.isFiltered
        self.isXRay = isXRay
        self.xray = xray
        self.issues = issues
        self.notes = notes
        self.appearance = appearance
        self.matcher = matcher
    }
}

/// A key or index, and its value or how much is in it.
struct TreeRow: View {
    var rows: TreeRows
    var node: JSONTree.Node
    var issues: [JSONTree.Node: Issue.Severity]
    var notes: ValueNotes
    var matcher: HighlightMatcher
    var isEmphasized: Bool
    /// What the schema says, while that's showing instead of the value.
    var xray: SchemaXRay?
    var toggle: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    #if os(macOS)
    private static let indent: CGFloat = 16
    #else
    private static let indent: CGFloat = 18
    #endif

    /// Where a row's chevron is.
    static func leading(depth: Int) -> CGFloat { CGFloat(min(depth, 40)) * indent }

    var body: some View {
        let tree = rows.tree
        let kind = tree.kind(node)
        let effect = matcher.effect(for: node, in: tree, notes: notes)
        let isDim = effect == .dim || (notes.contains(.isDefault) && Appearance.shared.shows(.notes))
        HStack(spacing: 6) {
            chevron
            key(isDim: isDim)
                .bold(effect == .bold)
                .layoutPriority(1)
            ZStack(alignment: .leading) {
                if let xray {
                    AllowanceText(allowance: xray.allowance, isEmphasized: isEmphasized)
                        .transition(.opacity)
                } else {
                    HStack(spacing: 6) {
                        if kind.isContainer {
                            Text(TreeCount.text(tree.childCount(node), kind))
                                .foregroundStyle(style(.secondary))
                            if !rows.isExpanded(node), let summary = summary {
                                Text(summary)
                                    .foregroundStyle(style(.tertiary))
                            }
                        } else {
                            PlainValue(tree: tree, node: node, isDim: isDim, isBold: effect == .bold, isEmphasized: isEmphasized)
                        }
                    }
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: xray != nil)
            Spacer(minLength: 4)
            if xray?.isRequired == true { RequiredLabel(isEmphasized: isEmphasized) }
            if Appearance.shared.shows(.notes), let label = notes.label {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(style(.secondary))
            }
            if let severity = issues[node] {
                Image(systemName: isIssueInside ? "circle.fill" : "exclamationmark.circle.fill")
                    .font(isIssueInside ? .system(size: 6) : .body)
                    .foregroundStyle(isEmphasized ? .white : Color(JSONPalette.color(for: severity)))
                    .accessibilityLabel(isIssueInside ? "Contains problems" : "Has a problem")
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .background {
            if let tint = effect?.background, !isEmphasized {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(tint))
                    .padding(.leading, 18)
                    .padding(.vertical, 2)
            }
        }
        .padding(.leading, Self.leading(depth: tree.depth(node)))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(rows.isExpandable(node) ? .isButton : [])
        .accessibilityValue(rows.isExpandable(node) ? (rows.isExpanded(node) ? Text("Expanded") : Text("Collapsed")) : Text(verbatim: ""))
        .accessibilityAction(named: rows.isExpanded(node) ? "Collapse" : "Expand", toggle)
    }

    private var isIssueInside: Bool { rows.tree.kind(node).isContainer && rows.tree.children(node).contains { issues[$0] != nil } }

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

    @ViewBuilder private func key(isDim: Bool) -> some View {
        if let key = rows.tree.key(node) {
            let look = Appearance.shared.theme[.key]
            let showsNotes = Appearance.shared.shows(.notes)
            Text(verbatim: key.count > 200 ? key.prefix(200) + "…" : key)
                .italic(look.italic || (showsNotes && notes.contains(.isUnknown)))
                .fontWeight(look.bold ? .semibold : .medium)
                .strikethrough(showsNotes && notes.contains(.isDeprecated))
                .foregroundStyle(isEmphasized ? AnyShapeStyle(.white) : AnyShapeStyle(JSONPalette.color(isDim ? .punctuation : .key)))
        } else if node == JSONTree.root {
            Image(systemName: rows.tree.kind(node).symbolName)
                .foregroundStyle(style(.secondary))
        } else {
            Text(verbatim: "[\(rows.tree.ordinal(node))]")
                .monospacedDigit()
                .foregroundStyle(style(.secondary))
        }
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

/// Text, a number, or the like, and what it stands for.
struct PlainValue: View {
    var tree: JSONTree
    var node: JSONTree.Node
    var isDim = false
    var isBold = false
    var isEmphasized = false
    var underlinesLinks = true
    /// For the value, and not what's said about it.
    var font: Font?

    var body: some View {
        let appearance = Appearance.shared
        let part = JSONPalette.part(for: tree.kind(node))
        let meaning = tree.recognized(node)
        HStack(spacing: 6) {
            if case .color(let color, let opacity)? = meaning, appearance.shows(.swatches) { ColorSwatch(color: color, opacity: opacity) }
            Text(verbatim: value)
                .font(font)
                .fontWeight(appearance.theme[part].bold || isBold ? .semibold : nil)
                .italic(appearance.theme[part].italic)
                .underline(underlinesLinks && meaning?.isLink == true)
                .foregroundStyle(isEmphasized ? AnyShapeStyle(.white) : AnyShapeStyle(JSONPalette.color(isDim ? .punctuation : part)))
            if case .date(let date, let hasTime)? = meaning, appearance.shows(.dates) {
                Text(ReadableDate.text(date, hasTime: hasTime))
                    .foregroundStyle(isEmphasized ? AnyShapeStyle(.white.opacity(0.75)) : AnyShapeStyle(.secondary))
                    // Easier to read than the value, which is cut short first.
                    .layoutPriority(0.5)
            }
        }
    }

    private var value: String {
        let (text, isTruncated) = tree.source.prefix(of: tree.range(node), limit: 400)
        return isTruncated ? text + "…" : text
    }
}

/// The color a value stands for.
struct ColorSwatch: View {
    var color: ThemeColor
    var opacity = 1.0
    @ScaledMetric(relativeTo: .body) private var side = 13.0

    var body: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Color(PlatformColor(color, opacity: opacity)))
            .strokeBorder(.secondary, lineWidth: 0.5)
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}

extension RecognizedValue {
    var isLink: Bool { if case .link = self { true } else { false } }
}

extension ValueNotes {
    /// For the ones worth pointing out in words. Values that match the default only recede.
    var label: String? {
        if contains(.isDeprecated) { return String(localized: "Deprecated") }
        return contains(.isUnknown) ? String(localized: "Not in schema") : nil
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
