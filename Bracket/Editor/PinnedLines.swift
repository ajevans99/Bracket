import BracketCore
import SwiftUI

/// A line that stays at the top of the editor, as it's shown.
struct PinnedRow: Identifiable, Hashable {
    /// Where the line starts, in UTF-16 units.
    var id: Int
    var line: Int
    var text: String
    /// Which of an array's values is under it.
    var position: String?
}

/// The lines whose keys lead to what's at the top of the editor, under its bars.
struct PinnedLines: View {
    static let limit = 4
    /// What a text view puts before its text.
    private static let padding: CGFloat = 5

    var model: EditorModel
    var showsLineNumbers = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !model.pinned.isEmpty {
            VStack(spacing: 0) {
                ForEach(model.pinned) { row in
                    Button {
                        model.show(NSRange(location: row.id, length: 0), selects: false)
                    } label: {
                        label(row)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows this line")
                }
            }
            .padding(.bottom, 2)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Pinned lines")
        }
    }

    private func label(_ row: PinnedRow) -> some View {
        HStack(spacing: 0) {
            Text(showsLineNumbers ? String(row.line) : "")
                .font(Font(EditorGutter.font(for: CodeEditor.font)))
                .foregroundStyle(.tertiary)
                .padding(.trailing, EditorGutter.margin + EditorGutter.controlWidth)
                .frame(width: model.gutterWidth, alignment: .trailing)
            Text(JSONPalette.highlighted(row.text))
                .font(Font(CodeEditor.font))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.leading, Self.padding)
            if let position = row.position {
                Text(position)
                    .font(.system(size: (CodeEditor.font.pointSize * 0.88).rounded()))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .layoutPriority(1)
                    .padding(.leading, 12)
            }
            Spacer(minLength: 8)
        }
        .frame(height: EditorGutter.lineHeight(CodeEditor.font))
        .contentShape(.rect)
    }
}
