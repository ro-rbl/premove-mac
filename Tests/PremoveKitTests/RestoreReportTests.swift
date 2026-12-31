import Testing
@testable import PremoveKit

@Test func reportSummarizesCountsByStatus() {
    var report = RestoreReport()
    report.add(.placed, "Safari window 1")
    report.add(.placed, "Safari window 2")
    report.add(.approximate, "Terminal window 3 — asked 800x600, got 802x597")
    report.add(.failed, "Slack — no window within 15s")
    let rendered = report.rendered()
    #expect(rendered.contains("2 placed"))
    #expect(rendered.contains("1 approximate"))
    #expect(rendered.contains("1 failed"))
}

@Test func reportListsFailuresExplicitlyRatherThanSwallowingThem() {
    var report = RestoreReport()
    report.add(.failed, "Slack — no window within 15s")
    #expect(report.rendered().contains("Slack — no window within 15s"))
}

@Test func anEmptyReportSaysSoRatherThanPrintingNothing() {
    #expect(RestoreReport().rendered().contains("Nothing to do"))
}

@Test func everyNonPlacedRowAppearsInFullInTheRendering() {
    // A restore that half-worked must say which half. Anything that is not a
    // verified clean placement has to be legible in the output, or the summary
    // counts become the only signal and the detail is lost.
    var report = RestoreReport()
    var expected: [String] = []
    for status in RowStatus.allCases where status != .placed {
        let detail = "detail for \(status.rawValue)"
        report.add(status, detail)
        expected.append(detail)
    }
    let rendered = report.rendered()
    for detail in expected {
        #expect(rendered.contains(detail), "missing from report: \(detail)")
    }
}

@Test func failedRowsAreRetrievableSoACallerCanSetAnExitCode() {
    var report = RestoreReport()
    report.add(.placed, "fine")
    report.add(.failed, "broken one")
    report.add(.failed, "broken two")
    #expect(report.failed.count == 2)
    #expect(report.failed.allSatisfy { $0.status == .failed })
}

// MARK: - Leading with the outcome

@Test func aRestoreThatMovedNothingSaysSoRatherThanCountingNotes() {
    // Reported by the user as an error. A successful no-op restore rendered as
    // "3 note" followed by three standing capability notes, which reads like a
    // failure — the outcome was nowhere in the first line.
    var report = RestoreReport()
    report.add(.note, "Desktop assignment unavailable; restoring size and position only.")
    report.add(.note, "isOnAllSpaces is not observable and is recorded as false for every window.")
    #expect(report.headline == "Nothing needed moving — every window was already in place.")
}

@Test func aRestoreThatPlacedWindowsLeadsWithHowMany() {
    var report = RestoreReport()
    report.add(.placed, "window 1", windows: [1])
    report.add(.placed, "window 2", windows: [2])
    report.add(.note, "some standing note")
    #expect(report.headline == "Placed 2 windows.")
}

@Test func oneWindowIsNotPluralised() {
    var report = RestoreReport()
    report.add(.placed, "window 1", windows: [1])
    #expect(report.headline == "Placed 1 window.")
}

@Test func failuresLeadEvenWhenSomethingElseSucceeded() {
    // The bad news is the part the user has to act on, so it goes first. A
    // headline of "Placed 2 windows" on a restore that also failed one would be
    // true and misleading.
    var report = RestoreReport()
    report.add(.placed, "window 1", windows: [1])
    report.add(.placed, "window 2", windows: [2])
    report.add(.failed, "unhide com.apple.calculator — the system refused")
    #expect(report.headline == "1 thing could not be done. Placed 2 windows.")
}

@Test func anEmptyReportIsNotDescribedAsASuccessfulNoOp() {
    // Nothing ran at all is a different thing from ran-and-found-nothing-to-do,
    // and conflating them would hide a restore that never executed.
    #expect(RestoreReport().headline == "Nothing to do.")
}

// MARK: - Standing limitations are not results

@Test func aLimitationDoesNotCountTowardsTheOutcome() {
    // These say what this macOS BUILD cannot do. They are identical on every
    // run and carry no information about what just happened, so they must not
    // shape the headline.
    var report = RestoreReport()
    report.add(.limitation, "windows cannot be MOVED between desktops on this OS build")
    report.add(.limitation, "isOnAllSpaces is not observable")
    #expect(report.headline == "Nothing needed moving — every window was already in place.")
}

@Test func theUserFacingDetailLeavesOutStandingLimitations() {
    // Repeated verbatim in every dialog, they teach the user to skim past the
    // notes — which is where the ones that matter live.
    var report = RestoreReport()
    report.add(.limitation, "windows cannot be MOVED between desktops on this OS build")
    report.add(.note, "No window found for Terminal, recorded on desktop 2; left unplaced.")
    let detail = report.details
    #expect(detail?.contains("Terminal") == true)
    #expect(detail?.contains("cannot be MOVED") == false)
}

