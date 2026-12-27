import Foundation

/// Undo for a text view, kept by the document's undo manager. Bracket uses it on UIKit.
///
/// SwiftUI saves a document when its undo manager records a change. `UITextView` records changes
/// with a private one, whatever its `undoManager` returns, so typing would never be saved.
@MainActor
public final class EditHistory {
    /// One change to undo: what was there, and how much text took its place.
    private final class Step {
        var location: Int
        var oldText: String
        var newLength: Int
        var time = ContinuousClock.now

        init(location: Int, oldText: String, newLength: Int) {
            self.location = location
            self.oldText = oldText
            self.newLength = newLength
        }
    }

    /// The document's.
    public weak var undoManager: UndoManager?
    /// Puts text back. Doing so is a change as well, which is what Redo reverts.
    public var revert: ((NSRange, String) -> Void)?
    /// The text before the change being recorded. A text view reports only what replaced it.
    private let text = NSMutableString()
    /// The step that more typing adds to.
    private var openStep: Step?
    private var wasComposing = false

    public init() {}

    public func reset(_ newText: String) {
        undoManager?.removeAllActions(withTarget: self)
        text.setString(newText)
        openStep = nil
    }

    /// Makes the next change a step of its own. After a save, that's what marks the document as
    /// changed again.
    public func endStep() { openStep = nil }

    /// - Parameters:
    ///   - range: What's new in `newText`.
    ///   - delta: How much longer the text is.
    ///   - isComposing: Whether an input method is still composing the text.
    /// - Returns: Whether the undo manager has a new change, rather than more of the last one.
    @discardableResult
    public func record(_ newText: NSString, range: NSRange, delta: Int, isComposing: Bool) -> Bool {
        let range = changed(in: newText, range: range, delta: delta)
        let replaced = NSRange(location: range.location, length: range.length - delta)
        guard range.length > 0 || replaced.length > 0 else { return false }
        let oldText = text.substring(with: replaced)
        let inserted = newText.substring(with: range)
        text.replaceCharacters(in: replaced, with: inserted)

        let isReverting = undoManager?.isUndoing == true || undoManager?.isRedoing == true
        let isTyping = isComposing || wasComposing || (range.length <= 2 && replaced.length <= 2 && !inserted.contains(where: \.isNewline))
        wasComposing = isComposing
        if isTyping, !isReverting, let openStep, extend(openStep, replacing: replaced, oldText: oldText, newLength: range.length) { return false }

        let step = Step(location: range.location, oldText: oldText, newLength: range.length)
        openStep = isTyping && !isReverting ? step : nil
        undoManager?.registerUndo(withTarget: self) { history in
            history.openStep = nil
            history.revert?(NSRange(location: step.location, length: step.newLength), step.oldText)
        }
        if !isReverting { undoManager?.setActionName(String(localized: "Typing")) }
        return true
    }

    /// What's different in a range. TextKit reports the whole line that a change is in.
    private func changed(in newText: NSString, range: NSRange, delta: Int) -> NSRange {
        let shorter = min(range.length, range.length - delta)
        var start = 0
        while start < shorter, newText.character(at: range.location + start) == text.character(at: range.location + start) { start += 1 }
        var end = 0
        while end < shorter - start,
            newText.character(at: NSMaxRange(range) - 1 - end) == text.character(at: NSMaxRange(range) - delta - 1 - end)
        { end += 1 }
        // Not between the halves of a character.
        if start > 0, UTF16.isLeadSurrogate(newText.character(at: range.location + start - 1)) { start -= 1 }
        if end > 0, UTF16.isTrailSurrogate(newText.character(at: NSMaxRange(range) - end)) { end -= 1 }
        return NSRange(location: range.location + start, length: range.length - start - end)
    }

    /// Adds a change to a step if it continues it.
    private func extend(_ step: Step, replacing range: NSRange, oldText: String, newLength: Int) -> Bool {
        let now = ContinuousClock.now
        guard now - step.time < .seconds(2) else { return false }
        if range.location >= step.location, NSMaxRange(range) <= step.location + step.newLength {
            step.newLength += newLength - range.length
        } else if newLength == 0, NSMaxRange(range) == step.location {
            // Deleting back past where typing started.
            step.location = range.location
            step.oldText = oldText + step.oldText
        } else {
            return false
        }
        step.time = now
        return true
    }
}
