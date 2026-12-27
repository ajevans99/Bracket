import BracketCore
import Foundation
import SwiftUI

/// The document with the items of each array laid on top of each other: one row for each place, and what
/// the values there are like together.
struct SummaryView: View {
    var session: DocumentSession
    var isCompact: Bool
    @ScaledMetric(relativeTo: .body) private var rowHeight = Self.rowHeight
    /// With room for the name above the values.
    @ScaledMetric(relativeTo: .body) private var tallRowHeight = 58.0

    #if os(macOS)
    private static let rowHeight: CGFloat = 26
    #elseif os(visionOS)
    private static let rowHeight: CGFloat = 52
    #else
    private static let rowHeight: CGFloat = 40
    #endif

    private struct Version: Hashable {
        var summary: Int
        var count: Int
        var appearance: Int
        var isCompact: Bool
    }

    var body: some View {
        if session.tree != nil, let model = session.summary {
            let rows = model.rows
            UnderBars {
                RowList(
                    count: rows.count, rowHeight: isCompact ? tallRowHeight : rowHeight,
                    version: AnyHashable(
                        Version(summary: model.version, count: rows.count, appearance: Appearance.shared.version, isCompact: isCompact)),
                    selection: model.selection.flatMap { rows.index(of: $0) }, change: model.change, scrollRequests: model.scrollRequests,
                    onSelect: { session.select(place: rows[$0].place) },
                    onActivate: { rowActivated(model, $0) },
                    onExpand: { arrowPressed(model, $0, opens: $1) },
                    actions: { session.actions(for: rows[$0], in: model) }
                ) { index, isEmphasized in
                    let row = rows[index]
                    SummaryRow(
                        rows: rows, row: row, oddity: model.oddity(in: row), hasOddityInside: model.hidesOddity(in: row), isEmphasized: isEmphasized,
                        isCompact: isCompact
                    ) { model.toggle(index) }
                }
            }
        } else {
            TreeUnavailable(session: session, description: Text("Type or paste JSON as text to see its summary."))
        }
    }

    private func rowActivated(_ model: SummaryModel, _ index: Int) {
        guard index < model.rows.count else { return }
        if model.rows.isExpandable(model.rows[index]) {
            model.toggle(index)
        } else {
            #if os(macOS)
            session.showsInspector = true
            #endif
        }
    }

    /// The arrow keys open and close a place, or move between it and what's in it.
    private func arrowPressed(_ model: SummaryModel, _ index: Int, opens: Bool) {
        guard index < model.rows.count else { return }
        let row = model.rows[index]
        if model.rows.isExpandable(row), model.rows.isExpanded(row) != opens {
            model.toggle(index)
        } else if opens, model.rows.isExpandable(row), index + 1 < model.rows.count {
            session.select(place: model.rows[index + 1].place)
        } else if !opens, let parent = model.rows.rows[..<index].last(where: { $0.depth < row.depth }) {
            session.select(place: parent.place)
        }
    }
}

/// A key, what its values are like, and how often it's there.
private struct SummaryRow: View {
    /// As they were when this was made. Asking the model could find a newer summary, without this row's place.
    var rows: SummaryRows
    var row: SummaryRows.Row
    var oddity: DocumentSummary.Oddity?
    /// Whether there's something unusual to open it for.
    var hasOddityInside: Bool
    var isEmphasized: Bool
    var isCompact: Bool
    var toggle: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    private static let indent: CGFloat = 16
    /// Where its chevron is. The deepest line up, to leave room for their names.
    private var leading: CGFloat { CGFloat(min(row.depth, 14)) * Self.indent }

    private var summary: DocumentSummary { rows.summary }
    private var place: DocumentSummary.Place { summary.places[row.place] }

    var body: some View {
        SummaryColumns(isCompact: isCompact && !isOneLine, inset: leading + 22) {
            name
            // What's often missing is faint, as it would be in a photo of all of them.
            if !isOneLine {
                ValuesText(summary: summary, row: row, isEmphasized: isEmphasized)
                    .opacity(opacity)
            }
            presence
        }
        .lineLimit(1)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
        .accessibilityAddTraits(isExpandable ? .isButton : [])
        .accessibilityValue(isExpandable ? (isExpanded ? Text("Expanded") : Text("Collapsed")) : Text(verbatim: ""))
        .accessibilityAction(named: isExpanded ? "Collapse" : "Expand", toggle)
    }

