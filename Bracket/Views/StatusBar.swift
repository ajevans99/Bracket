import BracketCore
import SwiftUI

/// The status bar, or on iPhone the bottom toolbar with the same things in it.
struct DocumentStatus: ViewModifier {
    var session: DocumentSession
    var isCompact: Bool

    func body(content: Content) -> some View {
        #if os(iOS)
        if isCompact {
            content.toolbar {
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        session.showsNavigator = true
                    } label: {
                        StatusLabel(session: session, isInline: true)
                            .font(.subheadline)
                            .padding(.horizontal, 4)
                    }
                    .accessibilityHint("Shows problems, the schema, and contents.")
                }
                if session.needsValidation, !session.isReadOnly {
                    ToolbarSpacer(.fixed, placement: .bottomBar)
                    ToolbarItem(placement: .bottomBar) {
                        Button("Validate") { session.validate(isRequested: true) }
                    }
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                if session.canXRay {
                    ToolbarItem(placement: .bottomBar) { XRayButton(session: session) }
                }
                if session.subject == .document, session.mode == .tree, session.tree != nil {
                    DefaultToolbarItem(kind: .search, placement: .bottomBar)
                } else {
                    ToolbarItem(placement: .bottomBar) {
                        Button("Search", systemImage: "magnifyingglass") { session.startSearch() }
                    }
                }
            }
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) { StatusBar(session: session) }
        }
        #else
        content.safeAreaInset(edge: .bottom, spacing: 0) { StatusBar(session: session, opensNavigator: isCompact) }
        #endif
    }
}

/// Along the bottom of the document: whether it's valid, how much is in it, and where you are.
struct StatusBar: View {
    var session: DocumentSession
    /// Whether the status leads to what a sidebar would show, where there isn't one.
    var opensNavigator = false

    var body: some View {
        HStack(spacing: 14) {
            if opensNavigator {
                Button {
                    session.showsNavigator = true
                } label: {
                    StatusLabel(session: session)
                }
                .linkButtonStyle()
                .accessibilityHint("Shows problems, the schema, and contents.")
            } else {
                StatusLabel(session: session)
            }
            if session.needsValidation, !session.isReadOnly {
                Button("Validate") { session.validate(isRequested: true) }
                    .linkButtonStyle()
                    .help("Validate this document. It’s too big to validate as you type.")
            }
            Spacer(minLength: 8)
            if session.canXRay {
                XRayButton(session: session)
                    .labelStyle(.titleAndIcon)
            }
            if session.mode == .tree, session.subject == .document, let total = session.searchTotal {
                Text(total == 1 ? "1 match" : "\(total.formatted()) matches")
                    .help(total > JSONTree.searchLimit ? "Showing the first \(JSONTree.searchLimit.formatted())" : "")
            } else if let tree = session.tree {
                if session.mode == .summary, session.subject == .document, let summary = session.currentSummary?.summary {
                    Text("\(tree.count.formatted()) values in \(summary.places.count.formatted())\(summary.isComplete ? "" : "+") places")
                        .help(summary.isComplete ? "" : "Showing the first \(summary.places.count.formatted()) places")
                } else {
                    Text(tree.count == 1 ? "1 value" : "\(tree.count.formatted()) values")
                }
            }
            if let editor = session.editorShowing {
                Text("Line \(editor.line), column \(editor.column)")
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        #if os(visionOS)
        // The secondary style can't be read over a bar on glass, or caption text at arm's length.
        .font(.callout)
        .foregroundStyle(.white.opacity(0.7))
        .padding(.horizontal, 24)
        .frame(height: 40)
        #else
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 26)
        #endif
        .background(.bar)
        // In a stack of its own, because a divider follows the direction of the one it's in.
        .overlay(alignment: .top) { VStack(spacing: 0) { Divider() } }
    }

}

/// Whether the document is valid, or how many problems it has.
private struct StatusLabel: View {
    var session: DocumentSession
    /// Puts the symbol in the text. A bar on iPhone shows only the image of a button that has one.
    var isInline = false

    private struct Status {
        var title: String
        var symbol: String
        var color: Color?
    }

    var body: some View {
        Group {
            if session.isValidating, session.issueCount == 0, session.attached?.message == nil {
                if isInline {
                    Text("Validating…")
                } else {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Validating…")
                    }
                }
            } else if let status {
                if isInline {
                    Text("\(Text(Image(systemName: status.symbol)).foregroundStyle(status.color ?? .secondary)) \(status.title)")
                } else {
                    Label(status.title, systemImage: status.symbol)
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(status.color.map(AnyShapeStyle.init) ?? AnyShapeStyle(.foreground))
                }
            }
        }
        .lineLimit(1)
    }

    private var status: Status? {
        if let message = session.attached?.message, session.analysis.error == nil {
            // There isn't room for all of it on iPhone. The schema says what's wrong.
            return Status(
                title: isInline ? String(localized: "Schema problem") : message, symbol: "exclamationmark.triangle.fill",
                color: Color(JSONPalette.color(for: .warning)))
        }
        if session.issueCount > 0 {
            let severity: Issue.Severity = session.issues.contains { $0.severity == .error } ? .error : .warning
            return Status(title: problems, symbol: "exclamationmark.circle.fill", color: Color(JSONPalette.color(for: severity)))
        }
        if let dialect = session.uncheckedDialect { return Status(title: dialect, symbol: "exclamationmark.triangle") }
        if session.tree != nil, session.attached?.unavailable != nil, !session.needsValidation {
            return Status(
                title: isInline ? String(localized: "Matches saved copy") : String(localized: "Matches a saved copy of the schema"),
                symbol: "exclamationmark.triangle.fill", color: Color(JSONPalette.color(for: .warning)))
        }
        if session.tree != nil { return Status(title: validity, symbol: "checkmark.circle") }
        return session.analysis.isBlank ? Status(title: String(localized: "Empty"), symbol: "curlybraces") : nil
    }

    private var problems: String {
        session.issueCount == 1 ? String(localized: "1 problem") : String(localized: "\(session.issueCount.formatted()) problems")
    }

    private var validity: String {
        guard session.isSchema || session.attached != nil, !session.needsValidation else { return String(localized: "Valid JSON") }
        return session.isSchema ? String(localized: "Valid JSON Schema") : String(localized: "Matches schema")
    }
}
