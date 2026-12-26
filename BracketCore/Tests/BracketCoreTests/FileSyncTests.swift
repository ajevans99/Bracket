import BracketCore
import Testing

@Suite("A file that's edited here and elsewhere")
struct FileSyncTests {
    private let original = SourceText("{}")
    private let mine = SourceText("{\"mine\": 1}")
    private let theirs = SourceText("{\"theirs\": 1}")

    @Test("A change elsewhere is taken on when there are no edits")
    func reload() {
        var sync = FileSync(saved: original)
        #expect(sync.fileChanged(to: theirs, editing: original) == .reload)
        #expect(sync.canReplace(theirs))
        #expect(!sync.canReplace(original))
    }

    @Test("Hearing about our own save changes nothing, even after more typing")
    func ownSave() {
        var sync = FileSync(saved: original)
        sync.didSave(mine)
        #expect(sync.fileChanged(to: mine, editing: SourceText("{\"mine\": 12}")) == .unchanged)
    }

    @Test("Changes on both sides conflict until one is chosen")
    func conflict() {
        var sync = FileSync(saved: original)
        #expect(sync.fileChanged(to: theirs, editing: mine) == .conflict)
        #expect(!sync.canReplace(theirs))
        // Reported again, it's still a conflict.
        #expect(sync.fileChanged(to: theirs, editing: mine) == .conflict)
        sync.didSave(theirs)
        #expect(sync.canReplace(theirs))
    }

    @Test("The same change on both sides isn't a conflict")
    func sameChange() {
        var sync = FileSync(saved: original)
        #expect(sync.fileChanged(to: mine, editing: mine) == .unchanged)
        #expect(sync.canReplace(mine))
    }

    @Test("A change elsewhere that's taken back ends the conflict")
    func takenBack() {
        var sync = FileSync(saved: original)
        #expect(sync.fileChanged(to: theirs, editing: mine) == .conflict)
        #expect(sync.fileChanged(to: original, editing: mine) == .unchanged)
        #expect(sync.canReplace(original))
    }
}
