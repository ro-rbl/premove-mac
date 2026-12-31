import Testing
@testable import PremoveKit

/// What these pin down: the arithmetic behind the executor's 2pt tolerance must
/// not flatter it. Every test here names the mistake it would catch.

private func sample(_ bundleID: String, _ appName: String = "App",
                    target: Rect, actual: Rect) -> FidelitySample {
    FidelitySample(bundleID: bundleID, appName: appName, windowTitle: "w",
                   target: target, actual: actual)
}

private let unit = Rect(x: 100, y: 100, width: 800, height: 600)

@Test func aSizeOnlyMissIsNotReportedAsAPerfectPlacement() {
    // The failure this catches: comparing origins only. Finder answered a
    // requested height of 300 with 308 while landing the origin exactly, and a
    // position-only delta would score that 0.
    let s = sample("com.apple.finder", target: unit,
                   actual: Rect(x: 100, y: 100, width: 800, height: 608))
    #expect(s.worstSize == 8)
    #expect(s.worstPosition == 0)
}

@Test func positionAndSizeErrorAreKeptApartRatherThanCollapsedToOneNumber() {
    // They are different failures: a size quantised to a character cell is
    // cosmetic, a window 8pt from where it was asked for is the whole feature.
    // One combined number would let the first excuse the second.
    let s = sample("com.apple.terminal", target: unit,
                   actual: Rect(x: 103, y: 100, width: 807, height: 600))
    #expect(s.worstPosition == 3)
    #expect(s.worstSize == 7)
}

@Test func anAppIsScoredByItsWorstSampleNotItsLastOrItsAverage() {
    // A per-app verdict built from the mean, or from whatever came last, would
    // hide the one placement that missed — which is the only one that matters.
    let samples = [
        sample("com.apple.terminal", "Terminal", target: unit, actual: unit),
        sample("com.apple.terminal", "Terminal", target: unit,
               actual: Rect(x: 100, y: 100, width: 809, height: 600)),
        sample("com.apple.terminal", "Terminal", target: unit, actual: unit),
    ]
    let summary = FrameFidelity.summarize(samples)
    #expect(summary.count == 1)
    #expect(summary[0].samples == 3)
    #expect(summary[0].worstSize == 9)
}

@Test func appsAreRankedWorstFirstSoTheResistantOnesLeadTheReport() {
    let samples = [
        sample("com.apple.dock", "Dock", target: unit,
               actual: Rect(x: 101, y: 100, width: 800, height: 600)),
        sample("com.apple.terminal", "Terminal", target: unit,
               actual: Rect(x: 100, y: 100, width: 812, height: 600)),
        sample("com.apple.textedit", "TextEdit", target: unit, actual: unit),
    ]
    let ranked = FrameFidelity.summarize(samples).map(\.bundleID)
    #expect(ranked == ["com.apple.terminal", "com.apple.dock", "com.apple.textedit"])
}

@Test func theSuggestedToleranceIsExactlyTheSmallestOneThatAdmitsEverySample() {
    // The discriminating part is the second expectation: a tolerance one step
    // under must REJECT something. Without it, any large number passes.
    let samples = [
        sample("a", target: unit, actual: Rect(x: 100, y: 100, width: 803, height: 600)),
        sample("b", target: unit, actual: Rect(x: 101, y: 100, width: 800, height: 600)),
    ]
    let tolerance = FrameFidelity.smallestToleranceAdmittingEverySample(samples)
    #expect(tolerance == 3)
    for s in samples {
        #expect(FrameCheck.within(tolerance!, s.actual!, s.target))
    }
    #expect(samples.contains { !FrameCheck.within(tolerance! - 0.5, $0.actual!, $0.target) })
}

@Test func noSamplesYieldsNoToleranceRatherThanZero() {
    // Zero would read as "every app is exact" derived from nothing measured.
    #expect(FrameFidelity.smallestToleranceAdmittingEverySample([]) == nil)
}