    private var isExpandable: Bool { rows.isExpandable(row) }
    private var isExpanded: Bool { rows.isExpanded(row) }
    /// The top has no name to put above what's there.
    private var isOneLine: Bool { isCompact && place.step == nil }

    /// The part of the items that have this, counting what it's in.
    private var opacity: Double {
        guard contrast != .increased, !isEmphasized else { return 1 }
        var share = 1.0
        var current: Int? = row.place
        while let index = current {
            let place = summary.places[index]
            if place.holders > 0 { share *= Double(place.present) / Double(place.holders) }
            current = place.parent
        }
        return 0.45 + 0.55 * share
    }

    private var name: some View {
        HStack(spacing: 6) {
            if isExpandable {
                Button(action: toggle) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(style(.secondary))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 16)
                        .frame(maxHeight: .infinity)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(width: 16)
            }
            title.opacity(opacity)
            if isOneLine { ValuesText(summary: summary, row: row) }
        }
        .padding(.leading, leading)
    }

    @ViewBuilder private var title: some View {
        if let key = place.name {
            let look = Appearance.shared.theme[.key]
            Text(verbatim: key.count > 200 ? key.prefix(200) + "…" : key)
                .italic(look.italic)
                .fontWeight(look.bold ? .semibold : .medium)
                .foregroundStyle(isEmphasized ? AnyShapeStyle(.white) : AnyShapeStyle(JSONPalette.color(.key)))
        } else if place.step == nil {
            Image(systemName: place.kinds.first?.kind.symbolName ?? "curlybraces")
                .foregroundStyle(style(.secondary))
        } else {
            Text(place.step == .item ? "Each item" : "Each key")
                .foregroundStyle(style(.secondary))
        }
    }

    private var presence: some View {
        HStack(spacing: 6) {
            if !place.isAlwaysPresent {
                Text("\(place.present.formatted()) of \(place.holders.formatted())")
                    .monospacedDigit()
                    .foregroundStyle(style(.secondary))
            }
            if let oddity {
                Image(systemName: DocumentSummary.Oddity.symbolName)
                    .foregroundStyle(isEmphasized ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
                    .help(summary.message(oddity))
            } else if hasOddityInside {
                Image(systemName: "circle.fill")
                    .font(.system(size: 6))
                    .foregroundStyle(isEmphasized ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
            }
        }
        #if os(macOS)
        .font(.callout)
        #else
        .font(.subheadline)
        #endif
    }

    private var spoken: String {
        let name =
            place.name
            ?? (place.step == nil ? String(localized: "Top level") : place.step == .item ? String(localized: "Each item") : String(localized: "Each key"))
        let description = ValuesText(summary: summary, row: row).description
        let presence = place.isAlwaysPresent ? nil : String(localized: "in \(place.present.formatted()) of \(place.holders.formatted())")
        let unusual = oddity.map(summary.message) ?? (hasOddityInside ? String(localized: "Something unusual inside") : nil)
        return [name, description, presence, unusual].compactMap(\.self).joined(separator: ", ")
    }

    private func style(_ style: HierarchicalShapeStyle) -> AnyShapeStyle { isEmphasized ? AnyShapeStyle(.white.opacity(0.75)) : AnyShapeStyle(style) }
}

/// Lines up the parts of each row: the name, the values, and what's at the end. On iPhone the values go
/// below the name.
private struct SummaryColumns: Layout {
    var isCompact: Bool
    /// Where the name starts, and the values when they're below it.
    var inset: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 400, height: 24))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (name, end) = (subviews[0], subviews[subviews.count - 1])
        let endWidth = end.sizeThatFits(.unspecified).width
        let room = bounds.width - (endWidth > 0 ? endWidth + 10 : 0)
        guard subviews.count > 2 else {
            name.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: room, height: bounds.height))
            end.place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
            return
        }
        let values = subviews[1]
        if isCompact {
            let (top, bottom) = (bounds.minY + bounds.height * 0.3, bounds.minY + bounds.height * 0.7)
            let height = bounds.height * 0.45
            name.place(at: CGPoint(x: bounds.minX, y: top), anchor: .leading, proposal: ProposedViewSize(width: room, height: height))
            end.place(at: CGPoint(x: bounds.maxX, y: top), anchor: .trailing, proposal: .unspecified)
            values.place(
                at: CGPoint(x: bounds.minX + inset, y: bottom), anchor: .leading, proposal: ProposedViewSize(width: bounds.width - inset, height: height))
        } else {
            // Deep down, the names keep some room, and the values start further along.
            let nameWidth = max(min(max(bounds.width * 0.3, 150), 290), min(inset + 110, bounds.width * 0.6))
            name.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: nameWidth, height: bounds.height))
            end.place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
            values.place(
                at: CGPoint(x: bounds.minX + nameWidth + 10, y: bounds.midY), anchor: .leading,
                proposal: ProposedViewSize(width: max(room - nameWidth - 10, 0), height: bounds.height))
        }
    }
}

