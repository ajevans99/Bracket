import BracketCore
import Observation
import SwiftUI

/// How JSON looks: the theme, what's drawn along with the text, and what's highlighted. The same in
/// every window.
@Observable
final class Appearance {
    private(set) static var shared = Appearance()

    /// Starts over from the settings, which the app can change while View JSON is around.
    static func readAgain() { shared = Appearance() }

    /// Things drawn with JSON that can be turned off.
    enum Extra: String, CaseIterable {
        case swatches = "ShowsSwatches"
        case dates = "ShowsDates"
        case guides = "ShowsGuides"
        case depth = "ColorsDepth"
        case notes = "ShowsNotes"
        case pinned = "PinsLines"

        fileprivate var isOnAtFirst: Bool { self != .depth }
    }

    /// Rules for every document, and for documents that use a schema.
    struct Rules: Codable, Equatable {
        struct ForSchema: Codable, Equatable {
            var name: String
            var rules: [HighlightRule]
        }

        var everywhere: [HighlightRule] = []
        /// By ``DocumentSession/schemaKey``.
        var schemas: [String: ForSchema] = [:]
    }

    private(set) var theme: ColorTheme
    /// Themes people made, by name.
    private(set) var custom: [ColorTheme]
    private(set) var extras: Set<Extra>
    var rules: Rules { didSet { if rules != oldValue { save(rules, "HighlightRules") } } }
    /// Changes with everything here, for views that draw without SwiftUI.
    private(set) var version = 0
    @ObservationIgnored private var colors: [ColorTheme.Part: PlatformColor] = [:]
    @ObservationIgnored private let defaults = UserDefaults.standard

    private init() {
        let defaults = UserDefaults.standard
        func read<Value: Decodable>(_ key: String) -> Value? { defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) } }
        let custom: [ColorTheme] = read("Themes") ?? []
        self.custom = custom
        let name = defaults.string(forKey: "Theme")
        theme = (custom + ColorTheme.builtIn).first { $0.name == name } ?? .bracket
        extras = Set(Extra.allCases.filter { defaults.object(forKey: $0.rawValue) == nil ? $0.isOnAtFirst : defaults.bool(forKey: $0.rawValue) })
        rules = read("HighlightRules") ?? Rules()
    }

    var themes: [ColorTheme] { ColorTheme.builtIn + custom }

    func isCustom(_ theme: ColorTheme) -> Bool { custom.contains { $0.name == theme.name } }

    func shows(_ extra: Extra) -> Bool { extras.contains(extra) }

    func set(_ extra: Extra, _ isOn: Bool) {
        guard isOn != shows(extra) else { return }
        if isOn { extras.insert(extra) } else { extras.remove(extra) }
        defaults.set(isOn, forKey: extra.rawValue)
        changed()
    }

    func use(_ theme: ColorTheme) {
        guard theme != self.theme else { return }
        self.theme = theme
        defaults.set(theme.name, forKey: "Theme")
        changed()
    }

    /// Adds a theme, or replaces the one with its name, and uses it.
    func install(_ theme: ColorTheme) {
        var theme = theme
        // Bracket's own stay as they are.
        if ColorTheme.builtIn.contains(where: { $0.name == theme.name }) { theme.name = unusedName(like: theme.name) }
        if let index = custom.firstIndex(where: { $0.name == theme.name }) { custom[index] = theme } else { custom.append(theme) }
        save(custom, "Themes")
        use(theme)
    }

    /// A copy of the theme in use, to change.
    func customize() {
        var copy = theme
        copy.name = unusedName(like: theme.name)
        install(copy)
    }

    /// Changes the theme in use, which has to be a custom one.
    func update(_ change: (inout ColorTheme) -> Void) {
        guard let index = custom.firstIndex(where: { $0.name == theme.name }) else { return }
        var changed = theme
        change(&changed)
        let isTaken = changed.name != theme.name && themes.contains { $0.name == changed.name }
        if changed.name.isEmpty || isTaken { changed.name = theme.name }
        custom[index] = changed
        save(custom, "Themes")
        use(changed)
    }

    func delete(_ theme: ColorTheme) {
        custom.removeAll { $0.name == theme.name }
        save(custom, "Themes")
        if self.theme.name == theme.name { use(.bracket) }
    }

    private func unusedName(like name: String) -> String {
        let base = String(localized: "My \(name)")
        guard themes.contains(where: { $0.name == base }) else { return base }
        return (2...).lazy.map { "\(base) \($0)" }.first { name in !self.themes.contains { $0.name == name } }!
    }

    private func save(_ value: some Encodable, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
        changed()
    }

    private func changed() {
        colors = [:]
        version += 1
        NotificationCenter.default.post(name: .appearanceChanged, object: nil)
    }

    // MARK: Colors

    func color(for part: ColorTheme.Part) -> PlatformColor {
        if let color = colors[part] { return color }
        let color = PlatformColor(theme: theme[part])
        colors[part] = color
        return color
    }

    static let depthColors = ColorTheme.depthColors.map { PlatformColor(theme: $0) }
}

extension Notification.Name {
    static let appearanceChanged = Notification.Name("AppearanceChanged")
}

extension PlatformColor {
    convenience init(_ color: ThemeColor, opacity: Double = 1) {
        self.init(red: color.red, green: color.green, blue: color.blue, alpha: opacity)
    }

    /// A theme's color for light or dark, made stronger when Increase Contrast is on.
    ///
    /// SwiftUI asks which from other threads while it animates, so the closures can't be on the main actor.
    convenience init(theme style: ColorTheme.Style) {
        #if os(visionOS)
        // On glass there's no light or dark, and only pale colors can be read.
        self.init(style.dark.mixed(with: ThemeColor(0xFFFFFF), by: 0.4))
        #else
        let light = [PlatformColor(style.light), PlatformColor(style.light.strengthened(against: ThemeColor(0xFFFFFF), to: 7))]
        let dark = [PlatformColor(style.dark), PlatformColor(style.dark.strengthened(against: ThemeColor(0x26292C), to: 7))]
        #if os(macOS)
        self.init(name: nil) { @Sendable appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
            case .darkAqua: dark[0]
            case .accessibilityHighContrastAqua: light[1]
            case .accessibilityHighContrastDarkAqua: dark[1]
            default: light[0]
            }
        }
        #else
        self.init { @Sendable traits in
            (traits.userInterfaceStyle == .dark ? dark : light)[traits.accessibilityContrast == .high ? 1 : 0]
        }
        #endif
        #endif
    }
}

extension HighlightRule.Effect {
    /// What's drawn behind a value. `nil` for effects that change the text instead.
    var tint: PlatformColor? {
        switch self {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .teal: .systemTeal
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .pink: .systemPink
        case .bold, .dim: nil
        }
    }

    var background: PlatformColor? { tint?.withAlphaComponent(0.24) }
}
