import Foundation

/// Switches read from launch arguments, for screenshots and tests. All default to normal behavior.
enum LaunchOptions {
    private static var defaults: UserDefaults { .standard }

    /// `-BracketMode text|tree|outline` opens documents that way.
    static var mode: DocumentSession.Mode? { defaults.string(forKey: "BracketMode").flatMap(DocumentSession.Mode.init) }

    /// `-BracketInspector YES` opens documents with the inspector showing.
    static var showsInspector: Bool { defaults.bool(forKey: "BracketInspector") }

    /// `-BracketOpenSample YES` opens the sample at launch.
    static var opensSample: Bool { defaults.bool(forKey: "BracketOpenSample") }

    /// `-BracketShow palette|navigator|draft|settings|schema|compare` shows that with the sample.
    static var initialPane: String? { defaults.string(forKey: "BracketShow") }
}
