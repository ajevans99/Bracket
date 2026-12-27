import BracketCore
import Foundation
import SwiftUI

/// A place in the summary in full: how often it's there, what its values are, and what the schema says.
struct PlaceInspector: View {
    var session: DocumentSession
    var model: SummaryModel
    /// The summary that `row` is from.
    var summary: DocumentSummary
    var row: SummaryRows.Row
    var isSheet: Bool

    private var place: DocumentSummary.Place { summary.places[row.place] }
    /// Where its plain values are: for an array that shares its row, its items.
    private var valuesPlace: Int { row.members ?? row.place }
    private var values: DocumentSummary.Values? { summary.places[valuesPlace].values }

    /// `nil` for the top level.
    static func title(_ summary: DocumentSummary, _ row: SummaryRows.Row) -> String? {
        let place = summary.places[row.place]
        return place.name ?? (place.step == nil ? nil : place.step == .item ? String(localized: "Each Item") : String(localized: "Each Key"))
    }

    var body: some View {
        Form {
            Section {
                if !isSheet {
                    Label {
                        Text(Self.title(summary, row) ?? session.fileName)
                            .font(.headline)
                            .lineLimit(2)
                            .textSelection(.enabled)
                    } icon: {
                        Image(systemName: place.kinds.first?.kind.symbolName ?? "curlybraces")
                            .foregroundStyle(.secondary)
                    }
                }
                if place.count > 1 || !place.isAlwaysPresent { presence }
                kinds
                if let lengths = place.lengths, lengths.lowerBound < lengths.upperBound {
                    LabeledContent(place.isTable ? "Keys" : "Items", value: "\(lengths.lowerBound.formatted()) to \(lengths.upperBound.formatted())")
                }
                if let values, !values.isConstant {
                    LabeledContent("Different values", value: values.isDistinctCapped ? "\(values.distinct.formatted())+" : values.distinct.formatted())
                }
            }
            if let oddity = model.oddity(in: row) { unusual(oddity) }
            if let spread = values?.spread { SpreadSection(tree: summary.tree, spread: spread) { node in leave { session.show(node) } } }
            if let values, values.common[0].count > 1 || values.distinct <= values.common.count { common(values) }
            schema
            if place.step != nil {
                Section("Location") { CopyRow(title: String(localized: "Path"), text: summary.path(row.place)) }
            }
        }
        .formStyle(.grouped)
    }

    /// Goes to the tree, which a sheet would cover.
    private func leave(_ show: () -> Void) {
        show()
        if isSheet { session.showsInspector = false }
    }

    @ViewBuilder private var presence: some View {
        if place.isAlwaysPresent {
            LabeledContent("Appears", value: place.isMembersOrTop ? place.count.formatted() : String(localized: "Always, \(place.count.formatted()) times"))
        } else {
            LabeledContent("Appears") {
                Text(
                    "\(place.present.formatted()) of \(place.holders.formatted()) (\((Double(place.present) / Double(place.holders)).formatted(.percent.precision(.fractionLength(0...1)))))"
                )
            }
            Button("Show \((place.holders - place.present).formatted()) Without It") { leave { session.show(lacking: row.place, of: model) } }
                .linkButtonStyle()
        }
    }

    @ViewBuilder private var kinds: some View {
        let described = summary.places[valuesPlace]
        if described.kinds.count == 1, let only = described.kinds.first {
            LabeledContent(row.members == nil ? "Type" : "Item type", value: only.kind.title)
        } else {
            ForEach(described.kinds, id: \.kind) { kind in
                LabeledContent(kind.kind.title) {
                    CountButton(count: kind.count) { leave { session.show(kind.kind, in: valuesPlace, of: model) } }
                }
            }
        }
    }

    private func unusual(_ oddity: DocumentSummary.Oddity) -> some View {
        Section("Unusual") {
            Label {
                Text(verbatim: summary.message(oddity))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } icon: {
                Image(systemName: DocumentSummary.Oddity.symbolName)
                    .foregroundStyle(.tint)
            }
            Button(oddity.count == 1 ? "Show It in Tree" : "Show \(oddity.count.formatted()) in Tree") { leave { session.show(oddity) } }
                .linkButtonStyle()
        }
    }

    private func common(_ values: DocumentSummary.Values) -> some View {
        Section(values.distinct <= values.common.count ? "Values" : "Most Common") {
            ForEach(values.common, id: \.node) { value in
                LabeledContent {
                    CountButton(count: value.count) { leave { session.show(like: value.node, in: valuesPlace, of: model) } }
                } label: {
                    Text(verbatim: ValuesText.text(value.node, in: summary.tree, limit: 200))
                        .foregroundStyle(JSONPalette.color(JSONPalette.part(for: summary.tree.kind(value.node))))
                        .lineLimit(2)
                }
            }
        }
    }

    /// What the schema says about the first value there, which goes for the others unless it has choices.
    @ViewBuilder private var schema: some View {
        if let (schema, applying) = session.schemas(for: place.first), let rule = schema.described(applying).first {
            RuleSections(schema: schema, node: rule, others: applying.certain, matches: applying.matches, heading: String(localized: "Schema")) {
                session.showRule(at: rule)
            }
        }
    }
}

extension DocumentSummary.Place {
    fileprivate var isMembersOrTop: Bool { step == nil || isMembers }
}

/// How the values are spread out, with a way to the lowest and highest.
private struct SpreadSection: View {
    var tree: JSONTree
    var spread: DocumentSummary.Spread
    var show: (JSONTree.Node) -> Void

    var body: some View {
        Section("Spread") {
            Histogram(bars: spread.bars, color: JSONPalette.color(spread.isDate ? .string : .number))
                .frame(height: 64)
                .padding(.vertical, 4)
            end(spread.isDate ? "Earliest" : "Lowest", spread.lowNode)
            LabeledContent("Middle", value: text(spread.median))
            end(spread.isDate ? "Latest" : "Highest", spread.highNode)
        }
    }

    private func end(_ title: LocalizedStringKey, _ node: JSONTree.Node) -> some View {
        LabeledContent(title) {
            Button(spread.isDate ? text(node == spread.lowNode ? spread.low : spread.high) : tree.text(node)) { show(node) }
                .linkButtonStyle()
                .help("Show it in the tree")
        }
    }

    private func text(_ value: Double) -> String {
        spread.isDate
            ? Date(timeIntervalSince1970: value).formatted(date: .abbreviated, time: .shortened)
            : value.formatted(.number.precision(.significantDigits(1...6)))
    }
}

/// How many there are, and a way to see them.
private struct CountButton: View {
    var count: Int
    var show: () -> Void

    var body: some View {
        Button(count.formatted(), action: show)
            .linkButtonStyle()
            .monospacedDigit()
            .help(count == 1 ? "Show it in the tree" : "Show these in the tree")
    }
}
