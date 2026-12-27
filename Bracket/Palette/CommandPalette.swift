import BracketCore
import SwiftUI

/// ⌘K: type to jump to a key, a path, or a rule in the schema that's showing.
struct CommandPalette: View {
    var session: DocumentSession
    @State private var query = ""
    @State private var highlighted: PaletteItem.ID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var results: [PaletteResult] { PaletteSearch.results(for: query, in: session) }

    var body: some View {
        let results = self.results
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                PaletteField(
                    text: $query,
                    prompt: session.isShowingOutline ? "Jump to a rule" : "Jump to a key or path",
                    onMove: { move($0, in: results) },
                    onSubmit: { open(highlightedResult(in: results)?.item) },
                    onCancel: { session.hidePalette() }
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            if !results.isEmpty {
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(results) { result in
                                PaletteRow(result: result, isHighlighted: result.id == highlightedResult(in: results)?.id)
                                    .id(result.id)
                                    .onTapGesture { open(result.item) }
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 380)
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: highlighted) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
            } else if !query.isEmpty {
                Divider()
                Text("Nothing matches “\(query)”")
                    .foregroundStyle(.secondary)
                    .padding(16)
                    .frame(maxWidth: .infinity)
            }
        }
        #if os(macOS)
        .frame(width: 560)
        #else
        .frame(maxWidth: 560)
        #endif
        .panelGlass(in: .rect(cornerRadius: 18))
        #if !os(macOS)
        .padding(.horizontal, 16)
        #endif
        .onChange(of: query) { highlighted = nil }
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
        .accessibilityAddTraits(.isModal)
    }

    /// The highlighted result, or the first one before the arrow keys are used.
    private func highlightedResult(in results: [PaletteResult]) -> PaletteResult? {
        results.first { $0.id == highlighted } ?? results.first
    }

    private func move(_ delta: Int, in results: [PaletteResult]) {
        guard !results.isEmpty else { return }
        let current = results.firstIndex { $0.id == highlightedResult(in: results)?.id } ?? 0
        highlighted = results[min(max(current + delta, 0), results.count - 1)].id
    }

    private func open(_ item: PaletteItem?) {
        guard let item else { return }
        session.hidePalette()
        switch item.destination {
        case .value(let node): session.show(node)
        case .place(let node): session.showPlace(of: node)
        case .rule(let node): session.outlineShowing?.reveal(node)
        }
    }
}

private struct PaletteRow: View {
    var result: PaletteResult
    var isHighlighted: Bool

