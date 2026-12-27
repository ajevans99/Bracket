#if !os(macOS)
import SwiftUI
import UIKit

/// A list of rows that are all the same height, made only as they're scrolled to. It opens a
/// million rows as fast as ten, which SwiftUI's `List` doesn't.
struct RowList<Row: View>: UIViewRepresentable {
    var count: Int
    var rowHeight: CGFloat
    /// Changes when what the rows show changes.
    var version: AnyHashable
    var selection: Int?
    var change: RowChange?
    var scrollRequests = 0
    var isSelectable = true
    /// Whether one row can be selected.
    var canSelect: (Int) -> Bool = { _ in true }
    var onSelect: (Int) -> Void = { _ in }
    var onActivate: (Int) -> Void = { _ in }
    /// Opens (`true`) or closes a row, for the arrow keys.
    var onExpand: (Int, Bool) -> Void = { _, _ in }
    var onDelete: ((Int) -> Void)?
    var actions: (Int) -> [ValueAction] = { _ in [] }
    @Environment(\.barInsets) private var barInsets
    @ViewBuilder var row: (_ index: Int, _ isEmphasized: Bool) -> Row

    func makeCoordinator() -> Coordinator { Coordinator(list: self) }

    func makeUIView(context: Context) -> RowTableView {
        let table = RowTableView(frame: .zero, style: .plain)
        table.onKey = { [weak coordinator = context.coordinator] in coordinator?.pressed($0) }
        table.rowHeight = rowHeight
        table.estimatedRowHeight = 0
        table.separatorStyle = .none
        table.allowsSelection = isSelectable
        table.backgroundColor = .clear
        #if !os(visionOS)
        table.keyboardDismissMode = .onDrag
        #endif
        table.register(RowCell.self, forCellReuseIdentifier: "row")
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        context.coordinator.table = table
        return table
    }

    func updateUIView(_ table: RowTableView, context: Context) {
        table.setBarInsets(barInsets)
        context.coordinator.update(self)
    }

    final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
        var list: RowList
        weak var table: RowTableView?
        private var shownCount = 0
        private var shownVersion: AnyHashable?
        private var shownChange: UUID?
        private var shownScrollRequests = 0
        /// Only the latest request counts, because one row can't be kept in view while going to another.
        private var scrolling: Task<Void, Never>?

        init(list: RowList) { self.list = list }

        func update(_ list: RowList) {
            self.list = list
            guard let table else { return }
            if table.rowHeight != list.rowHeight { table.rowHeight = list.rowHeight }
            if let change = list.change, change.id != shownChange, list.count - shownCount == change.difference, table.window != nil {
                shownChange = change.id
                shownCount = list.count
                let top = topRow
                if change.rows.count < 300, change.rows.first ?? .max > top?.row ?? 0 {
                    let paths = change.rows.map { IndexPath(row: $0, section: 0) }
                    if change.isInsertion { table.insertRows(at: paths, with: .fade) } else { table.deleteRows(at: paths, with: .fade) }
                    reloadVisible()
                } else {
                    table.reloadData()
                    if let top { scroll(change.row(top.row), to: top.offset) }
                }
            } else if shownCount != list.count {
                shownCount = list.count
                shownChange = list.change?.id
                table.reloadData()
            } else if shownVersion != list.version {
                shownChange = list.change?.id
                reloadVisible()
            }
            shownVersion = list.version
            guard list.isSelectable else { return }
            let selected = table.indexPathForSelectedRow?.row
            if let selection = list.selection, selection < list.count {
                if selected != selection { table.selectRow(at: IndexPath(row: selection, section: 0), animated: false, scrollPosition: .none) }
            } else if let selected {
                table.deselectRow(at: IndexPath(row: selected, section: 0), animated: false)
            }
            if list.scrollRequests != shownScrollRequests {
                shownScrollRequests = list.scrollRequests
                scrolling?.cancel()
                if let selection = list.selection {
                    // The first time, the table has yet to get its size and its place under the bars.
                    scrolling = Task {
                        for _ in 0..<20 {
                            guard !Task.isCancelled, !self.scroll(to: selection) else { return }
                            try? await Task.sleep(for: .milliseconds(25))
                        }
                    }
                }
            }
        }

        /// The first row that isn't under the bar above, and how far down from there it starts.
        private var topRow: (row: Int, offset: CGFloat)? {
            guard let table else { return nil }
            let top = table.contentOffset.y + table.adjustedContentInset.top
            guard let path = table.indexPathForRow(at: CGPoint(x: table.bounds.midX, y: max(top, 0))) else { return nil }
            return (path.row, table.rectForRow(at: path).minY - top)
        }

        /// Puts a row back where it was in view, after rows above it came or went.
        private func scroll(_ row: Int, to offset: CGFloat) {
            guard let table, row < table.numberOfRows(inSection: 0) else { return }
            table.layoutIfNeeded()
            let inset = table.adjustedContentInset
            let highest = -inset.top
            let lowest = max(table.contentSize.height + inset.bottom - table.bounds.height, highest)
            table.contentOffset.y = min(max(table.rectForRow(at: IndexPath(row: row, section: 0)).minY - offset - inset.top, highest), lowest)
        }

