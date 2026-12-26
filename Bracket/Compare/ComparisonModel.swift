import BracketCore
import Foundation
import Observation

/// A comparison's state: a document as it is in its window ("before") against another file
/// ("after").
@Observable
final class ComparisonModel: Identifiable {
    enum Source {
        case file(URL)
        case text(SourceText, name: String)
    }

    enum State {
        case comparing
        case ready(JSONComparison)
        case failed(String)
    }

    let id = UUID()
    let beforeName: String
    let afterName: String
    private(set) var state = State.comparing
    var selection: JSONComparison.Change.ID?
    @ObservationIgnored private let before: SourceText
    @ObservationIgnored private let after: Source
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Comparisons by window, for the window scene to find its model by ID.
    private static var models: [UUID: ComparisonModel] = [:]

    static func model(for id: UUID) -> ComparisonModel? { models[id] }

    init(before: SourceText, beforeName: String, after: Source) {
        self.before = before
        self.beforeName = beforeName
        self.after = after
        switch after {
        case .file(let url): afterName = url.lastPathComponent
        case .text(_, let name): afterName = name
        }
        Self.models[id] = self
    }

    var comparison: JSONComparison? {
        if case .ready(let comparison) = state { comparison } else { nil }
    }

    /// Starts comparing; does nothing if already started. Runs again after ``close()``, because a
    /// sheet can disappear and come back when it replaces another.
    func start() {
        Self.models[id] = self
        guard task == nil else { return }
        task = Task {
            let result = await Self.compare(before, beforeName: beforeName, after)
            guard !Task.isCancelled else { return }
            state = result
        }
    }

    func close() {
        if case .comparing = state {
            task?.cancel()
            task = nil
        }
        Self.models[id] = nil
    }

    @concurrent
    private static func compare(_ before: SourceText, beforeName: String, _ after: Source) async -> State {
        func parse(_ text: SourceText, _ name: String) throws -> JSONTree {
            do {
                return try JSONTree.parse(text)
            } catch let error as JSONSyntaxError {
                throw ComparisonError(message: String(localized: "“\(name)” isn’t valid JSON. Line \(error.line): \(error.message)"))
            }
        }
        do {
            let old = try parse(before, beforeName)
            let new: JSONTree
            switch after {
            case .text(let text, let name): new = try parse(text, name)
            case .file(let url):
                // A file picked in the document browser is readable only while its scope is open.
                let hasAccess = url.startAccessingSecurityScopedResource()
                defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
                guard let decoded = FileEncoding.decode(try Data(contentsOf: url)) else {
                    throw ComparisonError(message: String(localized: "“\(url.lastPathComponent)” isn’t UTF-8 or UTF-16 text."))
                }
                new = try parse(decoded.text, url.lastPathComponent)
            }
            return .ready(try JSONComparison(before: old, after: new))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    nonisolated private struct ComparisonError: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }
}
