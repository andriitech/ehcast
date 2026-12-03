import AppKit
import SwiftUI
import Testing

@testable import Tinycast

@MainActor
struct DialogViewTests {
    private let metrics = InterfaceSize.standard.metrics

    @Test func longCodeScrollsInsideACapInsteadOfPushingTheButtonsAway() {
        let short = height(code: "echo ok")
        let long = height(code: (0..<2_000).map { "line \($0)" }.joined(separator: "\n"))

        #expect(long > short)
        #expect(long <= short + metrics.size.dialogTextHeight)
    }

    private func height(code: String) -> CGFloat {
        let request = DialogRequest(
            title: "Deploy", message: "Are you sure you want to run this command?", code: code,
            symbol: nil,
            actions: [DialogAction(title: "Run"), DialogAction(title: "Cancel", role: .cancel)],
            defaultIndex: 1, cancelIndex: 1)
        let width = metrics.size.dialogWidth
        let view = DialogView(request: request, width: width, onChoose: { _ in })
            .environment(\.metrics, metrics)
        let hosting = NSHostingView(rootView: view)
        hosting.setFrameSize(NSSize(width: width, height: 0))
        return hosting.fittingSize.height
    }
}