@Test func aSampleWhoseReadBackFailedIsCountedAsUnmeasuredNotAsExact() {
    // nil actual means the window could not be read after the write. Scoring
    // that 0 would turn a blind write into the best result in the table.
    let s = FidelitySample(bundleID: "a", appName: "App", windowTitle: "w",
                           target: unit, actual: nil)
    #expect(s.worstPosition == nil)
    let summary = FrameFidelity.summarize([s])
    #expect(summary[0].unreadable == 1)
    #expect(summary[0].worstSize == nil)
}

// MARK: - Telling "the app cannot do that" apart from "the window missed"

@Test func aWindowThatCameBackBiggerInBothDimensionsIsReadAsAMinimumSizeRefusal() {
    // Measured: Chrome answered 400x300 with 500x375, Finder with 454x308.
    // Re-asking will never help, so this must not be reported the same way as a
    // window that drifted.
    let s = sample("com.google.chrome", target: Rect(x: 60, y: 60, width: 400, height: 300),
                   actual: Rect(x: 60, y: 60, width: 500, height: 375))
    #expect(s.sizeRefusal == .refusedToGoThatSmall)
}

@Test func aWindowThatCameBackSmallerInBothDimensionsIsReadAsAMaximumSizeRefusal() {
    let s = sample("a", target: Rect(x: 0, y: 0, width: 2000, height: 1500),
                   actual: Rect(x: 0, y: 0, width: 1440, height: 900))
    #expect(s.sizeRefusal == .refusedToGoThatBig)
}

@Test func aFrameHonouredExactlyIsNotDescribedAsARefusal() {
    #expect(sample("a", target: unit, actual: unit).sizeRefusal == nil)
}

@Test func aWindowWiderButShorterThanAskedIsAMissNotARefusal() {
    // The one that matters: a clamp is uniform. Something that overshot one
    // dimension and undershot the other is not the app declining a size, and
    // calling it a refusal would excuse a genuine placement failure.
    let s = sample("a", target: unit, actual: Rect(x: 100, y: 100, width: 820, height: 560))
    #expect(s.sizeRefusal == nil)
}

@Test func anUnreadableSampleIsNotClassifiedAsARefusalEither() {
    let s = FidelitySample(bundleID: "a", appName: "App", windowTitle: "w",
                           target: unit, actual: nil)
    #expect(s.sizeRefusal == nil)
}

// MARK: - What the restore report says about a miss

@Test func aClampedWindowIsExplainedAsTheAppRefusingRatherThanAsADriftedWindow() {
    // Measured: Chrome answered 400x300 with 500x375. Reported
    // as a bare "asked X, got Y" it reads as a restore that went wrong and
    // invites the user to re-run it, which cannot ever help.
    let text = FrameFidelity.explainMiss(target: Rect(x: 60, y: 60, width: 400, height: 300),
                                         actual: Rect(x: 60, y: 60, width: 500, height: 375))
    #expect(text.contains("will not go that small"))
    #expect(text.contains("as close as it can get"))
}

@Test func aWindowThatSimplyMissedIsNotExcusedAsARefusal() {
    // Terminal quantises to character cells: asked 800x600 it produced 797x604
    // — narrower AND taller, so nothing was refused. Saying the app "will not"
    // here would explain away a real miss.
    let text = FrameFidelity.explainMiss(target: Rect(x: 100, y: 100, width: 800, height: 600),
                                         actual: Rect(x: 100, y: 100, width: 797, height: 604))
    #expect(!text.contains("will not"))
    #expect(text.contains("797"))
}

@Test func everyExplanationCarriesBothFramesSoTheNumbersAreNeverLost() {
    let text = FrameFidelity.explainMiss(target: Rect(x: 0, y: 0, width: 800, height: 600),
                                         actual: Rect(x: 0, y: 0, width: 810, height: 600))
    #expect(text.contains("800"))
    #expect(text.contains("810"))
}
