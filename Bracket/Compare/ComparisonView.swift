import BracketCore
import SwiftUI

#if os(macOS)
enum ComparisonWindow {
    static let id = "compare"
}

struct ComparisonView: View {
    var id: UUID?
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        if let id, let model = ComparisonModel.model(for: id) {
            ComparisonContent(model: model)
                .onAppear { model.start() }
                .onDisappear { model.close() }
                .frame(minWidth: 640, minHeight: 380)
        } else {
            // Comparisons aren't restored; one SwiftUI brings back anyway has nothing to show.
            Color.clear.onAppear { dismissWindow() }
        }
    }
}
#else
/// Compare With…: the comparison in a sheet over the document it starts from.
struct ComparisonSheet: View {
    var model: ComparisonModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ComparisonContent(model: model) { dismiss() }
            .onAppear { model.start() }
            .onDisappear { model.close() }
    }
}
#endif

private struct ComparisonContent: View {
    @Bindable var model: ComparisonModel
    /// Closes the sheet the comparison is in. On the Mac it's in a window instead.
    var done: (() -> Void)?
    @State private var kinds: Set<JSONComparison.Kind> = [.added, .removed, .changed]

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 240, ideal: 320, max: 480)
                #if !os(macOS)
            // Without the role, the bar takes on the document's leading title and Back button.
            .navigationTitle("Comparison")
            .windowSubtitle("\(model.beforeName) → \(model.afterName)")
            .toolbarTitleDisplayMode(.inline)
            .toolbarRole(.navigationStack)
            .navigationBarBackButtonHidden()
            .toolbar { toolbarContent }
                #endif
        } detail: {
            detail
        }
        #if os(macOS)
        .navigationTitle("\(model.beforeName) → \(model.afterName)")
        .windowSubtitle(subtitle)
        .toolbar { toolbarContent }
        #endif
    }

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        if let done {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close", systemImage: "xmark", action: done)
            }
        }
        ToolbarItem {
            Menu("Show", systemImage: "line.3.horizontal.decrease") {
                kindToggle("Changed", .changed, model.comparison?.changed)
                kindToggle("Added", .added, model.comparison?.added)
                kindToggle("Removed", .removed, model.comparison?.removed)
            }
            .help("Choose which differences to list")
            .disabled(model.comparison?.isIdentical ?? true)
        }
    }

    private func kindToggle(_ title: LocalizedStringKey, _ kind: JSONComparison.Kind, _ count: Int?) -> some View {
        Toggle(
            isOn: Binding {
                kinds.contains(kind)
            } set: {
                if $0 { kinds.insert(kind) } else { kinds.remove(kind) }
            }
        ) {
            Text(title)
            if let count { Text(count.formatted()) }
        }
    }

    private var subtitle: String {
        guard let comparison = model.comparison else { return "" }
        return comparison.isIdentical ? String(localized: "No differences") : ComparisonSummary.text(comparison)
    }

    @ViewBuilder private var sidebar: some View {
        List(selection: $model.selection) {
            if let comparison = model.comparison, !comparison.isIdentical {
                Section {
                    ForEach(comparison.changes.filter { kinds.contains($0.kind) }) { change in
                        ChangeRow(comparison: comparison, change: change)
                            .tag(change.id)
                    }
                } footer: {
                    let total = comparison.added + comparison.removed + comparison.changed
                    if total > comparison.changes.count {
                        Text("Showing the first \(comparison.changes.count.formatted()) of \(total.formatted()) differences.")
                    }
                }
            }
        }
        .overlay {
            switch model.state {
            case .comparing: ProgressView()
            case .failed(let message):
                ContentUnavailableView("Couldn’t Compare", systemImage: "exclamationmark.triangle", description: Text(message))
            case .ready(let comparison) where comparison.isIdentical:
                ContentUnavailableView(
                    "No Differences", systemImage: "checkmark.circle",
                    description: Text("Both files have the same values. The order of keys, spacing, and how numbers are written don’t count."))
            case .ready: EmptyView()
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let comparison = model.comparison {
            if let change = comparison.changes.first(where: { $0.id == model.selection }) {
                ChangeDetail(comparison: comparison, change: change, beforeName: model.beforeName, afterName: model.afterName)
            } else if !comparison.isIdentical {
                ContentUnavailableView("Nothing Selected", systemImage: "arrow.left.arrow.right", description: Text("Select a difference to see both sides."))
            }
        }
    }
}

enum ComparisonSummary {
    /// Such as “2 changed, 1 added”.
    static func text(_ comparison: JSONComparison) -> String {
        [
            comparison.changed > 0 ? String(localized: "\(comparison.changed.formatted()) changed") : nil,
            comparison.added > 0 ? String(localized: "\(comparison.added.formatted()) added") : nil,
            comparison.removed > 0 ? String(localized: "\(comparison.removed.formatted()) removed") : nil,
        ].compactMap(\.self).joined(separator: ", ")
    }
}

private struct ChangeRow: View {
    var comparison: JSONComparison
    var change: JSONComparison.Change

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: change.path.isRoot ? String(localized: "Top level") : change.path.expression)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .truncationMode(.head)
                HStack(spacing: 5) {
                    if let before = change.before { value(comparison.before, before) }
                    if change.kind == .changed { Image(systemName: "arrow.right").imageScale(.small).foregroundStyle(.tertiary) }
                    if let after = change.after { value(comparison.after, after) }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        } icon: {
            ChangeSymbol(kind: change.kind)
        }
        .padding(.vertical, 1)
        .accessibilityElement(children: .combine)
    }

    private func value(_ tree: JSONTree, _ node: JSONTree.Node) -> some View {
        let kind = tree.kind(node)
        let text = kind.isContainer ? TreeCount.text(tree.childCount(node), kind) : tree.source.prefix(of: tree.range(node), limit: 80).text
        return Text(verbatim: text).lineLimit(1)
    }
}

