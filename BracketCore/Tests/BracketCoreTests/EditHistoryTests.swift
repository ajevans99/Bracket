import BracketCore
import Foundation
import Testing

/// A text that's edited as a text view would, with its undo recorded.
@MainActor
private final class Editor {
    let history = EditHistory()
    let undoManager = UndoManager()
    private(set) var text: String

    init(_ text: String) {
        self.text = text
        undoManager.groupsByEvent = false
        history.undoManager = undoManager
        history.reset(text)
        history.revert = { [unowned self] in replace($0, with: $1) }
    }

    /// Returns whether the undo manager recorded a change.
    @discardableResult
    func replace(_ range: NSRange, with new: String, isComposing: Bool = false) -> Bool {
        text = (text as NSString).replacingCharacters(in: range, with: new)
        let length = new.utf16.count
        // In an app the undo manager makes a group for each event that has something to undo.
        let isEvent = !undoManager.isUndoing && !undoManager.isRedoing
        if isEvent { undoManager.beginUndoGrouping() }
        let isRecorded = history.record(
            text as NSString, range: NSRange(location: range.location, length: length), delta: length - range.length, isComposing: isComposing)
        if isEvent { undoManager.endUndoGrouping() }
        // An empty group.
        if isEvent, !isRecorded { undoManager.undoNestedGroup() }
        return isRecorded
    }

    @discardableResult
    func type(_ string: String, at location: Int) -> [Bool] {
        string.enumerated().map { replace(NSRange(location: location + $0, length: 0), with: String($1)) }
    }
}

@MainActor
struct EditHistoryTests {
    @Test func undoesARunOfTypingAtOnce() {
        let editor = Editor("[]")
        editor.type("12", at: 1)
        editor.undoManager.undo()
        #expect(editor.text == "[]")
        editor.undoManager.redo()
        #expect(editor.text == "[12]")
    }

    /// SwiftUI saves only when the undo manager records something, so the first key after a save
    /// has to, even in the middle of a run.
    @Test func recordsTypingAfterASave() {
        let editor = Editor("[]")
        #expect(editor.type("123", at: 1) == [true, false, false])
        editor.history.endStep()
        #expect(editor.type("45", at: 4) == [true, false])
    }

    @Test func undoesDeletingBackPastWhatWasTyped() {
        let editor = Editor("[10]")
        editor.type("5", at: 3)
        for location in [3, 2, 1] { editor.replace(NSRange(location: location, length: 1), with: "") }
        #expect(editor.text == "[]")
        editor.undoManager.undo()
        #expect(editor.text == "[10]")
    }

    @Test func keepsSeparateChangesApart() {
        let editor = Editor("{\"a\": 1, \"b\": 2}")
        editor.replace(NSRange(location: 6, length: 1), with: "3")
        editor.replace(NSRange(location: 14, length: 1), with: "4")
        editor.undoManager.undo()
        #expect(editor.text == "{\"a\": 3, \"b\": 2}")
        editor.undoManager.undo()
        #expect(editor.text == "{\"a\": 1, \"b\": 2}")
    }

    @Test func undoesComposedTextAtOnce() {
        let editor = Editor("\"\"")
        editor.replace(NSRange(location: 1, length: 0), with: "ni", isComposing: true)
        editor.replace(NSRange(location: 1, length: 2), with: "nihon", isComposing: true)
        editor.replace(NSRange(location: 1, length: 5), with: "日本")
        #expect(editor.text == "\"日本\"")
        editor.undoManager.undo()
        #expect(editor.text == "\"\"")
    }

    /// TextKit reports the line that an edit is in as what's new.
    @Test(
        arguments: [
            ("a: 1\nb: 2\n", "a: 1\nb: 23\n", 5, NSRange(location: 9, length: 1)), ("[11]", "[111]", 0, NSRange(location: 3, length: 1)),
            ("[111]", "[11]", 0, NSRange(location: 3, length: 0)), ("\u{1F600}!", "\u{1F601}!", 0, NSRange(location: 0, length: 2)),
        ])
    func recordsOnlyWhatChanged(_ old: String, _ new: String, _ line: Int, _ expected: NSRange) {
        let (history, undoManager) = (EditHistory(), UndoManager())
        history.undoManager = undoManager
        history.reset(old)
        var reverted: (range: NSRange, text: String)?
        history.revert = { reverted = ($0, $1) }
        let delta = new.utf16.count - old.utf16.count
        history.record(new as NSString, range: NSRange(location: line, length: new.utf16.count - line), delta: delta, isComposing: false)
        undoManager.undo()
        #expect(reverted?.range == expected)
        #expect(reverted.map { (new as NSString).replacingCharacters(in: $0.range, with: $0.text) } == old)
    }
}
