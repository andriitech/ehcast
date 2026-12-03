import AppKit
import Testing

@testable import Tinycast

/// The AX reads themselves need a granted desk; see window-rooms.md's manual sweep.
struct RoomWindowSweepTests {
    @Test
    func theWalkNeedsNoMainActorAndKeepsTheDisplaysItWasGiven() async {
        let screens = [
            WindowLayoutScreen(
                display: WindowLayoutDisplay(uuid: "built-in", name: "Built-in"),
                screen: WindowPlacementEngine.Screen(
                    id: 1, frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                    visibleFrame: CGRect(x: 0, y: 33, width: 1728, height: 1084)))
        ]
        let read = await Task.detached {
            let snapshot = RoomWindowSweep.walk([], screens: screens)
            return (snapshot.screens, snapshot.windows, snapshot.elements.isEmpty)
        }.value
        #expect(read.0 == screens)
        #expect(read.1.isEmpty)
        #expect(read.2)
    }

    @Test @MainActor
    func theOffMainSnapshotReadsTheSameDisplaysAsTheSynchronousOne() async {
        let offMain = await RoomWindowSweep.snapshotOffMain()
        let onMain = RoomWindowSweep.snapshot()
        #expect(offMain.screens == onMain.screens)
        #expect(offMain.elements.count == offMain.windows.count)
        #expect(offMain.windows.map(\.handle) == Array(offMain.windows.indices))
    }
}
