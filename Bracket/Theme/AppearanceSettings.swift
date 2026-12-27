import BracketCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings for how JSON looks: the theme, and what's drawn with the text.
struct AppearanceSettings: View {
    @State private var isImporting = false
    @State private var isExporting = false
    @State private var isAskingToDelete = false
    @State private var failure: String?

    private var appearance: Appearance { .shared }

    #if os(macOS)
    private static let useCommand = String(localized: "JSON > Use as Theme")
    #else
    private static let useCommand = String(localized: "Use as Theme from the More menu")
    #endif

    var body: some View {
        Form {
            Section {
                ThemePreview()
                Picker("Theme", selection: selection) {
                    Section { ForEach(ColorTheme.builtIn) { Text($0.name).tag($0.name) } }
                    if !appearance.custom.isEmpty {
                        Section("Yours") { ForEach(appearance.custom) { Text($0.name).tag($0.name) } }
                    }
                }
            } footer: {
                Text("When Increase Contrast is on, Bracket makes these colors stronger.")
                    .settingsFooter()
            }
            if appearance.isCustom(appearance.theme) {
                ThemeEditor()
            } else {
                Section { Button("Customize “\(appearance.theme.name)”…") { appearance.customize() } }
            }
            Section {
                Button("Import Theme…") { isImporting = true }
                Button("Export Theme…") { isExporting = true }
                if appearance.isCustom(appearance.theme) {
                    Button("Delete Theme…", role: .destructive) { isAskingToDelete = true }
                        .confirmationDialog(
                            "Delete “\(appearance.theme.name)”?", isPresented: $isAskingToDelete, titleVisibility: .visible
                        ) {
                            Button("Delete Theme", role: .destructive) { appearance.delete(appearance.theme) }
                        } message: {
                            Text("You can’t undo this.")
                        }
                }
            } footer: {
                Text("A theme is a JSON file. To edit one as text, export it and open it in Bracket, then choose \(Self.useCommand).")
                    .settingsFooter()
            }
            Section("Show") {
                toggle("Color swatches", .swatches)
                toggle("Dates in words", .dates)
                toggle("Indent guides", .guides)
                toggle("Keys pinned while you scroll", .pinned)
                toggle("Brackets colored by depth", .depth)
                toggle("Defaults, and deprecated or unlisted keys", .notes)
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                appearance.install(try ColorTheme(json: String(contentsOf: url, encoding: .utf8)))
            } catch {
                failure = error.localizedDescription
            }
        }
        // One view presents only one of these.
        .background {
            Color.clear.fileExporter(
                isPresented: $isExporting, item: SchemaFile(text: appearance.theme.json()), contentTypes: [.json],
                defaultFilename: "\(appearance.theme.name).theme.json"
            ) { _ in }
        }
        .alert(
            "Couldn’t Import the Theme",
            isPresented: Binding {
                failure != nil
            } set: {
                if !$0 { failure = nil }
            }
        ) {
        } message: {
            Text(failure ?? "")
        }
    }

    private var selection: Binding<String> {
        Binding {
            appearance.theme.name
        } set: { name in
            if let theme = appearance.themes.first(where: { $0.name == name }) { appearance.use(theme) }
        }
    }

    private func toggle(_ title: LocalizedStringKey, _ extra: Appearance.Extra) -> some View {
        Toggle(
            title,
            isOn: Binding {
                appearance.shows(extra)
            } set: {
                appearance.set(extra, $0)
            })
    }
}

/// Every part of JSON in the theme that's in use.
private struct ThemePreview: View {
    private static let sample = #"""
        {
          "name": "Brass lamp\n",
          "price": 89.5,
          "inStock": true,
          "note": null
        }
        """#

    var body: some View {
        CodeText(Self.sample)
            .padding(.vertical, 4)
            .accessibilityLabel("Preview")
    }
}

/// Changes the theme in use, which is a custom one. Everything on screen follows.
private struct ThemeEditor: View {
    @State private var name = ""
    #if os(macOS)
    private static let wellWidth: CGFloat = 46
    #else
    private static let wellWidth: CGFloat = 40
    #endif

    private var appearance: Appearance { .shared }

    var body: some View {
        Section {
            TextField("Name", text: $name)
                .onSubmit(rename)
                .onChange(of: appearance.theme.name, initial: true) { name = appearance.theme.name }
                .onDisappear(perform: rename)
        }
        Section {
            // One line each, so the preview stays in sight.
            ForEach(ColorTheme.Part.allCases, id: \.self) { part in
                HStack(spacing: 8) {
                    Text(part.title)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Toggle(isOn: style(part, \.bold)) { Label("Bold", systemImage: "bold") }
                    Toggle(isOn: style(part, \.italic)) { Label("Italic", systemImage: "italic") }
                    ColorPicker(selection: color(part, \.light), supportsOpacity: false) { Text("Light") }
                        .frame(width: Self.wellWidth)
                    ColorPicker(selection: color(part, \.dark), supportsOpacity: false) { Text("Dark") }
                        .frame(width: Self.wellWidth)
                }
                .labelsHidden()
                .toggleStyle(.button)
                .labelStyle(.iconOnly)
                .buttonBorderShape(.roundedRectangle)
                .controlSize(.small)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(part.title)
            }
        } header: {
            HStack(spacing: 8) {
                Text("Parts")
                Spacer()
                Image(systemName: "sun.max").accessibilityLabel("Light").frame(width: Self.wellWidth)
                Image(systemName: "moon").accessibilityLabel("Dark").frame(width: Self.wellWidth)
            }
        }
    }

    private func rename() {
        let new = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if new != appearance.theme.name { appearance.update { $0.name = new } }
        name = appearance.theme.name
    }

    private func style<Value>(_ part: ColorTheme.Part, _ path: WritableKeyPath<ColorTheme.Style, Value>) -> Binding<Value> {
        Binding {
            appearance.theme[part][keyPath: path]
        } set: { value in
            appearance.update { $0[part][keyPath: path] = value }
        }
    }

    private func color(_ part: ColorTheme.Part, _ path: WritableKeyPath<ColorTheme.Style, ThemeColor>) -> Binding<Color> {
        let color = style(part, path)
        return Binding {
            Color(.sRGB, red: color.wrappedValue.red, green: color.wrappedValue.green, blue: color.wrappedValue.blue)
        } set: { new in
            let resolved = new.resolve(in: EnvironmentValues())
            color.wrappedValue = ThemeColor(red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue))
        }
    }
}

extension ColorTheme.Part {
    var title: LocalizedStringKey {
        switch self {
        case .key: "Keys"
        case .string: "Text"
        case .escape: "Escapes"
        case .number: "Numbers"
        case .boolean: "True and False"
        case .null: "Null"
        case .punctuation: "Brackets and Commas"
        }
    }
}

extension View {
    /// What's under a group of settings. The Mac doesn't style these itself.
    @ViewBuilder func settingsFooter() -> some View {
        #if os(macOS)
        font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        #else
        self
        #endif
    }
}