    var body: some View {
        let item = result.item
        HStack(spacing: 10) {
            Image(systemName: item.symbolName)
                .foregroundStyle(isHighlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(highlightedName)
                    .lineLimit(1)
                if let context = item.context {
                    Text(verbatim: context)
                        .font(.caption)
                        .foregroundStyle(isHighlighted ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            Spacer(minLength: 8)
            Text(verbatim: item.detail)
                .font(.caption)
                .foregroundStyle(isHighlighted ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.tertiary))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .foregroundStyle(isHighlighted ? .white : .primary)
        .background {
            if isHighlighted {
                #if os(visionOS)
                // The tint is pale there, to stand out on glass, so white text wouldn't on it.
                RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.25))
                #else
                RoundedRectangle(cornerRadius: 8).fill(.tint)
                #endif
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isHighlighted ? [.isButton, .isSelected] : .isButton)
    }

    private var highlightedName: AttributedString {
        var name = AttributedString()
        let matched = Set(result.offsets)
        for (offset, character) in result.item.name.enumerated() {
            var piece = AttributedString(String(character))
            if matched.contains(offset) { piece.inlinePresentationIntent = .stronglyEmphasized }
            name += piece
        }
        return name
    }
}

/// Something to jump to.
struct PaletteItem: Identifiable {
    enum Destination {
        case value(JSONTree.Node)
        /// Anywhere like where a value is, such as any order's total.
        case place(JSONTree.Node)
        case rule(JSONTree.Node)
    }

    var id: String
    var name: String
    /// Where it is, when the name alone doesn't say.
    var context: String?
    var detail: String
    var symbolName: String
    var destination: Destination
}

/// A result: the item and which characters of its name matched.
struct PaletteResult: Identifiable {
    var item: PaletteItem
    var offsets: [Int] = []
    var score = 0
    var id: String { item.id }
}

enum PaletteSearch {
    static let resultLimit = 60

    /// Ranks what the window shows against `query`. A path, such as `orders[3].total`, finds that
    /// exact value. An empty query lists the top level.
    static func results(for query: String, in session: DocumentSession) -> [PaletteResult] {
        let query = query.trimmingCharacters(in: .whitespaces)
        if let outline = session.outlineShowing { return rules(for: query, in: outline.schema) }
        guard let tree = session.tree else { return [] }
        guard !query.isEmpty else {
            return session.places.lazy.filter { !$0.path.contains(".") && $0.name != "[]" }.prefix(resultLimit).map { PaletteResult(item: item($0)) }
        }
        var results = matches(query, session.places.lazy.filter { $0.name != "[]" }.map { ($0.name, $0.path, { item($0) }($0)) })
        if let tokens = JSONPath.typedTokens(query), tokens.count > 1 || query.hasPrefix("/") || Int(query) != nil,
            let node = tree.node(atTokens: tokens)
        {
            results.insert(PaletteResult(item: exactItem(node, in: tree)), at: 0)
        } else if let tokens = JSONPath.typedTokens(query), tokens.count > 1, let last = tokens.last?.lowercased(),
            let container = tree.node(atTokens: Array(tokens.dropLast()))
        {
            // The last key is still being typed.
            let matches = tree.children(container).lazy.filter { tree.key($0)?.lowercased().hasPrefix(last) == true }.prefix(20)
            results.insert(contentsOf: matches.map { PaletteResult(item: exactItem($0, in: tree)) }, at: 0)
        }
        return results
    }

    /// One value, by its whole path.
    private static func exactItem(_ node: JSONTree.Node, in tree: JSONTree) -> PaletteItem {
        let kind = tree.kind(node)
        let path = tree.path(node)
        return PaletteItem(
            id: "node \(node)", name: path.isRoot ? "/" : path.expression,
            detail: kind.isContainer ? TreeCount.text(tree.childCount(node), kind) : tree.source.prefix(of: tree.range(node), limit: 40).text,
            symbolName: kind.symbolName, destination: .value(node))
    }

    private static func item(_ place: DocumentPlace) -> PaletteItem {
        PaletteItem(
            id: place.path, name: place.name, context: place.path == place.name ? nil : place.path,
            detail: place.count == 1 ? place.kind.title : String(localized: "\(place.count.formatted()) values"), symbolName: place.kind.symbolName,
            destination: .place(place.node))
    }

    private static func rules(for query: String, in schema: SchemaDocument) -> [PaletteResult] {
        let items = schema.schemas.compactMap { node -> (String, String, PaletteItem)? in
            guard let name = schema.tree.key(node), let holder = schema.tree.parent(node).flatMap(schema.tree.key),
                ["properties", "$defs", "definitions", "patternProperties"].contains(holder)
            else { return nil }
            let isDefinition = holder == "$defs" || holder == "definitions"
            let pointer = (schema.otherPart(of: node).map { $0.name + "#" } ?? "") + schema.tree.path(node).pointer
            return (
                name, pointer,
                PaletteItem(
                    id: pointer, name: name, context: pointer, detail: isDefinition ? String(localized: "Definition") : schema.summary(of: node).type,
                    symbolName: isDefinition ? "list.bullet.rectangle" : "key", destination: .rule(node))
            )
        }
        return query.isEmpty ? items.prefix(resultLimit).map { PaletteResult(item: $0.2) } : matches(query, items)
    }

    /// Ranks by name, then by whole path for a query with a dot or slash in it.
    private static func matches(_ query: String, _ items: some Sequence<(String, String, PaletteItem)>) -> [PaletteResult] {
        let isPath = query.contains(where: { ".[/".contains($0) })
        var results: [PaletteResult] = []
        for (name, path, item) in items {
            if let match = FuzzyMatch.match(query, in: name) {
                // Between equal names, the one nearer the top comes first.
                results.append(PaletteResult(item: item, offsets: match.offsets, score: match.score - path.count(where: { ".[/".contains($0) }) * 3))
            } else if isPath, let match = FuzzyMatch.match(query, in: path) {
                results.append(PaletteResult(item: item, score: match.score))
            }
        }
        results.sort { $0.score != $1.score ? $0.score > $1.score : $0.item.name.count < $1.item.name.count }
        return Array(results.prefix(resultLimit))
    }
}
