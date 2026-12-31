import Testing
import Foundation
@testable import PremoveKit

private let target = Rect(x: 100, y: 50, width: 800, height: 600)
private let elsewhere = Rect(x: 0, y: 0, width: 640, height: 480)

/// A window on a fake clock: `frame(secondsSinceLastWrite)` says what it
/// reports. Sleeping only moves the clock.
private final class FakeWindow {
    var clock: TimeInterval = 0
    var writes = 0
    private var lastWrite: TimeInterval = 0
    let frame: (TimeInterval) -> Rect?
    init(_ frame: @escaping (TimeInterval) -> Rect?) { self.frame = frame }

    func settle() -> [Rect?] {
        FrameSettle.run(target: target, tolerance: 2,
                        write: { self.writes += 1; self.lastWrite = self.clock },
                        read: { self.frame(self.clock - self.lastWrite) },
                        sleep: { self.clock += $0 },
                        now: { Date(timeIntervalSinceReferenceDate: self.clock) })
    }
}

@Test func aFrameThatLandsAtOnceIsConfirmedWithoutTheOldFixedWait() {
    // A fixed sleep would wait 150ms per write whatever the window did.
    let window = FakeWindow { _ in target }
    let reads = window.settle()
    #expect(reads == [target])
    #expect(window.writes == 1)
    #expect(window.clock < 0.05, "waited \(window.clock)s for a frame that had landed")
}

@Test func aFrameAppliedLateIsWaitedForAndNotWrittenTwice() {
    // Apps that apply a frame after the write returns keep the whole budget.
    let window = FakeWindow { $0 >= 0.1 ? target : elsewhere }
    let reads = window.settle()
    #expect(reads == [target])
    #expect(window.writes == 1)
    #expect(window.clock >= 0.1 && window.clock < 0.15)
}

@Test func aFrameThatLandsThenSnapsBackIsNotCalledPlaced() {
    // One passing read is not enough: the app changed it again 10ms later.
    let window = FakeWindow { $0 < 0.01 ? target : elsewhere }
    let reads = window.settle()
    #expect(window.writes == 2, "written again after the frame did not hold")
    #expect(reads == [elsewhere, elsewhere], "only the last read of each write")
    #expect(FrameCheck.outcome(target: target, reads: reads, tolerance: 2) == .approximate(actual: elsewhere))
}

@Test func aFrameThatNeverLandsIsPolledForTheWholeBudgetEachWrite() {
    // An app that applies late gets the full 150ms.
    let window = FakeWindow { _ in elsewhere }
    let reads = window.settle()
    #expect(window.writes == 2)
    #expect(reads == [elsewhere, elsewhere])
    #expect(window.clock >= 0.3, "gave up after \(window.clock)s")
}

@Test func anUnreadableFrameIsReportedUnverifiable() {
    let window = FakeWindow { _ in nil }
    let reads = window.settle()
    #expect(window.writes == 2)
    #expect(FrameCheck.outcome(target: target, reads: reads, tolerance: 2) == .unverifiable)
}