private struct ChangeSymbol: View {
    var kind: JSONComparison.Kind

    var body: some View {
        switch kind {
        case .added: Image(systemName: "plus.circle.fill").foregroundStyle(.green).accessibilityLabel("Added")
        case .removed: Image(systemName: "minus.circle.fill").foregroundStyle(.red).accessibilityLabel("Removed")
        case .changed: Image(systemName: "pencil.circle.fill").foregroundStyle(.orange).accessibilityLabel("Changed")
        }
    }
}

/// Both sides of a difference in full.
private struct ChangeDetail: View {
    var comparison: JSONComparison
    var change: JSONComparison.Change
    var beforeName: String
    var afterName: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: change.path.isRoot ? String(localized: "Top level") : change.path.expression)
                        .font(.title2.bold())
                        .textSelection(.enabled)
                    Text(description)
                        .foregroundStyle(.secondary)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) { sides }
                        .frame(minWidth: 560)
                    VStack(alignment: .leading, spacing: 12) { sides }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        #if !os(macOS)
        .toolbarRole(.navigationStack)
        .toolbarTitleDisplayMode(.inline)
        #endif
    }

    private var description: String {
        switch change.kind {
        case .added: String(localized: "Only in \(afterName)")
        case .removed: String(localized: "Only in \(beforeName)")
        case .changed: String(localized: "Different in \(afterName)")
        }
    }

    @ViewBuilder private var sides: some View {
        if let node = change.before { side(beforeName, comparison.before, node, tint: .red) }
        if let node = change.after { side(afterName, comparison.after, node, tint: .green) }
    }

    private func side(_ name: String, _ tree: JSONTree, _ node: JSONTree.Node, tint: Color) -> some View {
        let isLarge = tree.range(node).count > 20_000
        let text =
            isLarge ? tree.source.prefix(of: tree.range(node), limit: 20_000).text + "…" : JSONFormatter(style: .pretty(.twoSpaces)).string(tree, node: node)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text("Line \(tree.source.position(ofByte: tree.range(node).lowerBound).line)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            CodeText(text)
                .padding(10)
                .background(tint.opacity(0.1), in: .rect(cornerRadius: 8))
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
