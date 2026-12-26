import BracketCore
import ImageIO
import SwiftUI

/// What's inside text that the schema says holds something else, ready to show.
nonisolated struct ContentPreview: Sendable {
    /// The text and what's in it.
    struct Source: Hashable, Sendable {
        var text: String
        var rule: ContentRule
    }

    enum Value: Sendable {
        case json(String)
        case text(String)
        case image(CGImage, width: Int, height: Int)
        case data
        /// Why Bracket can't decode it. Mistakes in the text are listed with the problems instead.
        case unreadable(String)
    }

    var value: Value
    var size = 0

    /// - Returns: `nil` if there's nothing to show that the text itself doesn't.
    @concurrent
    static func make(_ source: Source) async -> ContentPreview? {
        let rule = source.rule
        guard rule.isJSON || rule.isEncoded || rule.isImage else { return nil }
        do {
            let content = try EmbeddedContent(source.text, rule: rule)
            switch content.value {
            case .json(let tree):
                return ContentPreview(value: .json(JSONFormatter(style: .pretty(.twoSpaces)).string(tree, node: JSONTree.root)), size: content.size)
            case .text(let text): return rule.isEncoded ? ContentPreview(value: .text(text), size: content.size) : nil
            case .data(let data): return ContentPreview(value: image(data) ?? .data, size: content.size)
            }
        } catch {
            return error.isProblem ? nil : ContentPreview(value: .unreadable(error.message))
        }
    }

    /// Scaled down as it's read, so a big image doesn't take much memory.
    private static func image(_ data: Data) -> Value? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 800, kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return nil }
        return .image(
            image, width: properties[kCGImagePropertyPixelWidth] as? Int ?? image.width, height: properties[kCGImagePropertyPixelHeight] as? Int ?? image.height
        )
    }
}

struct ContentSection: View {
    var preview: ContentPreview
    private static let limit = 4_000

    var body: some View {
        Section("Embedded Content") {
            switch preview.value {
            case .json(let json):
                CodeText(shortened(json))
                copyButton(json)
            case .text(let text):
                Text(verbatim: shortened(text))
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                copyButton(text)
            case .image(let image, let width, let height):
                Image(decorative: image, scale: 2)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: min(CGFloat(width), 400), maxHeight: min(CGFloat(height), 200))
                    .frame(maxWidth: .infinity)
                LabeledContent("Dimensions", value: "\(width.formatted()) × \(height.formatted())")
                size
            case .data: size
            case .unreadable(let message): Text(message).foregroundStyle(.secondary)
            }
        }
    }

    private var size: some View { LabeledContent("Size", value: preview.size.formatted(.byteCount(style: .file))) }

    private func shortened(_ text: String) -> String { text.count > Self.limit ? text.prefix(Self.limit) + "…" : text }

    private func copyButton(_ text: String) -> some View {
        Button("Copy Content") { Platform.copy(text) }
            .linkButtonStyle()
    }
}
