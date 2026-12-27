import BracketCore
import Foundation
import UniformTypeIdentifiers

/// Something to do with a value, for the tree's menus on every platform.
struct ValueAction {
    var title: String
    var symbolName: String
    var isDestructive = false
    /// Whether a divider comes before it.
    var startsGroup = false
    var perform: () -> Void
}

extension DocumentSession {
    enum Copied {
        case value, key, path, pointer
    }

    func copy(_ what: Copied, of node: JSONTree.Node? = nil) {
        // There, a path is to all the values in a place.
        if what == .path, node == nil, subject == .document, mode == .summary, let summary = currentSummary, let place = summary.selection {
            Platform.copy(summary.summary.path(place))
            return
        }
        guard let tree, let node = node ?? selection, node < tree.count else {
            Platform.beep()
            return
        }
        switch what {
        case .value:
            // Text without its quotes is what's wanted elsewhere; anything else is JSON.
            if let string = tree.string(node) {
                Platform.copy(string)
            } else if tree.kind(node).isContainer, tree.range(node).count < 5_000_000 {
                Platform.copy(JSONFormatter(style: .pretty(Preferences.indent)).string(tree, node: node), as: .json)
            } else {
                Platform.copy(tree.text(node), as: .json)
            }
        case .key: Platform.copy(tree.key(node) ?? "")
        case .path: Platform.copy(tree.path(node).expression)
        case .pointer: Platform.copy(tree.path(node).pointer)
        }
    }

    /// Takes `json` as a value typed by someone: JSON as it is, and anything else as text.
    func setValue(_ json: String, of node: JSONTree.Node) {
        guard let tree else { return }
        apply(tree.replacingValue(node, with: json), name: String(localized: "Change Value"))
    }

    func rename(_ node: JSONTree.Node, to key: String) {
        guard let tree, let parent = tree.parent(node), key != tree.key(node) else { return }
        if tree.child(parent, key: key) != nil {
            notify(String(localized: "“\(key)” is already a key here."))
            return
        }
        apply(tree.renamingKey(node, to: key), name: String(localized: "Rename Key"))
    }

    func remove(_ node: JSONTree.Node) {
        guard let tree else { return }
        apply(tree.removing(node), name: String(localized: "Delete"))
    }

    func duplicate(_ node: JSONTree.Node) {
        guard let tree else { return }
        apply(tree.duplicating(node), name: String(localized: "Duplicate"))
    }

    /// Adds a value to a container, and opens it.
    func add(_ json: String, to container: JSONTree.Node) {
        guard let tree else { return }
        let key = tree.kind(container) == .object ? tree.unusedKey(like: String(localized: "key"), in: container) : nil
        if let row = rows?.row(of: container), rows?.isExpanded(container) == false, tree.childCount(container) > 0 { toggle(row: row) }
        apply(
            tree.appending(json, key: key, to: container, indent: Preferences.indent),
            name: key == nil ? String(localized: "Add Item") : String(localized: "Add Key"))
    }

    func actions(for node: JSONTree.Node) -> [ValueAction] {
        guard let tree, node < tree.count else { return [] }
        let kind = tree.kind(node)
        var actions = [ValueAction(title: String(localized: "Copy Value"), symbolName: "doc.on.doc") { self.copy(.value, of: node) }]
        if Platform.opensLinks, case .link(let url)? = tree.recognized(node) {
            actions.insert(ValueAction(title: String(localized: "Open Link"), symbolName: "safari") { Platform.open(url) }, at: 0)
        }
        if tree.keyRange(node) != nil {
            actions.append(ValueAction(title: String(localized: "Copy Key"), symbolName: "key") { self.copy(.key, of: node) })
        }
        if node != JSONTree.root {
            actions.append(
                ValueAction(title: String(localized: "Copy Path"), symbolName: "point.topleft.down.to.point.bottomright.curvepath") {
                    self.copy(.path, of: node)
                })
            actions.append(ValueAction(title: String(localized: "Copy JSON Pointer"), symbolName: "arrow.turn.down.right") { self.copy(.pointer, of: node) })
        }
        if kind.isContainer {
            actions.append(
                ValueAction(title: String(localized: "Expand All"), symbolName: "arrow.up.and.line.horizontal.and.arrow.down", startsGroup: true) {
                    self.expandAll(node)
                })
            actions.append(
                ValueAction(title: String(localized: "Collapse All"), symbolName: "arrow.down.and.line.horizontal.and.arrow.up") { self.collapseAll(node) })
        }
        guard canEditTree else { return actions }
        var startsGroup = true
        if kind.isContainer {
            let title = kind == .object ? String(localized: "Add Key") : String(localized: "Add Item")
            actions.append(ValueAction(title: title, symbolName: "plus", startsGroup: true) { self.add("null", to: node) })
            startsGroup = false
        }
        if node != JSONTree.root {
            actions.append(
                ValueAction(title: String(localized: "Duplicate"), symbolName: "plus.square.on.square", startsGroup: startsGroup) { self.duplicate(node) })
            actions.append(ValueAction(title: String(localized: "Delete"), symbolName: "trash", isDestructive: true) { self.remove(node) })
        }
        return actions
    }
}