@Test func theFullRenderingStillIncludesThem() {
    // The CLI keeps everything. Hiding a limitation outright would lose the
    // explanation for why a wrong-desktop window is never fixed.
    var report = RestoreReport()
    report.add(.limitation, "windows cannot be MOVED between desktops on this OS build")
    #expect(report.rendered().contains("cannot be MOVED"))
}

@Test func aReportOfNothingButLimitationsStillReadsAsHavingRun() {
    // Distinct from an empty report: the restore DID run, it simply had nothing
    // to change.
    var report = RestoreReport()
    report.add(.limitation, "some standing limitation")
    #expect(report.headline != "Nothing to do.")
}

@Test func aRestoreThatLeftWindowsOnTheWrongDesktopDoesNotClaimEverythingIsInPlace() {
    // The exact sentence a user was given for a layout with five windows on the
    // wrong desktop: "Nothing needed moving — every window was already in
    // place." Nothing had failed and nothing needed a frame write, so every
    // count the headline looked at was zero.
    var report = RestoreReport()
    report.add(.hidden, "com.apple.Preview")
    report.add(.wrongDesktop, "Claude — recorded on desktop 2, currently on desktop 4")
    report.add(.wrongDesktop, "Terminal — recorded on desktop 3, currently on desktop 2")
    let headline = report.headline
    #expect(!headline.contains("already in place"))
    #expect(headline.contains("2"))
    #expect(headline.lowercased().contains("desktop"))
}

@Test func theWrongDesktopCountDoesNotSwallowARealFailure() {
    // Failures still lead. A wrong desktop is something to go and fix; a
    // failure is something that went wrong, and it outranks it.
    var report = RestoreReport()
    report.add(.failed, "window 7 — no live handle")
    report.add(.wrongDesktop, "Claude — recorded on desktop 2, currently on desktop 4")
    #expect(report.headline.contains("could not be done"))
}

@Test func recordPrintsAWindowLeftInFullScreenAsNotRecorded() {
    let outcome = FullScreenOutcome(exited: [1], failures: ["TextEdit window 3 would not leave full screen"])
    #expect(outcome.recordNotes == ["TextEdit window 3 would not leave full screen — it was not recorded"])
}

// MARK: - The headline is all the corner note shows, so it has to be true

private func report(_ rows: [(RowStatus, [UInt32])]) -> RestoreReport {
    var r = RestoreReport()
    for (status, windows) in rows { r.add(status, "row", windows: windows) }
    return r
}

@Test func aWindowThatWasMovedAndFramedCountsOnce() {
    // Moving 6 windows must not read "Placed 12 windows."
    let r = report([(.placed, [1]), (.placed, [1]), (.placed, [2]), (.placed, [2]), (.placed, [3])])
    #expect(r.headline == "Placed 3 windows.")
}

@Test func aWindowWhoseMoveFailedIsNotCountedAsPlaced() {
    // The move failed, although the frame write "succeeded".
    #expect(report([(.failed, [1]), (.placed, [1])]).headline == "1 window could not be placed.")
    #expect(report([(.failed, [1]), (.placed, [1]), (.placed, [2])]).headline == "1 window could not be placed. Placed 1 window.")
}

@Test func aWindowThatLandedSlightlyOffIsPlacedAndSaidToBeOff() {
    let r = report([(.placed, [1]), (.approximate, [1]), (.placed, [2])])
    #expect(r.headline == "Placed 2 windows.")
    #expect(r.remarks == ["1 window is slightly off."])
    #expect(report([(.approximate, [1]), (.approximate, [2])]).headline == "Placed 2 windows.")
    #expect(report([(.approximate, [1]), (.approximate, [2])]).remarks == ["2 windows are slightly off."])
}

@Test func windowsThatAreNotOpenAreCountedAndNothingClaimsAllIsInPlace() {
    // Restore Only of a closed app is not "every window was already in place".
    let none = report([(.notFound, []), (.limitation, [])])
    #expect(none.headline == "No windows were moved.")
    #expect(none.remarks == ["1 window was not found."])
    let some = report([(.placed, [1]), (.notFound, []), (.notFound, []), (.notFound, []), (.notFound, [])])
    #expect(some.headline == "Placed 1 window.")
    #expect(some.remarks == ["4 windows were not found."])
}

