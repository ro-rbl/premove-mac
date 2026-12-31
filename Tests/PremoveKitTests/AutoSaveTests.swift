import Testing
@testable import PremoveKit

@Test func theFirstSnapshotIsAlwaysSaved() {
    #expect(AutoSave.decide(windows: 3, existing: nil, lowRunBefore: 0) == .save)
}

@Test func aSnapshotWithMostOfTheWindowsReplacesTheOldOne() {
    #expect(AutoSave.decide(windows: 40, existing: 47, lowRunBefore: 0) == .save)   // 85%
}

@Test func aMuchSmallerSnapshotIsKeptApartRatherThanReplacingAGoodOne() {
    // The shutdown snapshot can race apps already quitting; 10 of 47 must not
    // overwrite the layout the user needs after the update.
    #expect(AutoSave.decide(windows: 10, existing: 47, lowRunBefore: 0) == .partial)
    #expect(AutoSave.decide(windows: 10, existing: 47, lowRunBefore: 1) == .partial)
}

@Test func aSmallCountThatHoldsIsBelievedEventually() {
    // The user really did close most windows: after three low snapshots in a
    // row the small layout is the real one.
    #expect(AutoSave.decide(windows: 10, existing: 47, lowRunBefore: 2) == .save)
}

import Foundation

// After an update restarts the Mac, Premove launches at login and its timer
// would overwrite the pre-restart snapshot with the scrambled post-update
// layout — the one thing the user needs. A snapshot saved before this boot is
// left alone by the timer for a day.
@Test func theSnapshotFromBeforeTheRestartIsProtectedAfterBoot() {
    let boot = Date(timeIntervalSince1970: 1_000_000)
    let before = boot.addingTimeInterval(-60)
    #expect(AutoSave.timerMustNotOverwrite(savedAt: before, bootedAt: boot, now: boot.addingTimeInterval(600)))
    #expect(AutoSave.timerMustNotOverwrite(savedAt: before, bootedAt: boot, now: boot.addingTimeInterval(23 * 3600)))
}

@Test func protectionEndsAfterADayOrForASnapshotFromThisBoot() {
    let boot = Date(timeIntervalSince1970: 1_000_000)
    #expect(!AutoSave.timerMustNotOverwrite(savedAt: boot.addingTimeInterval(-60), bootedAt: boot,
                                            now: boot.addingTimeInterval(25 * 3600)))
    #expect(!AutoSave.timerMustNotOverwrite(savedAt: boot.addingTimeInterval(60), bootedAt: boot,
                                            now: boot.addingTimeInterval(600)))
    #expect(!AutoSave.timerMustNotOverwrite(savedAt: nil, bootedAt: boot, now: boot.addingTimeInterval(600)))
}

// MARK: - The auto-save log: one line per attempt, so a save
// that did not happen can be explained afterwards instead of guessed at.

@Test func autoSaveLogLinesSayWhenWhyAndWhat() {
    let at = Date(timeIntervalSince1970: 1_795_921_129)   // 2026-11-29T02:58:49Z
    #expect(AutoSave.logLine(at: at, trigger: .powerOff, result: .saved(windows: 31, as: "before-restart"))
            == "2026-11-29T02:58:49Z power-off saved 31 window(s) as before-restart")
    #expect(AutoSave.logLine(at: at, trigger: .timer, result: .saved(windows: 5, as: "before-restart-partial"))
            == "2026-11-29T02:58:49Z timer saved 5 window(s) as before-restart-partial")
    #expect(AutoSave.logLine(at: at, trigger: .timer, result: .skipped("pre-restart save protected for 24h after boot"))
            == "2026-11-29T02:58:49Z timer skipped: pre-restart save protected for 24h after boot")
    #expect(AutoSave.logLine(at: at, trigger: .timer, result: .failed("no windows visible"))
            == "2026-11-29T02:58:49Z timer failed: no windows visible")
}

@Test func theTimerSkipsWhileTheDisplaySleepsOrTheScreenIsLocked() {
    #expect(AutoSave.timerSkipReason(displayAsleep: true, screenLocked: false) == "display asleep")
    #expect(AutoSave.timerSkipReason(displayAsleep: false, screenLocked: true) == "screen locked")
    #expect(AutoSave.timerSkipReason(displayAsleep: false, screenLocked: false) == nil)
}

// MARK: - Saving when the quitting begins
//
// A menu bar app hears `willPowerOff` last, after every other app has quit
// (measured: 7s in, no windows left), so the save runs on the notice macOS
// sends just before it starts quitting apps.

@Test func theLateSaveIsSkippedOnlyRightAfterAnEarlyOne() {
    let early = Date(timeIntervalSince1970: 1_000_000)
    #expect(AutoSave.lateSaveIsRedundant(earlySavedAt: early, now: early.addingTimeInterval(7)))
    // No early save, or one from a logout that was cancelled long ago: save.
    #expect(!AutoSave.lateSaveIsRedundant(earlySavedAt: nil, now: early))
    #expect(!AutoSave.lateSaveIsRedundant(earlySavedAt: early, now: early.addingTimeInterval(3600)))
}

@Test func theLogTellsTheEarlySaveFromTheLateOne() {
    let at = Date(timeIntervalSince1970: 1_795_921_129)
    #expect(AutoSave.logLine(at: at, trigger: .logoutBegins, result: .saved(windows: 31, as: "before-restart"))
            == "2026-11-29T02:58:49Z logout-begins saved 31 window(s) as before-restart")
}

@Test func theProtectedDayStillReadsTitlesAndFoldersForTheSaveAtALogout() {
    // Without this, a restart within a day of the last one would save Finder
    // windows without their folders (they come back on Recents).
    #expect(AutoSave.timerStep(asleepOrLocked: nil, protected: true)
            == .init(refresh: true, skip: "pre-restart save protected for 24h after boot"))
    #expect(AutoSave.timerStep(asleepOrLocked: nil, protected: false) == .init(refresh: true, skip: nil))
    // Nothing can be read with the screen off: leave the apps alone.
    #expect(AutoSave.timerStep(asleepOrLocked: "display asleep", protected: true)
            == .init(refresh: false, skip: "display asleep"))
}
