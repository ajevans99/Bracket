import BracketCore
import SwiftUI

extension Suggestion {
    var symbolName: String {
        switch role {
        case .key: "key"
        case .value(let kind): kind.symbolName
        }
    }

    /// What VoiceOver says.
    var accessibilityText: String {
        [label, isRequired ? String(localized: "Required") : "", isDeprecated ? String(localized: "Deprecated") : "", detail].filter { !$0.isEmpty }
            .joined(separator: ", ")
    }
}

#if os(macOS)
/// What could go at the insertion point, in a list under it.
struct SuggestionList: View {
    static let rowHeight: CGFloat = 24
    static let width: CGFloat = 340
    static let visibleRows = 8

    var model: EditorModel

    var body: some View {
        if let items = model.suggestions?.items {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                row(item, isChosen: index == model.chosenSuggestion)
                                    .id(index)
                                    .onTapGesture { model.takeSuggestion(item) }
                            }
                        }
                        .padding(5)
                    }
                    .frame(height: Self.listHeight(items.count))
                    .onChange(of: model.chosenSuggestion) { _, chosen in proxy.scrollTo(chosen) }
                }
                if let description = items[min(model.chosenSuggestion, items.count - 1)].description {
                    Divider()
                    Text(description)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2, reservesSpace: true)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                }
            }
            .frame(width: Self.width)
        }
    }

    static func listHeight(_ count: Int) -> CGFloat { CGFloat(min(count, visibleRows)) * rowHeight + 10 }

    private func row(_ item: Suggestion, isChosen: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: item.symbolName)
                .frame(width: 18)
                .foregroundStyle(isChosen ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
            Text(item.label)
                .font(.body.monospaced())
                .strikethrough(item.isDeprecated)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(item.isRequired ? "\(item.detail) · Required" : "\(item.detail)")
                .font(.callout)
                .foregroundStyle(isChosen ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .layoutPriority(-1)
        }
        .foregroundStyle(isChosen ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .padding(.horizontal, 7)
        .frame(height: Self.rowHeight)
        .background(isChosen ? AnyShapeStyle(Color(nsColor: .selectedContentBackgroundColor)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.accessibilityText)
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
    }
}

/// Holds the list in a window of its own, on the material that menus have. It never becomes the key
/// window, so typing goes on in the text.
final class SuggestionPanel: NSPanel {
    private static let cornerRadius: CGFloat = 11

    private final class Content: NSHostingView<SuggestionList> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    private let content: Content
    private let model: EditorModel

    init(model: EditorModel) {
        self.model = model
        content = Content(rootView: SuggestionList(model: model))
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        animationBehavior = .none
        let material = NSVisualEffectView()
        material.material = .menu
        material.state = .active
        material.maskImage = Self.mask
        content.sizingOptions = []
        content.autoresizingMask = [.width, .height]
        material.addSubview(content)
        contentView = material
    }

    override var canBecomeKey: Bool { false }

    /// Shows the list under a place in the text, or above it if there's no room.
    func show(at place: NSRect, in window: NSWindow) {
        // A hosting view in a window that's hidden doesn't keep up with what it would show, so a new one is measured.
        let size = NSHostingController(rootView: SuggestionList(model: model)).sizeThatFits(in: CGSize(width: SuggestionList.width, height: 600))
        guard size.height > 0 else { return hide() }
        var origin = NSPoint(x: place.minX - 34, y: place.minY - size.height - 5)
        if let screen = window.screen?.visibleFrame {
            if origin.y < screen.minY { origin.y = place.maxY + 5 }
            origin.x = min(max(origin.x, screen.minX + 4), screen.maxX - size.width - 4)
        }
        setFrame(NSRect(origin: origin, size: size), display: true)
        if parent == nil { window.addChildWindow(self, ordered: .above) }
        invalidateShadow()
    }

    func hide() {
        parent?.removeChildWindow(self)
        orderOut(nil)
    }

    private static let mask: NSImage = {
        let side = cornerRadius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius)
        image.resizingMode = .stretch
        return image
    }()
}
#else
/// What could go at the insertion point, in a row to choose from.
struct SuggestionRow: View {
    static let limit = 30

    var suggestions: Suggestions
    /// Other keys to have at the end of the row.
    var characters: [String] = []
    var onType: (String) -> Void = { _ in }
    var onTake: (Suggestion) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(suggestions.items.prefix(Self.limit)) { item in
                    Button {
                        onTake(item)
                    } label: {
                        HStack(spacing: 4) {
                            Text(item.label)
                                .font(.callout.monospaced().weight(.medium))
                                .strikethrough(item.isDeprecated)
                            if item.isRequired {
                                Image(systemName: "asterisk")
                                    .font(.caption2)
                                    .foregroundStyle(.tint)
                            }
                        }
                        .lineLimit(1)
                        .frame(maxWidth: 260)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(.tint.opacity(0.16), in: .capsule)
                    }
                    .accessibilityLabel(item.accessibilityText)
                }
                ForEach(characters, id: \.self) { character in
                    Button {
                        onType(character)
                    } label: {
                        Text(character)
                            .font(.title3.monospaced().weight(.medium))
                            .frame(width: 36, height: 34)
                    }
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 7)
            .frame(maxHeight: .infinity)
        }
        .scrollIndicators(.hidden)
        .clipShape(.capsule)
    }
}
#endif

/// On Apple Vision Pro the keyboard floats apart from the window, so suggestions are at the bottom of the
/// text. Elsewhere the editor shows them itself.
struct SuggestionOverlay: ViewModifier {
    var model: EditorModel

    func body(content: Content) -> some View {
        #if os(visionOS)
        content.overlay(alignment: .bottom) {
            if model.isFocused, let suggestions = model.suggestions {
                SuggestionRow(suggestions: suggestions) { model.takeSuggestion($0) }
                    .frame(height: 52)
                    .frame(maxWidth: 640)
                    .fixedSize(horizontal: false, vertical: true)
                    .glassBackgroundEffect(in: .capsule)
                    .padding(.bottom, 52)
            }
        }
        #else
        content
        #endif
    }
}
