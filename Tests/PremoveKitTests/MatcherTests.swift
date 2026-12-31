import Testing
@testable import PremoveKit

private func record(_ title: String, _ index: Int, bundle: String = "com.google.Chrome") -> WindowRecord {
    WindowRecord(bundleID: bundle, appName: "Chrome", title: title, indexInApp: index,
                 displayUUID: "AAA", frameInDisplay: Rect(x: 0, y: 0, width: 100, height: 100),
                 spaceOrdinalOnDisplay: 1, isMinimized: false, isFullScreen: false,
                 isHidden: false, isOnAllSpaces: false)
}

private func live(_ id: UInt32, _ title: String, _ index: Int, bundle: String = "com.google.Chrome") -> LiveWindow {
    LiveWindow(id: id, bundleID: bundle, appName: "Chrome", title: title, indexInApp: index,
               displayUUID: "AAA", frameInDisplay: Rect(x: 0, y: 0, width: 100, height: 100),
               spaceOrdinalOnDisplay: 1, isMinimized: false, isFullScreen: false,
               isHidden: false, isOnAllSpaces: false)
}

@Test func normalizerStripsAppSuffixAndUnreadCounts() {
    #expect(TitleNormalizer.normalize("(3) Inbox - Gmail", appName: "Gmail") == "inbox")
    #expect(TitleNormalizer.normalize("notes.md — VS Code", appName: "VS Code") == "notes.md")
    #expect(TitleNormalizer.normalize("Draft (Edited)", appName: "TextEdit") == "draft")
}

