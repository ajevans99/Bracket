import BracketCore
import SwiftUI

// A schema's other files: opening them, going to places in them, and downloading them.

extension DocumentSession {
    /// The files that the attached schema is in, or the document if it's a schema.
    var schemaFiles: SchemaFiles? { isSchema ? ownFiles : attached?.files }

    /// The schema that's showing in place of the document: the attached one, or another file it's in.
    var shownSchema: AttachedSchema? { related ?? attached }

    /// Every schema that's open here, as it is in Bracket.
    func openTrees() -> [String: JSONTree] {
        var trees: [String: JSONTree] = [:]
        // One whose file is gone is missing, unless what was changed in it isn't saved anywhere else.
        for schema in editors.values + [attached].compactMap(\.self) where schema.unavailable == nil || schema.hasUnsavedEdits {
            if let url = schema.url, let tree = schema.document?.main { trees[url.stableFilePath] = tree }
        }
        if isSchema, let fileURL, let tree { trees[fileURL.stableFilePath] = tree }
        return trees
    }

    func showSchemaFile(_ item: SchemaFiles.Item) {
        switch item.kind {
        case .file(let url): showSchema(in: url)
        case .download(let address): if let file = SchemaDownloads.shared.download(of: address)?.file { showSchema(in: file) }
        case .missing: break
        }
    }

    private func showSchema(in file: URL, at node: JSONTree.Node? = nil, arrival: Arrival = .jump) {
        if isSchema, file.stableFilePath == fileURL?.stableFilePath {
            subject = .document
            if let node { showInSchemaDocument(node, arrival) }
            return
        }
        if let attached, attached.url?.stableFilePath == file.stableFilePath {
            related = nil
        } else {
            related = editor(for: file)
        }
        subject = .schema
        if let node { shownSchema?.reveal(node, arrival: arrival) }
    }

    /// Shows a place in a schema, in whichever of its files that is.
    ///
    /// - Parameter source: The schema that `document` is of. `nil` when it's the document itself.
    func showSchema(at node: JSONTree.Node, in document: SchemaDocument, from source: AttachedSchema?) {
        let place = document.place(of: node)
        let file = place.part > 0 ? document.parts[place.part].file : nil
        guard place.part == 0 || file != nil else { return }
        // Text that's already there scrolls. Anything else comes in from the side.
        let isShowing = file == nil && (source == nil ? subject == .document : subject == .schema && source === shownSchema)
        let arrival = isShowing ? Arrival.scroll : .enter
        withAnimation(isShowing ? nil : Platform.arrival) {
            if let file {
                showSchema(in: file, at: place.node, arrival: arrival)
            } else if let source {
                related = source === attached ? nil : source
                subject = .schema
                source.reveal(place.node, arrival: arrival)
            } else {
                subject = .document
                showInSchemaDocument(place.node, arrival)
            }
        }
    }

    private func showInSchemaDocument(_ node: JSONTree.Node, _ arrival: Arrival) {
        guard mode == .text, !isReadOnlyText, isCurrent, let tree, node < tree.count else {
            if mode == .outline { outline?.reveal(node) } else { show(node) }
            return
        }
        editor.show(analysis.source.utf16Range(of: tree.nameRange(node)), selects: false, arrival: arrival)
    }

    /// Shows a rule in the schema.
    func showRule(at node: JSONTree.Node) {
        guard let attached, let document = attached.document else { return }
        schemaMode = .outline
        showSchema(at: node, in: document, from: attached)
    }

    func showRule(_ rule: Problem.Rule) {
        guard !rule.isStandard, let node = attached?.document?.node(of: rule) else { return }
        showRule(at: node)
    }

    // MARK: Definitions

    /// Whether a schema is showing.
    var isShowingSchema: Bool { subject == .schema || isSchema }

    /// Goes to what the reference at a place leads to.
    ///
    /// - Parameter location: A place in the text that's showing. `nil` for what's selected.
    func goToDefinition(at location: Int? = nil) {
        guard let (document, source, node) = schemaPlace(location) else { return Platform.beep() }
        let schema = document.schema(containing: node)
        if let target = document.target(of: schema) {
            // Another file opens the way this one is showing.
            if subject == .document { schemaMode = mode == .outline ? .outline : .text }
            showSchema(at: target, in: document, from: source)
        } else if let reason = document.whyUnresolved(schema) {
            notify(reason)
        } else {
            Platform.beep()
        }
    }

    /// Whether there's a reference at a place in the text that's showing, on its own line.
    func hasReference(at location: Int) -> Bool {
        guard let (document, _, node) = schemaPlace(location) else { return false }
        return document.isReference(node)
    }

    private func schemaPlace(_ location: Int?) -> (SchemaDocument, AttachedSchema?, JSONTree.Node)? {
        if subject == .schema {
            guard let schema = shownSchema, let document = schema.document else { return nil }
            if schemaMode == .outline, location == nil { return schema.outline?.selectedLine.map { (document, schema, $0.item.node) } }
            guard let editor = schema.editor, schema.isCurrent else { return nil }
            return (document, schema, document.main.node(containing: document.main.source.byteOffset(ofUTF16: location ?? editor.selectedRange.location)))
        }
        guard let document = analysis.schema, isCurrent else { return nil }
        if mode == .outline, location == nil { return outline?.selectedLine.map { (document, nil, $0.item.node) } }
        if let location { return (document, nil, document.main.node(containing: document.main.source.byteOffset(ofUTF16: location))) }
        return selection.map { (document, nil, $0) }
    }

    // MARK: Downloads

    /// The address on the web of a file that would settle an issue, to download it.
    func missingAddress(for issue: Issue) -> URL? {
        guard !isReadOnly, let rule = issue.problem?.rule, rule.keyword == "$ref" else { return nil }
        let missing =
            isSchema ? issue.node.flatMap { analysis.schema?.missingPart(at: $0) } : attached?.document.flatMap { $0.missingPart(at: $0.node(of: rule)) }
        if case .web(let address)? = missing { return address }
        return nil
    }

    /// Downloads a file that the schema needs, because someone chose to.
    func downloadSchemaFile(_ address: URL) {
        guard let files = schemaFiles else { return }
        Task {
            if let failure = await files.download(address) { notify(failure) }
        }
    }

    /// Downloads the schema that the document names, because someone chose to, and attaches it.
    func downloadNamedSchema(_ address: URL) {
        guard !isDownloadingSchema else { return }
        isDownloadingSchema = true
        Task {
            defer { isDownloadingSchema = false }
            // The schema is found once it's there.
            if let failure = await SchemaFiles.download(address, for: nil, SchemaReader(open: openTrees())) { notify(failure) }
        }
    }

    /// Downloads a schema that was downloaded before, for what's changed.
    func downloadAgain(_ address: URL) {
        Task {
            do {
                _ = try await SchemaDownloads.shared.fetch(address)
                NotificationCenter.default.post(name: .downloadsChanged, object: nil)
            } catch {
                notify(String(localized: "Couldn’t download “\(SchemaPart.name(of: address))”. \(error.localizedDescription)"))
            }
        }
    }
}
