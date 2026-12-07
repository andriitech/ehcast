import AppKit
import SwiftUI

/// Never key or main, so `InjectionTarget.current()` keeps resolving the app being typed in.
final class SnippetSuggestionPanel: NSPanel {
    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .palette
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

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
        let (panel, host) = surface(showing: list)
        let size = host.fittingSize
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

    /// The listener resets its buffer on any mouse-down, a click on a row included.
    func contains(_ screenPoint: CGPoint) -> Bool {
        guard let panel, panel.isVisible else { return false }
        return panel.frame.contains(screenPoint)
    }

    private func surface(
        showing list: SnippetSuggestionList
    ) -> (SnippetSuggestionPanel, NSHostingView<SnippetSuggestionList>) {
        if let panel, let host {
            host.rootView = list
            return (panel, host)
        }
        let panel = SnippetSuggestionPanel()
        let host = NSHostingView(rootView: list)
        // The presenter sizes and places the panel, so the host must never resize it from under us.
        host.sizingOptions = []
        panel.contentView = host
        self.panel = panel
        self.host = host
        return (panel, host)
    }
}
