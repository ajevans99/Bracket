import BracketCore
import SwiftUI

/// Text too big to edit as text, shown a screenful at a time. Long lines are wrapped.
struct TextReader: View {
    var source: SourceText
    @State private var lines: ReaderLines?
    @State private var columns = 0

    #if os(macOS)
    nonisolated private static let fontSize: CGFloat = 12
    #else
    nonisolated private static let fontSize: CGFloat = 13
    #endif

    private struct Load: Hashable {
        var source: Int
        var columns: Int
        var appearance = 0
    }

    var body: some View {
        ZStack {
            if let lines {
                UnderBars {
                    RowList(
                        count: lines.count, rowHeight: Self.fontSize * 1.5,
                        version: AnyHashable(Load(source: lines.source.count, columns: lines.columns, appearance: Appearance.shared.version)),
                        isSelectable: false
                    ) { row, _ in
                        ReaderRow(lines: lines, row: row, fontSize: Self.fontSize)
                    }
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: Int.self) {
            max(Int(($0.size.width - 100) / (Self.fontSize * 0.62)), 20)
        } action: {
            columns = $0
        }
        .task(id: Load(source: source.count, columns: columns)) {
            guard columns > 0 else { return }
            // Wait for a window being resized to settle.
            if lines != nil { guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return } }
            let made = await ReaderLines.make(source, columns: columns)
            if !Task.isCancelled { lines = made }
        }
    }
}

private struct ReaderRow: View {
    var lines: ReaderLines
    var row: Int
    var fontSize: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: lines.number(row).map(String.init) ?? "")
                .font(.system(size: fontSize * 0.85).monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 64, alignment: .trailing)
            Text(lines.highlighted(row))
                .font(.system(size: fontSize, design: .monospaced))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity)
        .clipped()
    }
}

/// Where each row of wrapped text starts.
nonisolated struct ReaderLines: Sendable {
    let source: SourceText
    let columns: Int
    /// Offsets of rows. The top bit marks one that continues the line before.
    private let starts: [UInt32]
    /// Whether each row starts inside a string that was split to wrap it.
    private let startsInString: [Bool]
    /// The number of the line that every 1,024th row is on.
    private let numbers: [Int]
    private static let continues = UInt32(1) << 31

    var count: Int { starts.count }

    @concurrent
    static func make(_ source: SourceText, columns: Int) async -> ReaderLines { ReaderLines(source, columns: columns) }

    private init(_ source: SourceText, columns: Int) {
        self.source = source
        self.columns = columns
        var starts: [UInt32] = []
        var startsInString: [Bool] = []
        var numbers: [Int] = []
        var line = 1
        var isInString = false
        var isEscaped = false
        func add(_ offset: Int, isContinued: Bool) {
            startsInString.append(isInString)
            if starts.count % 1_024 == 0 { numbers.append(line) }
            starts.append(UInt32(truncatingIfNeeded: offset) & ~Self.continues | (isContinued ? Self.continues : 0))
        }
        source.bytes.withUnsafeBufferPointer { bytes in
            add(0, isContinued: false)
            var start = 0
            for index in bytes.indices {
                let byte = bytes[index]
                if byte == UInt8(ascii: "\n") {
                    line += 1
                    start = index + 1
                    isInString = false
                    isEscaped = false
                    add(start, isContinued: false)
                    continue
                }
                // Not between a backslash and what it escapes, or inside a character.
                if index - start >= columns, !isEscaped, byte & 0xC0 != 0x80 {
                    start = index
                    add(start, isContinued: true)
                }
                if isEscaped {
                    isEscaped = false
                } else if byte == UInt8(ascii: "\"") {
                    isInString.toggle()
                } else if byte == UInt8(ascii: "\\") {
                    isEscaped = isInString
                }
            }
        }
        self.starts = starts
        self.startsInString = startsInString
        self.numbers = numbers
    }

    /// A row with its colors. The rows beside it in the same line settle what's split between them.
    @MainActor func highlighted(_ row: Int) -> AttributedString {
        let before = continues(row) ? row - 1 : row
        let previous = before < row ? text(before) : ""
        let current = text(row)
        let next = row + 1 < count && continues(row + 1) ? text(row + 1) : ""
        return JSONPalette.highlighted(
            previous + current + next, showing: NSRange(location: previous.utf16.count, length: current.utf16.count), startsInString: startsInString[before])
    }

    private func continues(_ row: Int) -> Bool { starts[row] & Self.continues != 0 }

    private func text(_ row: Int) -> String {
        let start = Int(starts[row] & ~Self.continues)
        let end = row + 1 < starts.count ? Int(starts[row + 1] & ~Self.continues) : source.count
        return source.string(in: start..<end).trimmingCharacters(in: .newlines)
    }

    /// The line a row starts, or `nil` if it continues one.
    func number(_ row: Int) -> Int? {
        guard !continues(row) else { return nil }
        let block = row / 1_024 * 1_024
        return numbers[row / 1_024] + starts[block..<row + 1].dropFirst().count { $0 & Self.continues == 0 }
    }
}
