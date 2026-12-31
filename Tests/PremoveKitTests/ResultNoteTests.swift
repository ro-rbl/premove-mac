import Testing
@testable import PremoveKit

// The corner note that replaced the results box.

private func report(_ rows: [(RowStatus, String, [UInt32])]) -> RestoreReport {
    var r = RestoreReport()
    for (status, detail, windows) in rows { r.add(status, detail, windows: windows) }
    return r
}

private func row(_ app: String, _ verdict: DiffVerdict) -> DiffRow {
    let r = Rect(x: 0, y: 0, width: 1, height: 1)
    return DiffRow(app: app, title: "t", expected: r, actual: r, deltaPoints: 0,
                   expectedDesktop: 1, actualDesktop: 1, verdict: verdict)
}

@Test func aCleanRestoreFadesAndHasNothingMoreToSay() {
    let note = ResultNote.outcome(report([(.placed, "a", [1]), (.placed, "b", [2]), (.limitation, "always said", [])]),
                                  about: "Layout “desk”.")
    #expect(note.headline == "Placed 2 windows.")
    #expect(note.line == "Layout “desk”.", "a restore started by a shortcut must say which layout it was")
    #expect(note.details == nil, "a standing limitation is not news")
    #expect(note.secondsShown == 5)
}

@Test func anOutcomeWithNothingToAddHasNoSecondLine() {
    #expect(ResultNote.outcome(report([(.placed, "a", [1])])).line == nil)
}

@Test func whatWasLeftOutIsOnTheNoteItselfNotOnlyInDetails() {
    let note = ResultNote.outcome(report([(.placed, "a", [1]), (.notFound, "No window found for Mail", []),
                                          (.approximate, "window 2 — 500 tall, not 492", [2])]), about: "Layout “desk”.")
    #expect(note.headline == "Placed 2 windows.")
    #expect(note.line == "Layout “desk”. 1 window was not found. 1 window is slightly off.")
    #expect(note.details?.contains("No window found for Mail") == true)
    #expect(note.secondsShown == 8)
}

@Test func aSideNoteFadesButStaysLongerWithDetails() {
    let note = ResultNote.outcome(report([(.placed, "a", [1]), (.unreadable, "Tailscale — hidden", [])]))
    #expect(note.secondsShown == 8)
    #expect(note.details?.contains("Tailscale — hidden") == true)
}

@Test func aFailureStaysUntilClosed() {
    let note = ResultNote.outcome(report([(.placed, "a", [1]), (.failed, "window 5", [5])]))
    #expect(note.secondsShown == nil)
    #expect(note.details?.contains("window 5") == true)
}

@Test func aWindowLeftOnTheWrongDesktopStaysUntilClosed() {
    // Only the user can fix it, by dragging it across.
    let note = ResultNote.outcome(report([(.wrongDesktop, "Mail is on desktop 2", [])]))
    #expect(note.secondsShown == nil)
    #expect(note.details?.contains("Mail is on desktop 2") == true)
}

@Test func aWindowWhoseDesktopIsGoneStaysUntilClosed() {
    let note = ResultNote.outcome(report([(.missingDesktop, "Mail belongs on desktop 9", [3])]))
    #expect(note.secondsShown == nil)
    #expect(note.details?.contains("Mail belongs on desktop 9") == true)
}

@Test func anAppAlreadyKnownToNeedTheHandFades() {
    // cmux away from home would otherwise leave a note to close after every
    // Tidy. The first failure stayed; after that it is no news.
    let note = ResultNote.outcome(report([(.placed, "a", [1]), (.cannotGrab, "cmux: not moved", [8])]))
    #expect(note.headline == "Placed 1 window.")
    #expect(note.line == "1 window can only be moved by hand until you log out.")
    #expect(note.details?.contains("cmux: not moved") == true)
    #expect(note.secondsShown == 8)
}

@Test func aRecordedLayoutSaysWhatItHolds() {
    let new = ResultNote.recorded(name: "desk", replaced: false, windows: 22, desktops: 5)
    #expect(new.headline == "Saved “desk”.")
    #expect(new.line == "22 windows on 5 desktops.")
    #expect(new.secondsShown == 5)
    let again = ResultNote.recorded(name: "desk", replaced: true, windows: 1, desktops: 1)
    #expect(again.headline == "Updated “desk”.")
    #expect(again.line == "1 window on 1 desktop.")
}

