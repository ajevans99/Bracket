import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit

typealias PlatformFont = NSFont
typealias PlatformColor = NSColor
typealias PlatformImage = NSImage
#else
import UIKit

typealias PlatformFont = UIFont
typealias PlatformColor = UIColor
typealias PlatformImage = UIImage
#endif

extension URL {
    /// A path that identifies this file across launches. On iPhone, iPad and Apple Vision Pro,
    /// the system can move the app's container when the app updates, so files in it are
    /// identified relative to the container, as `~/Documents/…`.
    nonisolated var stableFilePath: String {
        #if os(macOS)
        return standardizedFileURL.path
        #else
        let path = standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        let home = URL(filePath: NSHomeDirectory()).resolvingSymlinksInPath().path(percentEncoded: false)
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
        #endif
    }

    /// The file that ``stableFilePath`` gave this path for.
    nonisolated init(stableFilePath path: String) {
        self = URL(filePath: path.hasPrefix("~/") ? NSHomeDirectory() + path.dropFirst() : path, directoryHint: .notDirectory)
    }

    nonisolated var exists: Bool { FileManager.default.fileExists(atPath: path(percentEncoded: false)) }

    nonisolated var isReadable: Bool { FileManager.default.isReadableFile(atPath: path(percentEncoded: false)) }

    /// Whether it was thrown away and not yet deleted.
    nonisolated var isInTrash: Bool { pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" } }
}

/// The system services Bracket uses that differ between AppKit and UIKit.
enum Platform {
    /// How long it takes to go from one file of a schema to another.
    static let arrivalTime = Duration.milliseconds(300)
    /// What that looks like, or `nil` for someone who prefers less motion.
    static var arrival: Animation? { reducesMotion ? nil : .smooth(duration: 0.3) }

    static var reducesMotion: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }

    /// Puts `text` on the clipboard as plain text, and also as `type` if given.
    static func copy(_ text: String, as type: UTType? = nil) {
        #if os(macOS)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if let type {
            pasteboard.setString(text, forType: NSPasteboard.PasteboardType(type.identifier))
        }
        #else
        var item: [String: Any] = [UTType.utf8PlainText.identifier: text]
        if let type { item[type.identifier] = text }
        UIPasteboard.general.items = [item]
        #endif
    }

    /// On iPhone, iPad and Apple Vision Pro, reading it can ask for permission.
    static var clipboardText: String? {
        #if os(macOS)
        NSPasteboard.general.string(forType: .string)
        #else
        UIPasteboard.general.string
        #endif
    }

    /// Whether links can be opened. The system doesn't let View JSON open anything.
    #if VIEW_JSON
    static let opensLinks = false
    #else
    static let opensLinks = true
    #endif

    /// Opens a link from a document in the browser or Mail. Only ever because someone asked to.
    static func open(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #elseif !VIEW_JSON
        UIApplication.shared.open(url)
        #endif
    }

    /// Signals that something couldn't be done: the alert sound on the Mac, a haptic on iPhone.
    static func beep() {
        #if os(macOS)
        NSSound.beep()
        #elseif os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        #endif
    }

    /// Takes the keyboard from whatever has it.
    static func releaseKeyboard() {
        #if os(macOS)
        NSApp.keyWindow?.makeFirstResponder(nil)
        #elseif !VIEW_JSON
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }

    #if !os(macOS)
    /// Keeps quotation marks and dashes as typed in every text field. SwiftUI has no modifier for it.
    static func disableSmartPunctuation() {
        for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { notification in
                nonisolated(unsafe) let object = notification.object
                MainActor.assumeIsolated {
                    if let field = object as? UITextField, field.smartQuotesType != .no {
                        field.smartQuotesType = .no
                        field.smartDashesType = .no
                        field.reloadInputViews()
                    } else if let view = object as? UITextView, view.smartQuotesType != .no {
                        view.smartQuotesType = .no
                        view.smartDashesType = .no
                        view.reloadInputViews()
                    }
                }
            }
        }
    }
    #endif

    /// Asks VoiceOver to read `message` now.
    static func announce(_ message: String) {
        #if os(macOS)
        NSAccessibility.post(
            element: NSApp.mainWindow ?? NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
        #else
        var announcement = AttributedString(message)
        announcement.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(announcement).post()
        #endif
    }

    /// Whether the user asked for more contrast in Accessibility settings.
    static var increasesContrast: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        #else
        UIAccessibility.isDarkerSystemColorsEnabled
        #endif
    }
}

extension View {
    /// A button that reads as a link: AppKit's link style on the Mac, borderless elsewhere.
    @ViewBuilder func linkButtonStyle() -> some View {
        #if os(macOS)
        buttonStyle(.link)
        #elseif os(iOS)
        // In a form, the whole row works.
        buttonStyle(.automatic)
        #else
        buttonStyle(.borderless)
        #endif
    }
}

extension View {
    /// Liquid Glass behind a floating panel. On Apple Vision Pro, the system's glass background.
    func panelGlass(in shape: some InsettableShape) -> some View {
        #if os(visionOS)
        glassBackgroundEffect(in: shape)
        #else
        glassEffect(.regular, in: shape)
        #endif
    }
}

#if !os(macOS)
extension View {
    /// The main action in a toolbar: tinted glass, or on Apple Vision Pro a bordered button.
    @ViewBuilder func prominentToolbarButton() -> some View {
        #if os(visionOS)
        buttonStyle(.borderedProminent)
        #else
        buttonStyle(.glassProminent)
        #endif
    }
}
#endif

extension View {
    /// The window's subtitle, where the platform shows one: not on Apple Vision Pro.
    @ViewBuilder func windowSubtitle(_ subtitle: String) -> some View {
        #if os(visionOS)
        self
        #else
        navigationSubtitle(subtitle)
        #endif
    }
}

#if os(macOS)
/// The background of text and rows. macOS tints it with the desktop picture in dark mode, as it
/// does the sidebar and toolbar, so nothing in the window looks gray beside the rest.
struct ContentBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .contentBackground
        view.blendingMode = .behindWindow
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
#else
struct ContentBackground: View {
    var body: some View {
        #if os(visionOS)
        Color.clear
        #else
        Color(.systemBackground)
        #endif
    }
}
#endif

extension EnvironmentValues {
    /// How much of a scrolling view's top and bottom bars cover.
    @Entry var barInsets = EdgeInsets()
}

/// Lets text or rows scroll under the bars above and below them, and tells them how much is
/// covered. UIKit views aren't told themselves once SwiftUI ignores the safe area on both edges.
struct UnderBars<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        #if os(macOS)
        content.ignoresSafeArea(.container, edges: .top)
        #else
        GeometryReader { geometry in
            content
                .environment(\.barInsets, EdgeInsets(top: geometry.safeAreaInsets.top, leading: 0, bottom: geometry.safeAreaInsets.bottom, trailing: 0))
                .ignoresSafeArea(.all, edges: .vertical)
        }
        #endif
    }
}

#if !os(macOS)
extension UIScrollView {
    /// Insets the content by what bars cover, keeping content that's at its top there.
    func setBarInsets(_ insets: EdgeInsets) {
        contentInsetAdjustmentBehavior = .never
        let new = UIEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0)
        guard contentInset != new else { return }
        let isAtTop = contentOffset.y <= -contentInset.top + 1
        contentInset = new
        verticalScrollIndicatorInsets = new
        if isAtTop { contentOffset.y = -new.top }
    }
}
#endif
