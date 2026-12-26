/// Keeps text that's being edited and the file it's from in step, without either replacing changes
/// in the other.
public struct FileSync: Sendable {
    public enum Outcome: Sendable, Hashable {
        /// There's nothing to do.
        case unchanged
        /// Only the file changed, so its text replaces what's being edited.
        case reload
        /// Both changed.
        case conflict
    }

    /// The text last read from the file or written to it.
    public private(set) var saved: SourceText

    public init(saved: SourceText) { self.saved = saved }

    /// Call with the file's text when the file changes.
    public mutating func fileChanged(to text: SourceText, editing current: SourceText) -> Outcome {
        if text == saved { return .unchanged }
        if text == current {
            saved = text
            return .unchanged
        }
        guard current == saved else { return .conflict }
        saved = text
        return .reload
    }

    /// Whether writing over the file's text loses nothing.
    public func canReplace(_ text: SourceText) -> Bool { text == saved }

    /// Call when the text is written to the file, or when someone chooses to replace what's there.
    public mutating func didSave(_ text: SourceText) { saved = text }
}
