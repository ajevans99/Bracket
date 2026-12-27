#if os(macOS)
import AppKit
import SwiftUI

/// A list of rows that are all the same height, made only as they're scrolled to. It opens a
/// million rows as fast as ten, which SwiftUI's `List` doesn't.
struct RowList<Row: View>: NSViewRepresentable {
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
    @ViewBuilder var row: (_ index: Int, _ isEmphasized: Bool) -> Row

    func makeCoordinator() -> Coordinator { Coordinator(list: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = RowTableView()
        table.coordinator = context.coordinator.keys
        table.style = .inset
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = rowHeight
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.usesAutomaticRowHeights = false
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.selectionHighlightStyle = isSelectable ? .regular : .none
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: .init("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.doubleClicked)
        table.menu = NSMenu()
        table.menu?.delegate = context.coordinator
        context.coordinator.table = table
        let scrollView = NSScrollView()
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        // The background is the window's (``ContentBackground``).
        scrollView.drawsBackground = false
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) { context.coordinator.update(self) }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        var list: RowList
        weak var table: RowTableView?
        let keys = RowKeys()
        private var shownCount = 0
        private var shownVersion: AnyHashable?
        private var shownChange: UUID?
        private var shownScrollRequests = 0
        /// Only the latest request counts, because one row can't be kept in view while going to another.
        private var scrolling: Task<Void, Never>?
        private var isUpdating = false

        init(list: RowList) {
            self.list = list
            super.init()
            keys.onKey = { [weak self] key in self?.pressed(key) ?? false }
        }

        func update(_ list: RowList) {
            self.list = list
            guard let table else { return }
            isUpdating = true
            defer { isUpdating = false }
            if table.rowHeight != list.rowHeight { table.rowHeight = list.rowHeight }
            if let change = list.change, change.id != shownChange, list.count - shownCount == change.difference {
                shownChange = change.id
                shownCount = list.count
                let top = topRow
                if change.rows.count < 300, change.rows.first ?? .max > top?.row ?? 0 {
                    if change.isInsertion {
                        table.insertRows(at: change.rows, withAnimation: [.effectFade, .slideDown])
                    } else {
                        table.removeRows(at: change.rows, withAnimation: [.effectFade, .slideUp])
                    }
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
            let selected = table.selectedRow
            if let selection = list.selection, selection < list.count, list.isSelectable {
                if selected != selection { table.selectRowIndexes([selection], byExtendingSelection: false) }
            } else if selected >= 0 {
                table.deselectAll(nil)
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

        /// Returns whether the row was already in view, or can't be.
        private func scroll(to row: Int) -> Bool {
            guard let table, row < table.numberOfRows, let clip = table.enclosingScrollView?.contentView else { return true }
            guard table.window != nil, clip.bounds.height > 0 else { return false }
            let frame = table.rect(ofRow: row)
            guard !clip.documentVisibleRect.insetBy(dx: 0, dy: table.rowHeight).contains(NSPoint(x: clip.documentVisibleRect.midX, y: frame.midY)) else {
                return true
            }
            // In the middle, with some of what's around it.
            let y = min(
                max(frame.midY - clip.bounds.height / 2, -clip.contentInsets.top), max(table.frame.height - clip.bounds.height, -clip.contentInsets.top))
            // At either end, that's as near as it gets.
            guard abs(y - clip.bounds.minY) > 1 else { return true }
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
            table.enclosingScrollView?.reflectScrolledClipView(clip)
            return false
        }

        /// The first row that isn't under the bar above, and how far down from there it starts.
        private var topRow: (row: Int, offset: CGFloat)? {
            guard let table, let clip = table.enclosingScrollView?.contentView else { return nil }
            let top = clip.bounds.minY + clip.contentInsets.top
            let row = table.row(at: NSPoint(x: clip.bounds.midX, y: max(top, 0)))
            return row >= 0 ? (row, table.rect(ofRow: row).minY - top) : nil
        }

        /// Puts a row back where it was in view, after rows above it came or went.
        private func scroll(_ row: Int, to offset: CGFloat) {
            guard let table, row < table.numberOfRows, let clip = table.enclosingScrollView?.contentView else { return }
            let inset = clip.contentInsets
            let highest = -inset.top
            let lowest = max(table.rect(ofRow: table.numberOfRows - 1).maxY + inset.bottom - clip.bounds.height, highest)
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(max(table.rect(ofRow: row).minY - offset - inset.top, highest), lowest)))
            table.enclosingScrollView?.reflectScrolledClipView(clip)
        }

        private func reloadVisible() {
            table?.enumerateAvailableRowViews { rowView, row in
                guard row >= 0, row < self.list.count, let cell = rowView.view(atColumn: 0) as? HostingCell<Row> else { return }
                cell.show(self.list.row(row, rowView.isSelected && rowView.isEmphasized))
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { list.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row < list.count else { return nil }
            let identifier = NSUserInterfaceItemIdentifier("cell")
            let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? HostingCell<Row> ?? HostingCell<Row>()
            cell.identifier = identifier
            cell.show(list.row(row, false))
            return cell
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let view = EmphasisRowView()
            view.onEmphasis = { [weak self, weak view] in
                guard let self, let view, let table, let cell = view.numberOfColumns > 0 ? view.view(atColumn: 0) as? HostingCell<Row> : nil else { return }
                let row = table.row(for: view)
                guard row >= 0, row < list.count else { return }
                cell.show(list.row(row, view.isSelected && view.isEmphasized))
            }
            return view
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { list.isSelectable && row < list.count && list.canSelect(row) }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isUpdating, let row = table?.selectedRow, row >= 0 else { return }
            list.onSelect(row)
        }

        @objc func doubleClicked() {
            guard let row = table?.clickedRow, row >= 0 else { return }
            list.onActivate(row)
        }

        private func pressed(_ key: RowKeys.Key) -> Bool {
            guard let row = table?.selectedRow, row >= 0 else { return false }
            switch key {
            case .left: list.onExpand(row, false)
            case .right: list.onExpand(row, true)
            case .activate: list.onActivate(row)
            case .delete:
                guard let onDelete = list.onDelete else { return false }
                onDelete(row)
            }
            return true
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            // Opened from the keyboard or VoiceOver, the menu is for the selected row.
            guard let table, let row = [table.clickedRow, table.selectedRow].first(where: { $0 >= 0 }) else { return }
            for action in list.actions(row) {
                if action.startsGroup, menu.numberOfItems > 0 { menu.addItem(.separator()) }
                let target = ActionTarget(action.perform)
                let item = NSMenuItem(title: action.title, action: #selector(ActionTarget.chosen), keyEquivalent: "")
                item.target = target
                item.representedObject = target
                item.image = NSImage(systemSymbolName: action.symbolName, accessibilityDescription: nil)
                menu.addItem(item)
            }
        }
    }
}

/// Performs a menu item's action. The item keeps it as its represented object.
private final class ActionTarget: NSObject {
    private let perform: () -> Void

    init(_ perform: @escaping () -> Void) { self.perform = perform }

    @objc func chosen() { perform() }
}

/// Keys a row list handles itself.
final class RowKeys {
    enum Key { case left, right, activate, delete }
    var onKey: ((Key) -> Bool)?
}

final class RowTableView: NSTableView {
    var coordinator: RowKeys?

    override func keyDown(with event: NSEvent) {
        let key: RowKeys.Key? =
            switch event.specialKey {
            case .leftArrow?: .left
            case .rightArrow?: .right
            case .carriageReturn?, .enter?: .activate
            case .delete?, .deleteForward?, .backspace?: .delete
            default: nil
            }
        if let key, event.modifierFlags.isDisjoint(with: [.command, .option, .control]), coordinator?.onKey?(key) == true { return }
        super.keyDown(with: event)
    }

    /// The search field hands the keyboard to the rows with Return or the down arrow.
    override var acceptsFirstResponder: Bool { true }
}

private final class EmphasisRowView: NSTableRowView {
    var onEmphasis: (() -> Void)?
    override var isSelected: Bool { didSet { if isSelected != oldValue { onEmphasis?() } } }
    override var isEmphasized: Bool { didSet { if isEmphasized != oldValue { onEmphasis?() } } }
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if isSelected { onEmphasis?() }
    }
}

private final class HostingCell<Content: View>: NSTableCellView {
    private var host: NSHostingView<Content>?

    func show(_ content: Content) {
        if let host {
            host.rootView = content
            return
        }
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        self.host = host
    }
}
#endif
