import SwiftUI
import UIKit

/// View JSON, Bracket's action in the share sheet. It shows JSON from another app and checks it, and never
/// saves or changes anything.
final class ViewerController: UIViewController {
    private let viewer = Viewer()

    override func viewDidLoad() {
        super.viewDidLoad()
        catchUp()
        let host = UIHostingController(rootView: ViewerView(viewer: viewer) { [weak self] in self?.close() })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        Task { await viewer.open(items) }
    }

    /// Takes on what's true in the app now. It may have changed since this process showed something else.
    private func catchUp() {
        SharedSettings.load()
        Appearance.readAgain()
        FolderAccess.shared.readAgain()
        SchemaDownloads.shared.readAgain()
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        // An app's windows take on its accent color, and an extension's don't.
        guard let accent = Bundle.main.object(forInfoDictionaryKey: "NSAccentColorName") as? String else { return }
        view.window?.tintColor = UIColor(named: accent)
    }

    private func close() {
        viewer.close()
        extensionContext?.completeRequest(returningItems: nil)
    }
}
