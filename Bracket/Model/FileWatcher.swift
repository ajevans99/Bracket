import Foundation
import Synchronization

/// Says when another app, or another window, changes, moves or deletes a file.
nonisolated final class FileWatcher: NSObject, NSFilePresenter, Sendable {
    enum Change: Sendable {
        case contents
        case moved(URL)
    }

    let presentedItemOperationQueue = OperationQueue.main
    private let url: Mutex<URL>
    private let onChange: @MainActor @Sendable (Change) -> Void

    init(url: URL, onChange: @escaping @MainActor @Sendable (Change) -> Void) {
        self.url = Mutex(url)
        self.onChange = onChange
        super.init()
        NSFileCoordinator.addFilePresenter(self)
    }

    var presentedItemURL: URL? { url.withLock { $0 } }

    func presentedItemDidChange() { report(.contents) }

    func presentedItemDidMove(to newURL: URL) {
        url.withLock { $0 = newURL }
        report(.moved(newURL))
    }

    func accommodatePresentedItemDeletion(completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
        completionHandler(nil)
        // The file is still there until this returns.
        report(.contents, after: .milliseconds(500))
    }

    private func report(_ change: Change, after delay: Duration = .zero) {
        let onChange = onChange
        Task { @MainActor in
            if delay > .zero { try? await Task.sleep(for: delay) }
            onChange(change)
        }
    }

    func stop() { NSFileCoordinator.removeFilePresenter(self) }
}
