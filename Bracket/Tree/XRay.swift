import BracketCore
import SwiftUI

/// What the schema says about a value, to show in its place.
struct SchemaXRay: Equatable {
    /// `nil` when the schema doesn't mention it.
    var allowance: SchemaAllowance?
    var isRequired: Bool
}

extension DocumentSession {
    func xray(of node: JSONTree.Node) -> SchemaXRay {
        guard let tree, node < tree.count, let (schema, applying) = schemas(for: node), let allowance = schema.allowance(where: applying, for: (tree, node))
        else {
            return SchemaXRay(allowance: nil, isRequired: false)
        }
        let isRequired = tree.key(node).flatMap { key in tree.parent(node).flatMap(schemas(for:)).map { schema.requires(key, in: $0.applying) } } ?? false
        return SchemaXRay(allowance: allowance, isRequired: isRequired)
    }

    func allowance(for key: UnsetKey) -> SchemaAllowance? {
        guard let schema = attached?.document, let node = key.schema, node < schema.tree.count else { return nil }
        return schema.allowance(of: node)
    }

    /// Gives an object a key that the schema has for it, starting with its default if there's one.
    func add(_ key: UnsetKey, to object: JSONTree.Node) {
        guard let tree, let schema = attached?.document, object < tree.count, tree.kind(object) == .object, tree.child(object, key: key.name) == nil else {
            return
        }
        let value = key.schema.flatMap { $0 < schema.tree.count ? schema.startingValue(of: $0) : nil } ?? "null"
        apply(
            tree.appending(value, key: key.name, to: object, indent: Preferences.indent), name: String(localized: "Add Key"),
            selecting: tree.path(object).appending(.key(key.name)))
    }
}

/// What a schema allows, in place of a value: the values it lists, or its type and limits.
struct AllowanceText: View {
    var allowance: SchemaAllowance?
    var isEmphasized = false

