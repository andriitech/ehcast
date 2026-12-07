import CoreGraphics

/// Where the suggestion list sits beside a caret, in AppKit's bottom-left global screen space.
enum SnippetSuggestionPlacement {
    struct Screen: Equatable, Sendable {
        let frame: CGRect
        let visibleFrame: CGRect
    }

    /// The visible frame of the screen holding the caret, else of the screen nearest to it.
    static func visibleFrame(for caret: CGRect, screens: [Screen]) -> CGRect? {
        let center = CGPoint(x: caret.midX, y: caret.midY)
        if let holding = screens.first(where: { $0.frame.contains(center) }) {
            return holding.visibleFrame
        }
        let nearest = screens.min {
            distance(from: center, to: $0.frame) < distance(from: center, to: $1.frame)
        }
        return nearest?.visibleFrame
    }

    /// Below the caret line, above it when below is short, then kept inside `visibleFrame`.
    static func origin(
        caret: CGRect, panel: CGSize, visibleFrame: CGRect, gap: CGFloat
    ) -> CGPoint {
        let roomBelow = caret.minY - gap - visibleFrame.minY
        let roomAbove = visibleFrame.maxY - (caret.maxY + gap)
        let staysBelow = panel.height <= roomBelow || roomBelow >= roomAbove
        let y = staysBelow ? caret.minY - gap - panel.height : caret.maxY + gap
        // Each clamp's last bound wins when the panel outsizes the screen: leading edge and top.
        let x = max(min(caret.minX, visibleFrame.maxX - panel.width), visibleFrame.minX)
        let clampedY = min(max(y, visibleFrame.minY), visibleFrame.maxY - panel.height)
        return CGPoint(x: x, y: clampedY)
    }

    private static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
}