/// What the values in a place are like together, drawn and in a few words.
struct ValuesText: View {
    var summary: DocumentSummary
    var row: SummaryRows.Row
    var isEmphasized = false
    @ScaledMetric(relativeTo: .body) private var fontSize = SummaryFont.size

    private static let graphicWidth: CGFloat = 96
    /// The most different values to name rather than count.
    private static let namedLimit = 6

    private var place: DocumentSummary.Place { summary.places[row.place] }
    private var members: DocumentSummary.Place? { row.members.map { summary.places[$0] } }
    /// The plain values there: for an array that shares its row, its items.
    private var values: DocumentSummary.Values? { (members ?? place).values }

    var body: some View {
        HStack(spacing: 8) {
            if let size {
                Text(size)
                    .foregroundStyle(secondary)
                    .fixedSize()
            }
            if let values { drawing(values) }
            ForEach(otherKinds, id: \.self) { other in
                HStack(spacing: 4) {
                    Text(other.kind.title.lowercased())
                        .font(valueFont)
                        .foregroundStyle(color(JSONPalette.part(for: other.kind)))
                    if !other.isOnly { Text(other.count.formatted()).foregroundStyle(secondary) }
                }
                .fixedSize()
            }
            Spacer(minLength: 0)
        }
        .monospacedDigit()
    }

    @ViewBuilder private func drawing(_ values: DocumentSummary.Values) -> some View {
        let tree = summary.tree
        if values.isConstant, let value = values.common.first {
            PlainValue(tree: tree, node: value.node, isEmphasized: isEmphasized, underlinesLinks: false, font: valueFont)
        } else if let spread = values.spread, values.distinct > 3 || spread.isDate {
            Histogram(bars: spread.bars, color: color(spread.isDate ? .string : .number))
                .frame(width: Self.graphicWidth, height: 15)
            Text(Self.range(spread, in: tree))
                .font(spread.isDate ? nil : valueFont)
                .foregroundStyle(isEmphasized ? .white : .primary)
        } else if values.distinct <= Self.namedLimit {
            Proportions(
                counts: values.common.prefix(4).map(\.count), total: values.count, color: color(JSONPalette.part(for: tree.kind(values.common[0].node)))
            )
            .frame(width: Self.graphicWidth, height: 10)
            // As many as there's room for in full.
            ViewThatFits(in: .horizontal) {
                ForEach([4, 3, 2, 1], id: \.self) { named(values, limit: $0) }
            }
        } else {
            Exposure(
                texts: values.samples.map { tree.source.prefix(of: tree.range($0), limit: 160).text },
                color: color(JSONPalette.part(for: tree.kind(values.samples[0]))))
            Text(Self.variety(values))
                .foregroundStyle(secondary)
                .fixedSize()
        }
    }

