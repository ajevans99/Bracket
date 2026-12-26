import BracketCore
import SwiftUI

/// What's wrong at a place in the text, and what would fix it.
struct MarkList: View {
    var marks: [EditorMark]
    var fixes: (EditorMark) -> [Fix] = { _ in [] }
    var onFix: (Fix) -> Void = { _ in }
    private static let limit = 5
    #if os(macOS)
    private static let fixSpacing: CGFloat = 5
    #else
    // Far enough apart to tap.
    private static let fixSpacing: CGFloat = 13
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(marks.prefix(Self.limit).enumerated()), id: \.offset) { _, mark in
                Label {
                    VStack(alignment: .leading, spacing: Self.fixSpacing) {
                        Text(mark.message)
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(fixes(mark)) { fix in
                            Button(fix.title) { onFix(fix) }
                                .linkButtonStyle()
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                } icon: {
                    Image(systemName: mark.severity == .error ? "exclamationmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(Color(JSONPalette.color(for: mark.severity)))
                        .accessibilityLabel(mark.severity == .error ? "Problem" : "Warning")
                }
            }
            if marks.count > Self.limit {
                Text("And \((marks.count - Self.limit).formatted()) more")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

/// Shows what's wrong beside the text it's about, in one of the system's popovers. It never takes the
/// keyboard from the text.
final class MarkPopover: NSObject {
    /// Marks under the pointer or a finger, and the place to point at.
    struct Target: Equatable {
        var marks: [EditorMark]
        var rect: CGRect
    }

    private static let maximumSize = CGSize(width: 320, height: 400)
    private weak var view: PlatformView?
    private var shown: Target?
    private var next: Target?
    private var waiting: Task<Void, Never>?
    #if os(macOS)
    private var popover: NSPopover?
    #else
    private weak var controller: UIViewController?
    #endif

    private let fixes: (EditorMark) -> [Fix]
    private let apply: (Fix) -> Void

    init(view: PlatformView, fixes: @escaping (EditorMark) -> [Fix], apply: @escaping (Fix) -> Void) {
        self.view = view
        self.fixes = fixes
        self.apply = apply
    }

    private func list(_ target: Target) -> some View {
        MarkList(marks: target.marks, fixes: fixes) { [weak self] fix in
            self?.close()
            self?.apply(fix)
        }
        // The pointer can move to the popover to choose a fix.
        .onHover { [weak self] isOver in self?.point(at: isOver ? target : nil) }
    }

    /// The pointer is over a target, or none. It has to rest there, and can cross a gap on the way back.
    func point(at target: Target?) {
        guard target != next else { return }
        next = target
        waiting?.cancel()
        guard target != shown else { return }
        waiting = Task {
            guard (try? await Task.sleep(for: target == nil ? .milliseconds(300) : .milliseconds(350))) != nil else { return }
            show(target)
        }
    }

    func show(_ target: Target?, after delay: Duration = .zero) {
        waiting?.cancel()
        guard delay == .zero else {
            next = target
            waiting = Task {
                guard (try? await Task.sleep(for: delay)) != nil else { return }
                show(target)
            }
            return
        }
        next = target
        guard target != shown else { return }
        dismiss()
        guard let target, let view, view.window != nil else { return }
        present(target, from: view)
    }

    func close() {
        waiting?.cancel()
        next = nil
        dismiss()
    }

    #if os(macOS)
    private func present(_ target: Target, from view: NSView) {
        let hosting = NSHostingController(rootView: list(target))
        hosting.sizingOptions = []
        let popover = NSPopover()
        popover.contentViewController = hosting
        popover.contentSize = hosting.sizeThatFits(in: Self.maximumSize)
        popover.behavior = .applicationDefined
        // The text view is flipped, so this is above.
        popover.show(relativeTo: target.rect, of: view, preferredEdge: .minY)
        self.popover = popover
        shown = target
    }

    private func dismiss() {
        shown = nil
        popover?.close()
        popover = nil
    }
    #else
    private func present(_ target: Target, from view: UIView) {
        let presenter = sequence(first: view as UIResponder, next: \.next).lazy.compactMap { $0 as? UIViewController }.first
        // Under the inspector's sheet nothing else can be presented, and the inspector says the same.
        guard let presenter, sequence(first: presenter, next: \.parent).allSatisfy({ $0.presentedViewController == nil }) else { return }
        let hosting = UIHostingController(rootView: list(target))
        hosting.modalPresentationStyle = .popover
        hosting.preferredContentSize = hosting.sizeThatFits(in: Self.maximumSize)
        guard let popover = hosting.popoverPresentationController else { return }
        popover.delegate = self
        popover.sourceView = view
        popover.sourceRect = target.rect
        // Above, like the system's own, except where that would cover the document's title.
        let top = view.bounds.minY + ((view as? UIScrollView)?.adjustedContentInset.top ?? 0)
        popover.permittedArrowDirections = target.rect.minY - top < hosting.preferredContentSize.height + 16 ? .up : [.up, .down]
        // Typing and moving the insertion point go on working.
        popover.passthroughViews = [view]
        presenter.present(hosting, animated: true)
        controller = hosting
        shown = target
    }

    private func dismiss() {
        shown = nil
        controller?.dismiss(animated: true)
        controller = nil
    }
    #endif
}

#if os(macOS)
typealias PlatformView = NSView
#else
typealias PlatformView = UIView

extension MarkPopover: UIPopoverPresentationControllerDelegate {
    /// A popover on iPhone too, not a sheet.
    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        shown = nil
        next = nil
    }
}
#endif

extension EditorModel {
    /// The marks at a point in the text view.
    ///
    /// - Parameters:
    ///   - location: The character nearest the point.
    ///   - slop: How far from a mark still counts.
    ///   - rects: Where text is in the view, line by line.
    func marks(at point: CGPoint, near location: Int, slop: CGSize, rects: (NSRange) -> [CGRect]) -> MarkPopover.Target? {
        var target: MarkPopover.Target?
        for mark in marks {
            // At the end of the text, there may be no character to mark.
            let range = NSRange(location: mark.range.location, length: min(max(mark.range.length, 1), 2_000))
            guard location >= range.location - 1, location <= NSMaxRange(range) + 1 else { continue }
            guard let rect = rects(range).first(where: { $0.insetBy(dx: -slop.width, dy: -slop.height).contains(point) }) else { continue }
            if let smallest = target?.rect, smallest.width <= rect.width {
                target?.marks.append(mark)
            } else {
                target = MarkPopover.Target(marks: (target?.marks ?? []) + [mark], rect: rect)
            }
        }
        return target
    }

    /// The marks on a line, for its dot beside the line numbers.
    func marks(onLine line: NSRange, rects: (NSRange) -> [CGRect]) -> MarkPopover.Target? {
        let marks = marks.filter { NSLocationInRange($0.range.location, line) || $0.range.location == NSMaxRange(line) && line.length == 0 }
        guard let first = marks.first, let rect = rects(NSRange(location: first.range.location, length: max(first.range.length, 1))).first else { return nil }
        return MarkPopover.Target(marks: marks, rect: rect)
    }
}