@Test func aWindowWhoseDesktopIsGoneLeadsLikeAWrongDesktop() {
    // Its frame may still be written; it is not where it belongs.
    let one = report([(.missingDesktop, [1]), (.placed, [1]), (.placed, [2])])
    #expect(one.headline == "Placed 1 window. 1 window belongs on a desktop that doesn’t exist now.")
    #expect(report([(.missingDesktop, [1]), (.missingDesktop, [2])]).headline
            == "2 windows belong on desktops that don’t exist now.")
    let both = report([(.wrongDesktop, []), (.missingDesktop, [2])]).headline
    #expect(both.contains("drag it across") && both.contains("doesn’t exist now"))
}

@Test func anAppPremoveKnowsItCannotGrabIsARemarkThatCountsItsWindows() {
    let r = report([(.placed, [1]), (.placed, [1]), (.cannotGrab, [8, 9]), (.placed, [8]), (.placed, [9])])
    #expect(r.headline == "Placed 1 window.", "cmux's own frame write is not a window put in place")
    #expect(r.remarks == ["2 windows can only be moved by hand until you log out."])
    #expect(report([(.cannotGrab, [8])]).headline == "No windows were moved.")
    #expect(report([(.cannotGrab, [8])]).remarks == ["1 window can only be moved by hand until you log out."])
}

@Test func anAppThatWasShownOrHiddenIsNotAPlacedWindow() {
    // "unhid com.x", "added a desktop": steps that are not about a window.
    #expect(report([(.placed, [])]).headline == "No windows were moved.")
    let hidden = report([(.hidden, []), (.hidden, [])])
    #expect(hidden.headline == "No windows were moved.")
    #expect(hidden.remarks == ["2 apps were hidden."])
    #expect(report([(.hidden, [])]).remarks == ["1 app was hidden."])
}

@Test func failedWindowsAndOtherFailuresAreCountedApart() {
    // A window can fail at two steps; an app that did not start has no window.
    #expect(report([(.failed, [1]), (.failed, [1]), (.failed, [2]), (.failed, []), (.failed, [])]).headline
            == "2 windows could not be placed. 2 other things could not be done.")
    #expect(report([(.failed, []), (.failed, [])]).headline == "2 things could not be done.")
    #expect(report([(.failed, [1]), (.failed, [])]).headline
            == "1 window could not be placed. 1 other thing could not be done.")
}

@Test func aFailureDoesNotHideWhatElseWasLeftUndone() {
    let r = report([(.failed, [1]), (.missingDesktop, [2]), (.wrongDesktop, [3]), (.placed, [4])])
    #expect(r.headline == "1 window could not be placed. Placed 1 window. 1 window is on the wrong desktop and cannot "
                        + "be moved — drag it across in Mission Control. 1 window belongs on a desktop that doesn’t exist now.")
}

@Test func aWindowOnTheWrongDesktopIsNotAlsoPlaced() {
    // Its frame can still be written.
    let r = report([(.wrongDesktop, [1]), (.placed, [1])])
    #expect(!r.headline.contains("Placed"))
    #expect(r.headline.hasPrefix("1 window is on the wrong desktop"))
}

@Test func aWindowFramedTwiceIsJudgedByTheLastFrame() {
    // Carried to another screen: framed there, moved, framed again.
    #expect(report([(.approximate, [1]), (.placed, [1]), (.placed, [1])]).remarks.isEmpty)
    #expect(report([(.placed, [1]), (.placed, [1]), (.approximate, [1])]).remarks == ["1 window is slightly off."])
}

@Test func aWindowTakenOutOfFullScreenIsPlacedUnlessItGoesBackIn() {
    func out(_ exited: [UInt32], putBack: [UInt32]) -> RestoreReport {
        var r = RestoreReport()
        r.addFullScreen(FullScreenOutcome(exited: exited), putBack: putBack)
        return r
    }
    #expect(out([1], putBack: []).headline == "Placed 1 window.")
    #expect(out([1, 2], putBack: [2]).headline == "Placed 1 window.")
    #expect(out([1], putBack: [1]).headline == "No windows were moved.")
}

@Test func leavingFullScreenCameFirstSoALaterFrameStillDecides() {
    var r = report([(.approximate, [1])])
    r.addFullScreen(FullScreenOutcome(exited: [1]))
    #expect(r.remarks == ["1 window is slightly off."])
}

@Test func detailsListWhatWasNotCleanAndGiveNoCounts() {
    // "6 placed" under "Placed 3 windows." reads as a mistake.
    var r = RestoreReport()
    r.add(.placed, 1, " -> desktop 2")
    r.add(.failed, 5, " — no live handle")
    r.add(.limitation, "always said")
    r.add(.unreadable, "Tailscale — hidden")
    #expect(r.details == "[failed] window 5 — no live handle\n[unreadable] Tailscale — hidden")
    #expect(report([(.placed, [1]), (.limitation, [])]).details == nil)
}
