import BracketCore
import Foundation
import SwiftUI

/// Values in the summary are all in the same font, so that those drawn on top of each other line up.
enum SummaryFont {
    #if os(macOS)
    static let size = 12.0
    #elseif os(visionOS)
    static let size = 16.0
    #else
    static let size = 14.0
    #endif
}

/// Values drawn on top of each other. What they have in common is sharp, and what they don't is a blur.
struct Exposure: View {
    var texts: [String]
    var color: Color
    @ScaledMetric(relativeTo: .body) private var fontSize = SummaryFont.size
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if contrast == .increased, let first = texts.first {
            // A blur can't have more contrast, so this is one of them, with what they share.
            Text(verbatim: first)
                .font(.system(size: fontSize, design: .monospaced))
                .foregroundStyle(color)
        } else {
            Canvas { context, size in
                let shared = texts.reduce(texts.first ?? "") { $0.commonPrefix(with: $1) }
                let rests = texts.map { String($0.dropFirst(shared.count)) }
                let room = Int(size.width / max(resolve("0", in: context).measure(in: size).width, 1))
                let prefix = resolve(Self.shortened(shared, to: room - min(rests.map(\.count).max() ?? 0, room / 2, 18)), in: context)
                let texts = rests.map { resolve($0, in: context) }
                context.draw(prefix, at: CGPoint(x: 0, y: size.height / 2), anchor: .leading)
                // Together as dark as one text, where they agree.
                context.opacity = 1 - pow(0.12, 1 / Double(max(texts.count, 1)))
                let start = prefix.measure(in: size).width
                for text in texts { context.draw(text, at: CGPoint(x: start, y: size.height / 2), anchor: .leading) }
            }
            .frame(height: fontSize * 1.5)
            .mask {
                // Fades out rather than ending at an edge.
                LinearGradient(stops: [.init(color: .black, location: 0.86), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing)
            }
        }
    }

    /// Cuts what's the same out of the middle, because what comes after it is what differs.
    private static func shortened(_ text: String, to length: Int) -> String {
        guard text.count > length else { return text }
        let end = 12
        return length > end + 6 ? "\(text.prefix(length - end - 1))…\(text.suffix(end))" : "…\(text.suffix(max(length - 1, 1)))"
    }

    private func resolve(_ text: String, in context: GraphicsContext) -> GraphicsContext.ResolvedText {
        context.resolve(Text(verbatim: text).font(.system(size: fontSize, design: .monospaced)).foregroundStyle(color))
    }
}

/// How values are spread out from the lowest to the highest.
struct Histogram: View {
    var bars: [Double]
    var color: Color

    var body: some View {
        Canvas { context, size in
            guard !bars.isEmpty else { return }
            let step = size.width / Double(bars.count)
            let gap = step > 4 ? 1.0 : 0.5
            for (index, bar) in bars.enumerated() {
                // Even one value among thousands shows.
                let height = bar > 0 ? max(bar * size.height, 1.5) : 0.5
                let rect = CGRect(x: Double(index) * step, y: size.height - height, width: max(step - gap, 0.5), height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: min(1, step / 4)), with: .color(color.opacity(bar > 0 ? 0.9 : 0.25)))
            }
        }
        .accessibilityHidden(true)
    }
}

/// How much of a whole each of a few values is.
struct Proportions: View {
    var counts: [Int]
    var total: Int
    var color: Color

    /// How strong the color of each part is, the biggest first.
    static func opacity(_ index: Int) -> Double { [0.9, 0.55, 0.35, 0.24][min(index, 3)] }

    var body: some View {
        Canvas { context, size in
            guard total > 0 else { return }
            context.clip(to: Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 3))
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(color.opacity(0.12)))
            var x = 0.0
            for (index, count) in counts.enumerated() {
                let width = max(size.width * Double(count) / Double(total), 2)
                context.fill(Path(CGRect(x: x, y: 0, width: max(width - 1, 1), height: size.height)), with: .color(color.opacity(Self.opacity(index))))
                x += width
            }
        }
        .accessibilityHidden(true)
    }
}
