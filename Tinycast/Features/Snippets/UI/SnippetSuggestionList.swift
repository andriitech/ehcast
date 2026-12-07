import SwiftUI

/// The suggestion rows; keys arrive through the tap, so a click is the only input handled here.
struct SnippetSuggestionList: View {
    struct Row: Equatable, Sendable {
        /// The first line of the raw text, tokens as written: the template engine never runs here.
        let preview: String
        let name: String
        let keyword: String

        /// At most this many characters can still read as one glyph, which covers a kaomoji.
        private static let glyphMaximumLength = 16

        /// An emoji, a symbol or a kaomoji: short, and made more of marks than of letters.
        var isGlyph: Bool {
            let text = preview.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, text.count <= Self.glyphMaximumLength else { return false }
            let letters = text.count(where: { $0.isLetter || $0.isNumber })
            return letters * 2 < text.count
        }

        var hasPreview: Bool { !preview.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    let rows: [Row]
    let highlight: Int
    let metrics: InterfaceMetrics
    let onPick: (Int) -> Void

    /// Stated, not measured: a host with empty `sizingOptions` reports a zero `fittingSize`.
    static func size(rowCount: Int, metrics: InterfaceMetrics) -> CGSize {
        let rows = CGFloat(rowCount)
        let spacing = CGFloat(max(rowCount - 1, 0)) * metrics.size.menuRowSpacing
        let height = rows * rowHeight(metrics) + spacing + metrics.spacing.sm * 2
        return CGSize(width: metrics.size.menuWidth, height: height)
    }

    /// Fixed, so a glyph row and a text row share one pitch.
    static func rowHeight(_ metrics: InterfaceMetrics) -> CGFloat {
        metrics.size.menuRowHeight + metrics.spacing.md
    }

    var body: some View {
        VStack(spacing: metrics.size.menuRowSpacing) {
            ForEach(rows.indices, id: \.self) { index in
                SuggestionRow(row: rows[index], isHighlighted: index == highlight) {
                    onPick(index)
                }
            }
        }
        // `sm`, so `menuRow` sits concentric inside `menuPanel`.
        .padding(metrics.spacing.sm)
        .frame(width: metrics.size.menuWidth)
        .background(Theme.Colors.panelScrim)
        .background(GlassEffectView())
        .clipShape(RoundedRectangle(cornerRadius: metrics.radius.menuPanel, style: .continuous))
        .environment(\.metrics, metrics)
        .motionScope()
    }
}

private struct SuggestionRow: View {
    let row: SnippetSuggestionList.Row
    let isHighlighted: Bool
    let onPick: () -> Void
    @State private var hovered = false
    @Environment(\.metrics) private var metrics

    private var height: CGFloat { SnippetSuggestionList.rowHeight(metrics) }

    var body: some View {
        Button(action: onPick) {
            HStack(spacing: metrics.spacing.md) {
                VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                    SuggestionPreview(row: row)
                    if row.hasPreview {
                        Text(verbatim: row.name)
                            .font(metrics.typography.keyCap)
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: metrics.spacing.sm)
                Text(verbatim: row.keyword)
                    .font(metrics.typography.menuShortcut)
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, metrics.spacing.md)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: metrics.radius.menuRow, style: .continuous)
                    .fill(fill))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(Text(verbatim: row.name))
        .accessibilityValue(Text(verbatim: row.keyword))
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }

    private var fill: Color {
        if isHighlighted { return Theme.Colors.selection }
        return hovered ? Theme.Colors.rowHover : .clear
    }
}

/// A blank first line leaves the name to stand in for it.
private struct SuggestionPreview: View {
    let row: SnippetSuggestionList.Row
    @Environment(\.metrics) private var metrics

    var body: some View {
        if !row.hasPreview {
            Text(verbatim: row.name)
                .font(metrics.typography.menuRow)
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(1)
        } else {
            Text(verbatim: row.preview)
                .font(row.isGlyph ? .system(size: metrics.size.menuIcon) : metrics.typography.menuRow)
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}
