import Testing
@testable import PremoveKit

private func record(_ title: String, _ frame: Rect, bundle: String = "com.a") -> WindowRecord {
    WindowRecord(bundleID: bundle, appName: "A", title: title, indexInApp: 0,
                 displayUUID: "AAA", frameInDisplay: frame, spaceOrdinalOnDisplay: 1,
                 isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
}

private func live(_ id: UInt32, _ title: String, _ frame: Rect, bundle: String = "com.a",
                  space: Int? = 1, appName: String = "A") -> LiveWindow {
    LiveWindow(id: id, bundleID: bundle, appName: appName, title: title, indexInApp: 0,
               displayUUID: "AAA", frameInDisplay: frame, spaceOrdinalOnDisplay: space,
               isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
}

private func profile(_ records: [WindowRecord]) -> Profile {
    Profile(name: "T", displayFingerprint: DisplayFingerprint(displays: []), windows: records)
}

@Test func exactMatchIsMarkedOK() {
    let frame = Rect(x: 10, y: 20, width: 800, height: 600)
    let rows = LayoutDiff.compare(profile: profile([record("A", frame)]),
                                  live: [live(1, "A", frame)], tolerance: 2)
    #expect(rows.first?.verdict == .ok)
    #expect(rows.first?.deltaPoints == 0)
}

@Test func driftBeyondToleranceIsMarkedDrifted() {
    let rows = LayoutDiff.compare(profile: profile([record("A", Rect(x: 10, y: 20, width: 800, height: 600))]),
                                  live: [live(1, "A", Rect(x: 40, y: 20, width: 800, height: 600))],
                                  tolerance: 2)
    #expect(rows.first?.verdict == .drifted)
    #expect(rows.first?.deltaPoints == 30)
}

@Test func driftWithinToleranceIsStillOK() {
    // Tolerance must be honoured, or every row drifts and the command is noise.
    let rows = LayoutDiff.compare(profile: profile([record("A", Rect(x: 10, y: 20, width: 800, height: 600))]),
                                  live: [live(1, "A", Rect(x: 11, y: 21, width: 799, height: 601))],
                                  tolerance: 2)
    #expect(rows.first?.verdict == .ok)
}

@Test func aMissingWindowIsReportedNotSkipped() {
    let rows = LayoutDiff.compare(profile: profile([record("A", Rect(x: 0, y: 0, width: 10, height: 10))]),
                                  live: [], tolerance: 2)
    #expect(rows.first?.verdict == .missing)
    #expect(rows.first?.actual == nil)
}

@Test func aStrayWindowIsReportedRatherThanIgnored() {
    // "Does the layout match the profile" is not answered by checking only the
    // windows the profile knows about. A window that should not be there is
    // part of the answer.
    let rows = LayoutDiff.compare(
        profile: profile([record("A", Rect(x: 0, y: 0, width: 10, height: 10))]),
        live: [live(1, "A", Rect(x: 0, y: 0, width: 10, height: 10)),
               live(9, "Now Playing", Rect(x: 5, y: 5, width: 20, height: 20),
                    bundle: "com.spotify.client", appName: "Spotify")],
        tolerance: 2)
    #expect(rows.contains { $0.verdict == .stray })
    // A DISTINCT appName, so this fails if the row takes its data from the
    // wrong window.
    let stray = rows.first { $0.verdict == .stray }
    #expect(stray?.app == "Spotify")
    #expect(stray?.title == "Now Playing")
    #expect(rows.count == 2)
}

@Test func aWindowOnTheWrongDesktopIsReportedWhenBothOrdinalsAreKnown() {
    // Reading a window's desktop works even where moving it does not, so verify is where a wrong-desktop window gets surfaced for the user
    // to fix by hand. It must not be silently ignored just because the restore
    // cannot act on it.
    let frame = Rect(x: 10, y: 20, width: 800, height: 600)
    var wrongDesktop = record("A", frame)
    wrongDesktop.spaceOrdinalOnDisplay = 1
    let rows = LayoutDiff.compare(profile: profile([wrongDesktop]),
                                  live: [live(1, "A", frame, space: 3)], tolerance: 2)
    #expect(rows.first?.verdict == .wrongDesktop)
    #expect(rows.first?.expectedDesktop == 1)
    #expect(rows.first?.actualDesktop == 3)
}

@Test func anUnknownLiveDesktopIsNotReportedAsWrong() {
    // spaceOrdinalOnDisplay is nil for every live window while the Spaces
    // provider reports unavailable. Treating nil as a mismatch would mark every
    // window wrongDesktop and drown the real signal.
    let frame = Rect(x: 10, y: 20, width: 800, height: 600)
    let rows = LayoutDiff.compare(profile: profile([record("A", frame)]),
                                  live: [live(1, "A", frame, space: nil)], tolerance: 2)
    #expect(rows.first?.verdict == .ok)
}

@Test func frameDriftOutranksDesktopMismatchSoTheWorseProblemShows() {
    let rows = LayoutDiff.compare(profile: profile([record("A", Rect(x: 10, y: 20, width: 800, height: 600))]),
                                  live: [live(1, "A", Rect(x: 400, y: 20, width: 800, height: 600), space: 3)],
                                  tolerance: 2)
    #expect(rows.first?.verdict == .drifted)
}

@Test func renderedTableCountsOnlyOKRowsAsMatching() {
    let rows = LayoutDiff.compare(
        profile: profile([record("A", Rect(x: 0, y: 0, width: 10, height: 10)),
                          record("B", Rect(x: 100, y: 0, width: 10, height: 10))]),
        live: [live(1, "A", Rect(x: 0, y: 0, width: 10, height: 10))],
        tolerance: 2)
    let text = LayoutDiff.render(rows)
    #expect(text.contains("1/2"))
    // The missing window must be legible in the table, not only in the count.
    #expect(text.contains("missing"))
}

@Test func anEmptyProfileSaysSoRatherThanRenderingAnEmptyTable() {
    #expect(LayoutDiff.render([]).contains("no windows"))
}

// Windows in full screen are not "missing": verify does not take windows out of
// full screen, so it cannot read them.
@Test func aWindowOfAnAppInFullScreenIsNotCheckedRatherThanMissing() {
    let frame = Rect(x: 10, y: 20, width: 800, height: 600)
    let rows = LayoutDiff.compare(profile: profile([record("Fusion", frame, bundle: "com.fusion"),
                                                    record("Gone", frame, bundle: "com.gone")]),
                                  live: [], tolerance: 2, appsInFullScreen: ["com.fusion"])
    #expect(rows.first { $0.title == "Fusion" }?.verdict == .fullScreen)
    // An app with nothing in full screen is still missing.
    #expect(rows.first { $0.title == "Gone" }?.verdict == .missing)
}

@Test func fullScreenRowsAreNotCountedAsProblems() {
    let frame = Rect(x: 10, y: 20, width: 800, height: 600)
    let rows = LayoutDiff.compare(profile: profile([record("Fusion", frame, bundle: "com.fusion"),
                                                    record("A", frame)]),
                                  live: [live(1, "A", frame)], tolerance: 2, appsInFullScreen: ["com.fusion"])
    let text = LayoutDiff.render(rows)
    #expect(!text.contains("Not matching"))
    #expect(text.contains("Not checked: 1 in full screen (verify does not take windows out of full screen)"))
    #expect(text.contains("1/2 window(s) match the profile."))
}
