#if !os(macOS)
import SwiftUI
import UIKit

// Files opened from other apps, such as Files and Mail.
//
// SwiftUI opens one itself only when it launches Bracket. If Bracket is already running, its launch
// scene ignores the file, so this passes it on.

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard options.urlContexts.isEmpty, let scene = scene as? UIWindowScene else { return }
        DocumentOpener.connected(scene)
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        guard let url = contexts.first(where: { $0.url.isFileURL })?.url, let scene = scene as? UIWindowScene else { return }
        DocumentOpener.open(url, in: scene)
    }
}

/// Opens documents from places that SwiftUI doesn't open them from.
enum DocumentOpener {
    /// Files waiting for the windows they'll open in.
    private static var waiting: [URL] = []
    private static var opening: Task<Void, Never>?

    static func connected(_ scene: UIWindowScene) {
        guard !waiting.isEmpty else { return }
        open(waiting.removeFirst(), in: scene)
    }

    /// Saves text as a new document in Bracket's folder, and opens it.
    static func open(newDocumentWith text: String) throws {
        let name = String(localized: "Untitled")
        let folder = URL.documentsDirectory
        let names = ["\(name).json"] + (2...1_000).map { "\(name) \($0).json" }
        let url = names.lazy.map { folder.appending(path: $0) }.first { !FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
        guard let url else { throw CocoaError(.fileWriteFileExists) }
        try Data(text.utf8).write(to: url, options: .withoutOverwriting)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first {
            open(url, in: scene)
        } else {
            waiting.append(url)
        }
    }

    static func open(_ url: URL, in scene: UIWindowScene) {
        // One at a time: a document that's still opening or closing can't be replaced.
        opening = Task { [previous = opening] in
            await previous?.value
            guard await wait(until: { scene.documentController != nil }), let controller = scene.documentController else { return }
            if let document = controller.document {
                guard document.fileURL.stableFilePath != url.stableFilePath else { return }
                guard let back = controller.navigationItem.backAction else {
                    // On Apple Vision Pro, a window keeps its document.
                    waiting.append(url)
                    UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest())
                    return
                }
                // Goes back first, which saves the document. Otherwise SwiftUI stacks the new one on
                // top of it, under the old title.
                for window in scene.windows { window.rootViewController?.dismiss(animated: false) }
                back.performWithSender(nil, target: nil)
                // Its view has to go too, or it's used again and shows the old document.
                let views = controller.children.count
                guard await wait(until: { controller.document == nil && controller.children.count < views }) else { return }
            }
            // What the browser does when a file is chosen in it.
            let browser = controller.launchOptions.browserViewController
            let views = controller.children.count
            browser.delegate?.documentBrowser?(browser, didPickDocumentsAt: [url])
            _ = await wait { controller.document != nil && controller.children.count > views && controller.transitionCoordinator == nil }
        }
    }

    private static func wait(until condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }
}

extension UIWindowScene {
    fileprivate var documentController: UIDocumentViewController? {
        windows.lazy.compactMap { $0.rootViewController?.firstDescendant(UIDocumentViewController.self) }.first
    }
}

extension UIViewController {
    fileprivate func firstDescendant<Controller: UIViewController>(_ type: Controller.Type) -> Controller? {
        for child in children {
            if let found = child as? Controller ?? child.firstDescendant(type) { return found }
        }
        return nil
    }
}

/// Hides the navigation bar around the document when the document has its own.
///
/// When opening a file launches Bracket, SwiftUI puts the document in a navigation controller whose
/// bar repeats the title and Back button. Opened any other way, a document has no such bar.
struct OuterBarHider: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { HiderView() }
    func updateUIView(_ view: UIView, context: Context) {}

    private final class HiderView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            let controllers = sequence(first: self as UIResponder, next: \.next)
            let document = controllers.lazy.compactMap { $0 as? UIDocumentViewController }.first
            document?.navigationController?.setNavigationBarHidden(true, animated: false)
        }
    }
}
#endif