@Test func exactTitleWinsOverPosition() {
    let result = Matcher.match(records: [record("Docs", 0), record("Mail", 1)],
                               live: [live(1, "Mail", 0), live(2, "Docs", 1)])
    let docs = result.matches.first { $0.record.title == "Docs" }
    #expect(docs?.window.id == 2)
    // The tier is asserted on titleScore, which owns it. `score` now also carries
    // the same-desktop tiebreak, and both fixtures sit on desktop 1.
    if let docs { #expect(Matcher.titleScore(docs.record, docs.window) == 100) }
}

@Test func orderIsTheFallbackWhenTitlesAreUseless() {
    let result = Matcher.match(records: [record("Old A", 0), record("Old B", 1)],
                               live: [live(1, "New X", 0), live(2, "New Y", 1)])
    #expect(result.matches.count == 2)
    #expect(result.matches.first { $0.record.title == "Old A" }?.window.id == 1)
    #expect(result.unmatchedRecords.isEmpty)
}

@Test func extraLiveWindowsOfAKnownAppAreNotStrays() {
    let result = Matcher.match(records: [record("Docs", 0)],
                               live: [live(1, "Docs", 0), live(2, "Scratch", 1)])
    #expect(result.matches.count == 1)
    #expect(result.strays.isEmpty)   // same app is known; it is simply unplaced
}

@Test func windowsOfUnrecordedAppsAreStrays() {
    let result = Matcher.match(records: [record("Docs", 0)],
                               live: [live(1, "Docs", 0),
                                      live(9, "Spotify", 0, bundle: "com.spotify.client")])
    #expect(result.strays.map(\.id) == [9])
}

@Test func missingLiveWindowLeavesRecordUnmatched() {
    let result = Matcher.match(records: [record("Docs", 0), record("Mail", 1)],
                               live: [live(1, "Docs", 0)])
    #expect(result.unmatchedRecords.map(\.title) == ["Mail"])
}

// MARK: - Best assignment, not greedy

@Test func assignmentIsGloballyBestNotGreedy() {
    // Greedy takes the single highest pair first and can strand a better
    // overall pairing. Constructed so exact-title (100) on one pair competes
    // with two normalized-title matches that together score higher.
    // r0 exact-matches w0; r1 can ONLY match w0 well. Optimal gives w0 to r1.
    let records = [record("Shared", 0), record("Shared", 1)]
    let windows = [live(1, "Shared", 0), live(2, "Other", 1)]
    let result = Matcher.match(records: records, live: windows)

    // Both records must be placed, and each window used exactly once.
    #expect(result.matches.count == 2)
    #expect(Set(result.matches.map(\.window.id)) == [1, 2])
    #expect(result.unmatchedRecords.isEmpty)
}

@Test func exactAssignmentBeatsGreedyOnTheClassicCase() {
    // Tested directly over a score matrix. Going through real titles could
    // not produce a discriminating case -- the scoring tiers make greedy and
    // exact agree on every title pairing tried -- so a title-based test here
    // would have passed under greedy too and proved nothing.
    let scores = [[100, 80],
                  [ 80,  1]]
    // Greedy takes 100 first and is then forced onto 1.
    #expect(Matcher.greedyAssignment(scores: scores).reduce(0) { $0 + $1.score } == 101)
    // The exact search finds 80 + 80.
    let best = Matcher.bestAssignment(scores: scores)
    #expect(best.reduce(0) { $0 + $1.score } == 160)
    #expect(best.map(\.column) == [1, 0])
}

@Test func exactAssignmentIsNeverWorseThanGreedy() {
    // Property check across a spread of shapes, including the tiers the real
    // scorer emits (100 exact, 80 normalized, 40-70 jaccard, 10 index, 1 floor).
    let matrices: [[[Int]]] = [
        [[100, 80], [80, 1]],
        [[1, 1], [1, 1]],
        [[100]],
        [[10, 45, 1], [80, 1, 1], [1, 1, 100]],
        [[70, 70, 70], [70, 1, 1], [1, 1, 70]],
        [[1, 80, 1], [100, 1, 1], [1, 1, 40]],
    ]
    for scores in matrices {
        let exact = Matcher.bestAssignment(scores: scores).reduce(0) { $0 + $1.score }
        let greedy = Matcher.greedyAssignment(scores: scores).reduce(0) { $0 + $1.score }
        #expect(exact >= greedy)
    }
}

@Test func assignmentUsesEachRowAndColumnAtMostOnce() {
    let scores = [[5, 5, 5], [5, 5, 5], [5, 5, 5]]
    let best = Matcher.bestAssignment(scores: scores)
    #expect(Set(best.map(\.row)).count == best.count)
    #expect(Set(best.map(\.column)).count == best.count)
    #expect(best.count == 3)
}

@Test func normalizerKeepsATitleThatMerelyEndsInTheWordEdited() {
    // With an optional delimiter this would be truncated to "weekly report" --
    // silently demoting an exact match to a fallback tier.
    #expect(TitleNormalizer.normalize("Weekly Report Edited", appName: "TextEdit") == "weekly report edited")
    // The real markers must still be stripped.
    #expect(TitleNormalizer.normalize("Draft (Edited)", appName: "TextEdit") == "draft")
    #expect(TitleNormalizer.normalize("Draft — Edited", appName: "TextEdit") == "draft")
}

// MARK: - Same title, different desktops

private func onDesktop(_ record: WindowRecord, _ ordinal: Int?) -> WindowRecord {
    var copy = record; copy.spaceOrdinalOnDisplay = ordinal; return copy
}

private func onDesktop(_ window: LiveWindow, _ ordinal: Int?) -> LiveWindow {
    var copy = window; copy.spaceOrdinalOnDisplay = ordinal; return copy
}

@Test func twoWindowsWithTheSameTitleArePairedWithTheDesktopEachWasRecordedOn() {
    // Reported from a live restore: two Finder windows both titled "Recents",
    // one on desktop 3 and one on desktop 4. The report came back as a mirrored
    // pair — "on desktop 4, recorded on desktop 3" AND "on desktop 3, recorded
    // on desktop 4" — because every pairing scored 100 and the tie was settled
    // by sort order. The other pairing was available and produces no
    // wrong-desktop rows at all.
    let records = [onDesktop(record("Recents", 0, bundle: "com.apple.finder"), 3),
                   onDesktop(record("Recents", 1, bundle: "com.apple.finder"), 4)]
    let live = [onDesktop(live(10, "Recents", 0, bundle: "com.apple.finder"), 4),
                onDesktop(live(11, "Recents", 1, bundle: "com.apple.finder"), 3)]

    let result = Matcher.match(records: records, live: live)
    for match in result.matches {
        #expect(match.record.spaceOrdinalOnDisplay == match.window.spaceOrdinalOnDisplay)
    }
    #expect(result.matches.count == 2)
}

@Test func theDesktopTiebreakNeverOutranksAMatchingTitle() {
    // The bonus settles ties; it must not start deciding matches. A window whose
    // title is right but whose desktop is wrong is still the better pair than a
    // differently-titled window that happens to sit on the recorded desktop —
    // otherwise moving a window between desktops would re-pair the whole app.
    //
    // The wrong-titled window shares the record's index, so it scores the index
    // tier (10) rather than the floor (1). An earlier fixture used the floor, and
    // a bonus of 95 slipped past it: 1 + 95 still loses to 100, so the test
    // could not tell a tiebreak from a takeover.
    let records = [onDesktop(record("Inbox", 0), 2)]
    let live = [onDesktop(live(10, "Inbox", 1), 5),
                onDesktop(live(11, "Something else entirely", 0), 2)]
    let result = Matcher.match(records: records, live: live)
    #expect(result.matches.first?.window.id == 10)
}

@Test func anUnknownDesktopEarnsNoTiebreakEitherWay() {
    // nil means the desktop could not be read. Treating that as agreement would
    // invent a reason to prefer one pairing, which is the same fabrication the
    // planner refuses to make when it declines to name a desktop it never saw.
    let a = Matcher.score(onDesktop(record("Recents", 0), 3),
                          onDesktop(live(10, "Recents", 0), nil))
    let b = Matcher.score(onDesktop(record("Recents", 0), 3),
                          onDesktop(live(10, "Recents", 0), 3))
    #expect(b > a)
}

@Test func theDesktopBonusIsTooSmallToCrossAnyTitleTier() {
    // The claim the constant's comment makes, pinned directly. Tiers: exact 100,
    // normalised 80, token overlap 40...70, index 10, floor 1. A bonus that lets
    // any tier reach the one above it stops breaking ties and starts deciding
    // matches — the fixture test above only catches the largest such values.
    #expect(70 + Matcher.sameDesktopBonus < 80)
    #expect(10 + Matcher.sameDesktopBonus < 40)
    #expect(Matcher.sameAppFloor + Matcher.sameDesktopBonus < 10)
}

// MARK: - Identical titles

private func at(_ title: String, x: Double, bundle: String = "com.apple.finder") -> WindowRecord {
    WindowRecord(bundleID: bundle, appName: "Finder", title: title, indexInApp: 0, displayUUID: "AAA",
                 frameInDisplay: Rect(x: x, y: 100, width: 600, height: 400), spaceOrdinalOnDisplay: 1,
                 isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
}

private func liveAt(_ id: UInt32, _ title: String, x: Double, bundle: String = "com.apple.finder") -> LiveWindow {
    LiveWindow(id: id, bundleID: bundle, appName: "Finder", title: title, indexInApp: 0, displayUUID: "AAA",
               frameInDisplay: Rect(x: x, y: 100, width: 600, height: 400), spaceOrdinalOnDisplay: 1,
               isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
}

@Test func twoWindowsWithTheSameTitleEachKeepTheRecordNearestThem() {
    // Two Finder "Documents" windows must not land in each other's spots.
    // Window 1 sits where the right-hand record was.
    let result = Matcher.match(records: [at("Documents", x: 0), at("Documents", x: 800)],
                               live: [liveAt(1, "Documents", x: 810), liveAt(2, "Documents", x: 5)])
    let pairs = Dictionary(uniqueKeysWithValues: result.matches.map { ($0.window.id, $0.record.frameInDisplay.x) })
    #expect(pairs[1] == 800)
    #expect(pairs[2] == 0)
}

@Test func nearnessNeverBeatsATitle() {
    let result = Matcher.match(records: [at("Downloads", x: 0), at("vault", x: 800)],
                               live: [liveAt(1, "vault", x: 0), liveAt(2, "Downloads", x: 800)])
    let pairs = Dictionary(uniqueKeysWithValues: result.matches.map { ($0.window.id, $0.record.title) })
    #expect(pairs[1] == "vault")
    #expect(pairs[2] == "Downloads")
    #expect(result.matches.allSatisfy { $0.score == 100 + Matcher.sameDesktopBonus }, "reported scores stay plain")
}

// No live Finder window is titled "Documents" any more. The record at (424,197)
// must not be paired by window index with "vault" 410pt away, while "output"
// sits exactly on its frame.
@Test func aWindowOnTheRecordedSpotBeatsTheWindowIndexWhenNoTitleMatches() {
    func rec(_ title: String, x: Double, index: Int, display: String) -> WindowRecord {
        WindowRecord(bundleID: "com.apple.finder", appName: "Finder", title: title, indexInApp: index,
                     displayUUID: display, frameInDisplay: Rect(x: x, y: 197, width: 920, height: 492),
                     spaceOrdinalOnDisplay: 3, isMinimized: false, isFullScreen: false, isHidden: false,
                     isOnAllSpaces: false)
    }
    func win(_ id: UInt32, _ title: String, x: Double, index: Int) -> LiveWindow {
        LiveWindow(id: id, bundleID: "com.apple.finder", appName: "Finder", title: title, indexInApp: index,
                   displayUUID: "MAC", frameInDisplay: Rect(x: x, y: 197, width: 920, height: 492),
                   spaceOrdinalOnDisplay: 1, isMinimized: false, isFullScreen: false, isHidden: false,
                   isOnAllSpaces: false)
    }
    let result = Matcher.match(records: [rec("Documents", x: 424, index: 5, display: "MAC"),
                                         rec("Documents", x: 395, index: 7, display: "IMAC")],
                               live: [win(1, "vault", x: 14, index: 5), win(2, "output", x: 424, index: 7)])
    let pairs = Dictionary(uniqueKeysWithValues: result.matches.map { ($0.window.id, $0.record.displayUUID) })
    #expect(pairs[2] == "MAC")   // the window on the recorded spot
    #expect(pairs[1] == "IMAC")
}

@Test func theSameSpotTierSitsBetweenIndexAndTitles() {
    #expect(Matcher.sameSpotScore + Matcher.sameDesktopBonus < 40)
    #expect(Matcher.sameSpotScore > 2 * 10)   // beats two index pairings together
    // The same numbers on the other display are not the same spot: frames are
    // stored relative to their display.
    let r = WindowRecord(bundleID: "f", appName: "F", title: "a", indexInApp: 0, displayUUID: "MAC",
                         frameInDisplay: Rect(x: 10, y: 10, width: 500, height: 400), spaceOrdinalOnDisplay: 1,
                         isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    func w(_ display: String, x: Double) -> LiveWindow {
        LiveWindow(id: 1, bundleID: "f", appName: "F", title: "b", indexInApp: 3, displayUUID: display,
                   frameInDisplay: Rect(x: x, y: 10, width: 500, height: 400), spaceOrdinalOnDisplay: 1,
                   isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    }
    #expect(Matcher.sameSpot(r, w("MAC", x: 11)))
    #expect(!Matcher.sameSpot(r, w("IMAC", x: 10)))
    #expect(!Matcher.sameSpot(r, w("MAC", x: 20)))
}
