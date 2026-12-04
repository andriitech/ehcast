import Foundation
import Testing

@testable import Tinycast

@MainActor
struct RoomSessionTests {
    @Test(.timeLimit(.minutes(1)))
    func aLoadReadsUntilTheDeskLandsWithItsParkedWindowsAfterTheVisibleOnes() async {
        let sweeper = Sweeper(results: [
            [WindowRoomTests.live(0, "com.example.a", id: 5), WindowRoomTests.live(1, "com.example.b")]
        ])
        let session = RoomSession(sweepOperation: sweeper.sweep)
        var landings = 0
        session.load(parked: { [5] }) { landings += 1 }
        #expect(!session.isLoaded)
        await loaded(session)
        #expect(session.pickable.map(\.handle) == [1, 0])
        #expect(landings == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aLoadWhileOneIsInFlightOrLandedReadsNothingMore() async {
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let sweeper = Sweeper(
            results: [[WindowRoomTests.live(0, "com.example.a")]], firstStarted: started.continuation,
            firstRelease: release.stream)
        let session = RoomSession(sweepOperation: sweeper.sweep)
        session.load(parked: { [] })
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()

        session.load(parked: { [] })
        release.continuation.finish()
        await loaded(session)
        session.load(parked: { [] })
        #expect(sweeper.calls == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aResetDropsTheReadInFlightSoTheNextLoadWins() async {
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let sweeper = Sweeper(
            results: [
                [WindowRoomTests.live(0, "com.example.a", title: "Stale")],
                [WindowRoomTests.live(0, "com.example.a", title: "Fresh")]
            ], firstStarted: started.continuation, firstRelease: release.stream)
        let session = RoomSession(sweepOperation: sweeper.sweep)
        var staleLandings = 0
        session.load(parked: { [] }) { staleLandings += 1 }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()

        session.reset()
        release.continuation.finish()
        session.load(parked: { [] })
        await loaded(session)
        #expect(session.pickable.map(\.title) == ["Fresh"])
        #expect(staleLandings == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCancelledLoadKeepsThePickAndLetsTheNextOpenReadAgain() async {
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let sweeper = Sweeper(
            results: [[], [WindowRoomTests.live(0, "com.example.a")]], firstStarted: started.continuation,
            firstRelease: release.stream)
        let session = RoomSession(sweepOperation: sweeper.sweep)
        session.beginPicking(named: "Work", editing: nil, picked: [.window(handle: 0)])
        session.load(parked: { [] })
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()

        session.cancelLoad()
        release.continuation.finish()
        #expect(!session.isLoaded)
        #expect(session.roomName == "Work")
        session.load(parked: { [] })
        await loaded(session)
        #expect(session.pickable.count == 1)
        #expect(sweeper.calls == 2)
    }

    private func loaded(_ session: RoomSession) async {
        for await isLoaded in Observations({ @MainActor in session.isLoaded }) where isLoaded {
            break
        }
    }

    /// The first sweep can be held open, so a test can supersede or cancel it mid-read.
    @MainActor
    private final class Sweeper {
        /// One desk per call, in order.
        private let results: [[RoomLiveWindow]]
        private let firstStarted: AsyncStream<Void>.Continuation?
        private let firstRelease: AsyncStream<Void>?
        private(set) var calls = 0

        init(
            results: [[RoomLiveWindow]], firstStarted: AsyncStream<Void>.Continuation? = nil,
            firstRelease: AsyncStream<Void>? = nil
        ) {
            self.results = results
            self.firstStarted = firstStarted
            self.firstRelease = firstRelease
        }

        func sweep() async -> RoomWindowSweep.Snapshot {
            calls += 1
            let invocation = calls
            if invocation == 1, let firstRelease {
                firstStarted?.yield()
                firstStarted?.finish()
                var iterator = firstRelease.makeAsyncIterator()
                _ = await iterator.next()
            }
            return RoomWindowSweep.Snapshot(screens: [], windows: results[invocation - 1], elements: [:])
        }
    }
}