    private func named(_ values: DocumentSummary.Values, limit: Int) -> some View {
        let named = values.common.prefix(limit)
        return HStack(spacing: 8) {
            ForEach(named, id: \.node) { value in
                HStack(spacing: 4) {
                    Text(verbatim: Self.text(value.node, in: summary.tree, limit: 28))
                        .font(valueFont)
                        .foregroundStyle(color(JSONPalette.part(for: summary.tree.kind(value.node))))
                    Text(value.count.formatted())
                        .foregroundStyle(secondary)
                }
            }
            if values.distinct > named.count { Text("\(values.distinct - named.count) more").foregroundStyle(secondary) }
        }
    }

    private var valueFont: Font { .system(size: fontSize, design: .monospaced) }
    private var secondary: AnyShapeStyle { isEmphasized ? AnyShapeStyle(.white.opacity(0.75)) : AnyShapeStyle(.secondary) }
    private func color(_ part: ColorTheme.Part) -> Color { isEmphasized ? .white : JSONPalette.color(part) }

    // MARK: Words

    /// How much is in the containers there, if there are any.
    private var size: String? {
        if let lengths = place.lengths {
            let kind: JSONKind = place.isTable ? .object : .array
            guard lengths.lowerBound < lengths.upperBound else { return TreeCount.text(lengths.lowerBound, kind) }
            return String(localized: "\(lengths.lowerBound.formatted()) to \(TreeCount.text(lengths.upperBound, kind))")
        }
        return place.count(.object) > 0 ? TreeCount.text(summary.children(of: row.place).count, .object) : nil
    }

    private struct OtherKind: Hashable {
        var kind: JSONKind
        var count: Int
        /// Whether there's nothing else there.
        var isOnly: Bool
        var isMember: Bool
    }

    /// The kinds that what's drawn doesn't cover: nulls, and any that aren't like most.
    private var otherKinds: [OtherKind] {
        func others(_ place: DocumentSummary.Place, isMember: Bool) -> [OtherKind] {
            let usual = place.kinds.first { $0.kind != .null }
            return place.kinds.filter { $0.kind != usual?.kind }
                .map { OtherKind(kind: $0.kind, count: $0.count, isOnly: $0.count == place.count, isMember: isMember) }
        }
        return others(place, isMember: false) + (members.map { others($0, isMember: true) } ?? [])
    }

    static func variety(_ values: DocumentSummary.Values) -> String {
        if values.isDistinctCapped { return String(localized: "\(DocumentSummary.distinctLimit.formatted())+ different") }
        return values.distinct == values.count ? String(localized: "all different") : String(localized: "\(values.distinct.formatted()) different")
    }

    static func range(_ spread: DocumentSummary.Spread, in tree: JSONTree) -> String {
        guard spread.isDate else { return String(localized: "\(tree.text(spread.lowNode)) to \(tree.text(spread.highNode))") }
        let (low, high) = (Date(timeIntervalSince1970: spread.low), Date(timeIntervalSince1970: spread.high))
        return (low..<high).formatted(date: .abbreviated, time: high.timeIntervalSince(low) < 172_800 ? .shortened : .omitted)
    }

    static func text(_ node: JSONTree.Node, in tree: JSONTree, limit: Int = 60) -> String {
        let (text, isTruncated) = tree.source.prefix(of: tree.range(node), limit: limit)
        if isTruncated { return (tree.kind(node) == .string ? String(text.dropFirst()) : text) + "…" }
        guard let string = tree.string(node) else { return text }
        return string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : string
    }

    /// All of it in words, for VoiceOver.
    var description: String {
        var parts = [size].compactMap(\.self)
        if let values {
            if values.isConstant, let value = values.common.first {
                parts.append(Self.text(value.node, in: summary.tree))
            } else if let spread = values.spread {
                parts.append(Self.range(spread, in: summary.tree))
            } else if values.distinct <= Self.namedLimit {
                parts += values.common.prefix(4).map { "\(Self.text($0.node, in: summary.tree)) \($0.count.formatted())" }
            } else {
                parts.append(Self.variety(values))
            }
        }
        parts += otherKinds.map { $0.isOnly ? $0.kind.title.lowercased() : "\($0.kind.title.lowercased()) \($0.count.formatted())" }
        return parts.joined(separator: ", ")
    }
}