@Test func aCheckWithNoDifferencesFades() {
    let note = ResultNote.check(name: "desk", rows: [row("A", .ok), row("B", .ok)])
    #expect(note.headline == "“desk” matches.")
    #expect(note.line == "All 2 windows are where the layout says.")
    #expect(note.secondsShown == 5)
}

@Test func aCheckWithDifferencesStaysAndListsThem() {
    let note = ResultNote.check(name: "desk", rows: [row("A", .ok), row("Finder", .drifted), row("Mail", .missing)])
    #expect(note.headline == "2 of 3 windows differ from “desk”.")
    #expect(note.details == "• Finder — drifted\n• Mail — missing")
    #expect(note.secondsShown == nil)
}

@Test func aFullScreenWindowIsNotCheckedRatherThanDifferent() {
    // A window in full screen is not a mismatch.
    let note = ResultNote.check(name: "desk", rows: [row("A", .ok), row("Fusion", .fullScreen)])
    #expect(note.headline == "“desk” matches.")
    #expect(note.line == "1 window matches. 1 in full screen was not checked.")
}

@Test func aCheckOfOneWindowReadsRightAndNothingCheckedIsNotAMatch() {
    #expect(ResultNote.check(name: "d", rows: [row("A", .ok)]).line == "Its 1 window is where the layout says.")
    let none = ResultNote.check(name: "d", rows: [row("Fusion", .fullScreen), row("Fusion", .fullScreen)])
    #expect(none.headline == "“d” was not checked.")
    #expect(none.line == "2 in full screen were not checked.")
}

@Test func pressingEscLeavesNothingToClose() {
    // The window in flight is reported as failed, but the user stopped it.
    let note = ResultNote.outcome(report([(.placed, "a", [1]), (.failed, "window 2: cancelled — you pressed Esc", [2]),
                                          (.note, "Stopped: you pressed Esc. 3 remaining step(s) were not done", [])]))
    #expect(note.headline == "Stopped — you pressed Esc. Placed 1 window.")
    #expect(note.secondsShown == 8)
    #expect(note.details?.contains("3 remaining") == true)
}

@Test func anErrorStaysAndALongOneMovesToDetails() {
    let short = ResultNote.failure(doing: "Restoring “desk”…", error: "No layout named “desk”.")
    #expect(short.headline == "Restoring “desk” failed")
    #expect(short.line == "No layout named “desk”.")
    #expect(short.details == nil)
    #expect(short.secondsShown == nil)
    let text = String(repeating: "long ", count: 80)
    let long = ResultNote.failure(doing: "Tidying…", error: text)
    #expect(long.line?.hasPrefix("long long") == true, "the note must always give a reason")
    #expect(long.line?.hasSuffix("…") == true)
    #expect((long.line?.count ?? 999) <= 160)
    #expect(long.details == text)
    let list = "Could not do it:\n" + (1...9).map { "  item \($0)" }.joined(separator: "\n")
    #expect(ResultNote.failure(doing: "Tidying…", error: list).line == "Could not do it:")
    #expect(ResultNote.failure(doing: "Tidying…", error: list).details == list)
}

@Test func theScreensDoNotMatchErrorIsWholeOnTheNote() throws {
    // The app's real message. It always has several lines, and all of them are
    // needed: with one screen swapped for another, its first line alone is no reason: "recorded with 1; 1 connected".
    func screens(_ uuids: String...) -> DisplayFingerprint {
        DisplayFingerprint(displays: uuids.map {
            DisplayInfo(uuid: $0, widthPx: 1920, heightPx: 1080, originX: 0, originY: 0, scale: 1, isMain: false)
        })
    }
    for (recorded, now) in [(screens("AAAAAAAA", "BBBBBBBB"), screens("AAAAAAAA")), (screens("BBBBBBBB"), screens("CCCCCCCC"))] {
        let message = try #require(DisplayFingerprint.mismatchMessage(recorded: recorded, now: now))
        let note = ResultNote.failure(doing: "Restoring “desk”…", error: message)
        #expect(note.line == message)
        #expect(note.line?.contains("not connected: BBBBBBBB") == true)
        #expect(note.details == nil, "nothing left to say in a box")
        #expect(note.secondsShown == nil)
    }
}