    var body: some View {
        HStack(spacing: 10) {
            if let allowance {
                ViewThatFits(in: .horizontal) {
                    if let description = allowance.description {
                        HStack(spacing: 10) {
                            allowed(allowance)
                                .layoutPriority(1)
                            // Cut short if need be, but not to a scrap.
                            Text(verbatim: description)
                                .foregroundStyle(style(.tertiary))
                                .frame(minWidth: 90, idealWidth: 90, maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    allowed(allowance)
                    // Shorter than its choices drawn one by one.
                    Text(verbatim: allowance.sentence)
                }
            } else {
                Text("Not in the schema")
                    .italic()
                    .foregroundStyle(style(.secondary))
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder private func allowed(_ allowance: SchemaAllowance) -> some View {
        if allowance.choices.isEmpty { words(allowance) } else { choices(allowance).fixedSize() }
    }

    private func words(_ allowance: SchemaAllowance) -> Text {
        let color = allowance.kind.map { $0.isContainer ? .primary : JSONPalette.color(JSONPalette.part(for: $0)) } ?? .primary
        let type = Text(verbatim: allowance.type).foregroundStyle(isEmphasized ? .white : color).fontWeight(.medium)
        let limits = Text(verbatim: allowance.limits).foregroundStyle(isEmphasized ? .white : .primary)
        guard let value = allowance.defaultValue else { return Text("\(type)\(limits)") }
        return Text("\(type)\(limits)\(Text(", default \(value)").foregroundStyle(style(.secondary)))")
    }

    private func choices(_ allowance: SchemaAllowance) -> some View {
        HStack(spacing: 5) {
            ForEach(Array(allowance.choices.enumerated()), id: \.offset) { _, choice in
                Text(verbatim: choice.text)
                    .fontWeight(choice.isCurrent ? .semibold : nil)
                    .foregroundStyle(isEmphasized ? .white : JSONPalette.color(JSONPalette.part(for: choice.kind)))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1)
                    .background {
                        // The one it is now is filled in.
                        if choice.isCurrent {
                            Capsule().fill(isEmphasized ? AnyShapeStyle(.white.opacity(0.3)) : AnyShapeStyle(.tint.opacity(0.22)))
                        } else {
                            Capsule().strokeBorder(style(.quaternary))
                        }
                    }
            }
            if allowance.otherChoices > 0 { Text("\(allowance.otherChoices.formatted()) more").foregroundStyle(style(.secondary)) }
            if let value = allowance.defaultValue { Text("default \(value)").foregroundStyle(style(.secondary)) }
        }
    }

    private func style(_ style: HierarchicalShapeStyle) -> AnyShapeStyle { isEmphasized ? AnyShapeStyle(.white.opacity(0.75)) : AnyShapeStyle(style) }
}

struct RequiredLabel: View {
    var isEmphasized = false
    /// Whether the key isn't there, which is a problem.
    var isMissing = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At the biggest sizes, the word would leave no room for the rule.
        Group { if typeSize.isAccessibilitySize { Image(systemName: "asterisk").accessibilityLabel("Required") } else { Text("Required") } }
            .font(.caption)
            .foregroundStyle(
                isEmphasized ? AnyShapeStyle(.white.opacity(0.75)) : isMissing ? AnyShapeStyle(Color(JSONPalette.error)) : AnyShapeStyle(.secondary)
            )
            .fixedSize()
    }
}

/// A key that an object could have and doesn't, where it would be.
struct UnsetRow: View {
    var key: UnsetKey
    var allowance: SchemaAllowance?
    var depth: Int
    var add: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    /// How far around the button counts as on it, which makes it wide enough for a finger.
    #if os(macOS)
    private static let reach: CGFloat = 0
    #else
    private static let reach: CGFloat = 14
    #endif

    var body: some View {
        HStack(spacing: 6) {
            Button(action: add) {
                Image(systemName: "plus.circle.dashed")
                    .foregroundStyle(.tint)
                    .frame(width: 16)
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect.inset(by: -Self.reach))
            }
            .buttonStyle(.plain)
            .help("Add “\(key.name)”")
            HStack(spacing: 6) {
                Text(verbatim: key.name)
                    .fontWeight(.medium)
                    .foregroundStyle(JSONPalette.color(.key))
                    .layoutPriority(1)
                if allowance != nil { AllowanceText(allowance: allowance) }
            }
            .opacity(contrast == .increased ? 1 : 0.6)
            Spacer(minLength: 4)
            if key.isRequired { RequiredLabel(isMissing: true) }
        }
        .lineLimit(1)
        .padding(.leading, TreeRow.leading(depth: depth))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
        .accessibilityAction(named: "Add", add)
    }

    private var spoken: String {
        [key.name, String(localized: "not set"), key.isRequired ? String(localized: "required") : nil, allowance?.sentence].compactMap(\.self).joined(
            separator: ", ")
    }
}

/// Turns on seeing the schema through the tree: for as long as it's held, or with a click until the next.
struct XRayButton: View {
    var session: DocumentSession
    @State private var pressed: ContinuousClock.Instant?

    var body: some View {
        Button(action: clicked) {
            Label("X-Ray", systemImage: "square.on.square.intersection.dashed")
        }
        .buttonStyle(HoldButtonStyle(isOn: session.isXRay, onPress: pressChanged))
        .help("Show what the schema allows. Hold for a moment’s look, or hold Option (⌥) in the tree.")
        .accessibilityAddTraits(session.keepsXRay ? .isSelected : [])
        // It can go away while it's down, such as when a shortcut shows the text.
        .onDisappear { session.holdsXRay = false }
    }

    private func pressChanged(_ isPressed: Bool) {
        session.holdsXRay = isPressed
        // Letting go is also a click, which has yet to ask how long this was.
        if isPressed { pressed = .now } else { Task { pressed = nil } }
    }

    private func clicked() {
        // After a longer press, letting go is the end of it. VoiceOver clicks without one.
        guard pressed.map({ .now - $0 < .milliseconds(350) }) != false else { return }
        session.keepsXRay.toggle()
    }
}

/// Reports when a button goes down and up.
private struct HoldButtonStyle: ButtonStyle {
    var isOn: Bool
    var onPress: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.foreground))
            .contentShape(.rect)
            .onChange(of: configuration.isPressed) { _, isPressed in onPress(isPressed) }
    }
}

#if os(macOS)
/// Shows the schema through the tree while Option is held.
struct XRayKey: ViewModifier {
    var session: DocumentSession
    @State private var pause: Task<Void, Never>?
    @Environment(\.appearsActive) private var isActive

    func body(content: Content) -> some View {
        content
            .onModifierKeysChanged(mask: [.option, .command, .control, .shift], initial: false) { _, keys in keysChanged(keys) }
            .onChange(of: isActive) { keysChanged([]) }
            .onDisappear { keysChanged([]) }
            // While a menu is open, letting go isn't reported.
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
                if !NSEvent.modifierFlags.contains(.option) { keysChanged([]) }
            }
    }

    private func keysChanged(_ keys: EventModifiers) {
        pause?.cancel()
        // In a field, Option types other characters.
        guard keys == .option, !(NSApp.keyWindow?.firstResponder is NSText) else {
            session.holdsXRay = false
            return
        }
        pause = Task {
            // Long enough to tell it from the start of a shortcut.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            session.holdsXRay = true
        }
    }
}
#endif