        /// Shows what's new in the rows in view, and in those made ready beyond them.
        private func reloadVisible() {
            guard let table, let visible = table.indexPathsForVisibleRows, let first = visible.first, let last = visible.last else { return }
            let rows = max(first.row - 20, 0)..<min(last.row + 20, list.count)
            table.reconfigureRows(at: rows.map { IndexPath(row: $0, section: 0) })
        }

        /// Returns whether the row was already in view, or can't be.
        private func scroll(to row: Int) -> Bool {
            guard let table, row < table.numberOfRows(inSection: 0), !table.isTracking else { return true }
            guard table.window != nil, table.bounds.height > 0 else { return false }
            let path = IndexPath(row: row, section: 0)
            let visible = table.bounds.inset(by: table.adjustedContentInset)
            guard !visible.contains(table.rectForRow(at: path)) else { return true }
            table.scrollToRow(at: path, at: .middle, animated: false)
            return false
        }

        private func configure(_ cell: UITableViewCell, _ row: Int) {
            cell.contentConfiguration = UIHostingConfiguration { list.row(row, false) }.margins(.vertical, 0).margins(.horizontal, 12)
        }

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { list.count }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
            cell.configurationUpdateHandler = { cell, state in
                var background = UIBackgroundConfiguration.clear()
                #if os(visionOS)
                background.backgroundColor = state.isSelected ? UIColor.white.withAlphaComponent(0.2) : .clear
                #else
                background.backgroundColor = state.isSelected ? cell.tintColor.withAlphaComponent(0.18) : state.isHighlighted ? .quaternarySystemFill : .clear
                #endif
                background.cornerRadius = 8
                background.backgroundInsets = NSDirectionalEdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6)
                cell.backgroundConfiguration = background
            }
            if indexPath.row < list.count { configure(cell, indexPath.row) }
            return cell
        }

        func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
            indexPath.row < list.count && list.canSelect(indexPath.row) ? indexPath : nil
        }

        func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) { list.onSelect(indexPath.row) }

        func tableView(_ tableView: UITableView, performPrimaryActionForRowAt indexPath: IndexPath) {
            // For a row that can't be selected, the path is empty, and asking for its row would crash.
            guard indexPath.count == 2, list.canSelect(indexPath.row) else { return }
            list.onActivate(indexPath.row)
        }

        func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
            let actions = list.actions(indexPath.row)
            guard !actions.isEmpty else { return nil }
            return UIContextMenuConfiguration(actionProvider: { _ in
                var groups: [[UIAction]] = [[]]
                for action in actions {
                    if action.startsGroup, groups[groups.count - 1].isEmpty == false { groups.append([]) }
                    groups[groups.count - 1].append(
                        UIAction(title: action.title, image: UIImage(systemName: action.symbolName), attributes: action.isDestructive ? .destructive : []) {
                            _ in
                            action.perform()
                        })
                }
                return UIMenu(children: groups.map { UIMenu(options: .displayInline, children: $0) })
            })
        }

        fileprivate func pressed(_ key: RowTableView.Key) {
            guard let table else { return }
            let current = table.indexPathForSelectedRow?.row
            switch key {
            case .up: move(from: current ?? 1, by: -1)
            case .down: move(from: current ?? -1, by: 1)
            case .left: if let current { list.onExpand(current, false) }
            case .right: if let current { list.onExpand(current, true) }
            case .activate: if let current { list.onActivate(current) }
            case .delete: if let current { list.onDelete?(current) }
            }
        }

        private func move(from start: Int, by step: Int) {
            var row = start + step
            while (0..<list.count).contains(row), !list.canSelect(row) { row += step }
            guard let table, (0..<list.count).contains(row) else { return }
            table.selectRow(at: IndexPath(row: row, section: 0), animated: false, scrollPosition: .none)
            table.scrollToRow(at: IndexPath(row: row, section: 0), at: .none, animated: false)
            list.onSelect(row)
        }
    }
}

/// A row that goes under the bars without making room for them. Otherwise what's in it is squeezed into
/// the part that isn't covered.
private final class RowCell: UITableViewCell {
    override var safeAreaInsets: UIEdgeInsets { .zero }

    /// The background has the tint in it, which changes while a sheet covers the list.
    override func tintColorDidChange() {
        super.tintColorDidChange()
        setNeedsUpdateConfiguration()
    }
}

final class RowTableView: UITableView {
    enum Key { case up, down, left, right, activate, delete }
    var onKey: ((Key) -> Void)?

    override var canBecomeFirstResponder: Bool { true }
    /// The bars are taken care of by ``UIKit/UIScrollView/setBarInsets(_:)``.
    override var safeAreaInsets: UIEdgeInsets { .zero }

    override var keyCommands: [UIKeyCommand]? {
        let inputs = [
            UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow, UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow, "\r", UIKeyCommand.inputDelete,
        ]
        return inputs.map {
            let command = UIKeyCommand(input: $0, modifierFlags: [], action: #selector(pressed))
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }

    @objc private func pressed(_ command: UIKeyCommand) {
        let key: Key? =
            switch command.input {
            case UIKeyCommand.inputUpArrow?: .up
            case UIKeyCommand.inputDownArrow?: .down
            case UIKeyCommand.inputLeftArrow?: .left
            case UIKeyCommand.inputRightArrow?: .right
            case "\r"?: .activate
            case UIKeyCommand.inputDelete?: .delete
            default: nil
            }
        if let key { onKey?(key) }
    }
}
#endif
