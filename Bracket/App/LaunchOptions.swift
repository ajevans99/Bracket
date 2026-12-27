import Foundation

/// Switches read from launch arguments, for screenshots and tests. All default to normal behavior.
enum LaunchOptions {
    nonisolated private static var defaults: UserDefaults { .standard }

    /// `-BracketMode text|tree|outline|summary` opens documents that way.
    static var mode: DocumentSession.Mode? { defaults.string(forKey: "BracketMode").flatMap(DocumentSession.Mode.init) }

    /// `-BracketInspector YES` opens documents with the inspector showing.
    static var showsInspector: Bool { defaults.bool(forKey: "BracketInspector") }

    /// `-BracketOpenSample YES` opens the sample at launch.
    static var opensSample: Bool { defaults.bool(forKey: "BracketOpenSample") }

    /// `-BracketSchema Name.json` attaches a schema that's beside the document.
    static var schemaName: String? { defaults.string(forKey: "BracketSchema") }

    /// `-BracketAsksForFolders YES` treats what's in Bracket's own folder like another app's, which
    /// needs permission. In the simulator, nothing else does.
    nonisolated static var asksForFolders: Bool { defaults.bool(forKey: "BracketAsksForFolders") }

    /// `-BracketShow palette|navigator|draft|settings|schema|compare|xray` shows that with the sample, and a
    /// JSON Pointer such as `/items/0` shows that value in the inspector.
    static var initialPane: String? { defaults.string(forKey: "BracketShow") }
}
