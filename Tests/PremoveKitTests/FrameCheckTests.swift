import Testing
@testable import PremoveKit

private let target = Rect(x: 100, y: 200, width: 800, height: 600)
private let exact = target
private let off = Rect(x: 300, y: 400, width: 500, height: 500)
private let nearlyExact = Rect(x: 101, y: 201, width: 799, height: 601)

@Test func everyCombinationOfReadsMapsToTheRightOutcome() {
    // Swift already guarantees a non-optional return, so checking only that
    // every combination produces an outcome would pass for any implementation
    // that compiles. Enumerate the combinations AND assert what each one must
    // produce.
    let good = exact, bad = off
    let cases: [(reads: [Rect?], expected: FrameOutcome)] = [
        ([],                  .unverifiable),
        ([nil],               .unverifiable),
        ([good],              .placed),
        ([bad],               .approximate(actual: bad)),
        ([nil, nil],          .unverifiable),
        ([nil, good],         .placed),
        ([nil, bad],          .approximate(actual: bad)),
        ([good, nil],         .placed),
        ([bad, nil],          .unverifiable),
        ([bad, good],         .placed),
        ([bad, bad],          .approximate(actual: bad)),
        ([good, good],        .placed),
        ([good, bad],         .placed),
    ]
    #expect(cases.count == 13)
    for (reads, expected) in cases {
        #expect(FrameCheck.outcome(target: target, reads: reads, tolerance: 2) == expected,
                "reads \(reads.map { $0 == nil ? "nil" : ($0! == good ? "good" : "bad") })")
    }
}

@Test func aReadWithinToleranceIsPlaced() {
    #expect(FrameCheck.outcome(target: target, reads: [exact], tolerance: 2) == .placed)
    #expect(FrameCheck.outcome(target: target, reads: [nearlyExact], tolerance: 2) == .placed)
    // Tolerance is honoured, not ignored.
    #expect(FrameCheck.outcome(target: target, reads: [nearlyExact], tolerance: 0.5) != .placed)
    // A later good read after a bad one still counts as placed.
    #expect(FrameCheck.outcome(target: target, reads: [off, exact], tolerance: 2) == .placed)
}

@Test func aMeasuredMissIsApproximateAndCarriesWhatWasSeen() {
    #expect(FrameCheck.outcome(target: target, reads: [off], tolerance: 2) == .approximate(actual: off))
    #expect(FrameCheck.outcome(target: target, reads: [off, off], tolerance: 2) == .approximate(actual: off))
}

@Test func theRegressionCase_outOfToleranceThenAFailedRead_isUnverifiableNotSilent() {
    // Read 1 succeeded out of tolerance, read 2 failed.
    // It must not be silent, and it must not claim `.approximate` either --
    // another write happened after read 1, so read 1 no longer describes the
    // window.
    let outcome = FrameCheck.outcome(target: target, reads: [off, nil], tolerance: 2)
    #expect(outcome == .unverifiable)
}

@Test func noSuccessfulReadIsUnverifiableNeverPlaced() {
    #expect(FrameCheck.outcome(target: target, reads: [], tolerance: 2) == .unverifiable)
    #expect(FrameCheck.outcome(target: target, reads: [nil], tolerance: 2) == .unverifiable)
    #expect(FrameCheck.outcome(target: target, reads: [nil, nil], tolerance: 2) == .unverifiable)
}
