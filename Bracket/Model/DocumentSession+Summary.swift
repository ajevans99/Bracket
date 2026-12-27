import BracketCore
import Foundation

/// What can be done with a place in the summary.
extension DocumentSession {
    /// Shows the values in the tree that are the same as one of those in a place.
    func show(like node: JSONTree.Node, in place: Int, of model: SummaryModel) {
        show(ValueFilter(search: model.summary.filter(place, like: node), title: model.title(of: place, like: node)))
    }

    func show(_ kind: JSONKind, in place: Int, of model: SummaryModel) {
        show(ValueFilter(search: model.summary.filter(place, kind: kind), title: model.title(of: place, kind)))
    }

    /// Shows the objects that don't have a key.
    func show(lacking place: Int, of model: SummaryModel) {
        let name = model.summary.places[place].name ?? ""
        show(ValueFilter(search: model.summary.filter(lacking: place), title: String(localized: "No “\(name)”")))
    }

    func actions(for row: SummaryRows.Row, in model: SummaryModel) -> [ValueAction] {
        let summary = model.summary
        guard row.place < summary.places.count else { return [] }
        let place = summary.places[row.place]
        var actions = [ValueAction(title: String(localized: "Show First in Tree"), symbolName: "list.bullet.indent") { self.show(place.first) }]
        if !place.isAlwaysPresent {
            let missing = place.holders - place.present
            actions.append(
                ValueAction(title: String(localized: "Show \(missing.formatted()) Without It"), symbolName: "circle.dashed") {
                    self.show(lacking: row.place, of: model)
                })
        }
        actions.append(
            ValueAction(title: String(localized: "Copy Path"), symbolName: "point.topleft.down.to.point.bottomright.curvepath", startsGroup: true) {
                Platform.copy(summary.path(row.place))
            })
        return actions
    }
}
