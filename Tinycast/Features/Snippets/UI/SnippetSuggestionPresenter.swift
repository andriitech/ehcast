import AppKit
import SwiftUI

/// Shows one suggestion list at a caret, reusing a single panel across every show.
@MainActor
final class SnippetSuggestionPresenter {
    private var panel: SnippetSuggestionPanel?
    private var host: NSHostingView<SnippetSuggestionList>?

    var isShowing: Bool { panel?.isVisible ?? false }

    /// `caret` is in AppKit global coordinates; a caret on no screen shows nothing.
    func show(
        rows: [SnippetSuggestionList.Row], highlight: Int, caret: CGRect, metrics: InterfaceMetrics,
        onPick: @escaping (Int) -> Void
    ) {
        let screens = NSScreen.screens.map {
            SnippetSuggestionPlacement.Screen(frame: $0.frame, visibleFrame: $0.visibleFrame)
        }
        guard !rows.isEmpty,
            let visibleFrame = SnippetSuggestionPlacement.visibleFrame(for: caret, screens: screens)
        else {
            hide()
            return
        }
        let list = SnippetSuggestionList(
            rows: rows, highlight: highlight, metrics: metrics, onPick: onPick)
        let panel = surface(showing: list)
        let size = SnippetSuggestionList.size(rowCount: rows.count, metrics: metrics)
        let origin = SnippetSuggestionPlacement.origin(
            caret: caret, panel: size, visibleFrame: visibleFrame, gap: metrics.spacing.xs)
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        panel.invalidateShadow()
        // A panel still fading out is brought back rather than faded in again.
        if panel.isVisible {
            panel.cancelFade()
        } else {
            panel.fadeIn(duration: Theme.Duration.enter) { panel.orderFrontRegardless() }
        }
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        panel.fadeOut(duration: Theme.Duration.exit)
    }

    /// Drops the panel and its view at once, for a feature switched off rather than a list closed.
    func release() {
        panel?.orderOut(nil)
        panel = nil
        host = nil
    }

    /// The listener resets its buffer on any mouse-down, a click on a row included.
    func contains(_ screenPoint: CGPoint) -> Bool {
        guard let panel, panel.isVisible else { return false }
        return panel.frame.contains(screenPoint)
    }

    private func surface(showing list: SnippetSuggestionList) -> SnippetSuggestionPanel {
        if let panel, let host {
            host.rootView = list
            return panel
        }
        let panel = SnippetSuggestionPanel()
        let host = NSHostingView(rootView: list)
        // The presenter sizes and places the panel, so the host must never resize it from under us.
        host.sizingOptions = []
        panel.contentView = host
        self.panel = panel
        self.host = host
        return panel
    }
}
