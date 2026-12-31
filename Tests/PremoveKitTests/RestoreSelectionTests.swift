import Testing
@testable import PremoveKit

// Partial restore: plan with the whole layout, then keep
// only what touches the selected windows, in undo's gentle mode.

private func rec(_ bundle: String, _ title: String, display: String = "MAC", ordinal: Int = 1,
                 x: Double = 0) -> WindowRecord {
    WindowRecord(bundleID: bundle, appName: bundle, title: title, indexInApp: 0, displayUUID: display,
                 frameInDisplay: Rect(x: x, y: 50, width: 600, height: 400), spaceOrdinalOnDisplay: ordinal,
                 isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
}

private func win(_ id: UInt32, _ bundle: String, _ title: String, display: String = "MAC", ordinal: Int = 1,
                 x: Double = 0) -> LiveWindow {
    LiveWindow(id: id, bundleID: bundle, appName: bundle, title: title, indexInApp: 0, displayUUID: display,
               frameInDisplay: Rect(x: x, y: 50, width: 600, height: 400), spaceOrdinalOnDisplay: ordinal,
               isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
}

private func profile(_ records: [WindowRecord]) -> Profile {
    Profile(name: "T", displayFingerprint: DisplayFingerprint(displays: []), windows: records)
}

private func ids(_ actions: [RestoreAction]) -> Set<UInt32> {
    Set(actions.compactMap { action -> UInt32? in
        switch action {
        case .setFrame(let id, _, _), .moveToSpace(let id, _, _), .unminimize(let id),
             .exitFullScreen(let id), .enterFullScreen(let id): return id
        default: return nil
        }
    })
}

private func moves(for windows: [LiveWindow]) -> [RestoreAction] {
    windows.flatMap { [RestoreAction.moveToSpace(windowID: $0.id, displayUUID: $0.displayUUID, ordinal: 9),
                       .setFrame(windowID: $0.id, displayUUID: $0.displayUUID,
                                 frameInDisplay: Rect(x: 1, y: 1, width: 1, height: 1))] }
}

@Test func selectionByAppKeepsOnlyThatAppsWindowActions() {
    let p = profile([rec("com.apple.finder", "Docs"), rec("com.apple.Safari", "Web")])
    let live = [win(1, "com.apple.finder", "Docs", x: 300), win(2, "com.apple.Safari", "Web", x: 300)]
    let kept = Narrowing.gentle(moves(for: live), profile: p, live: live,
                                selection: RestoreSelection(apps: ["com.apple.finder"], desktop: nil, display: nil),
                                numbering: nil)
    #expect(ids(kept) == [1])
}

@Test func selectionByDesktopLeavesTheSameAppOnOtherDesktopsAlone() {
    let p = profile([rec("com.apple.finder", "A", ordinal: 1), rec("com.apple.finder", "B", ordinal: 3)])
    let live = [win(1, "com.apple.finder", "A", ordinal: 2), win(2, "com.apple.finder", "B", ordinal: 2)]
    let numbering = DesktopNumbering(displays: [.init(uuid: "MAC", desktops: 4)])
    let kept = Narrowing.gentle(moves(for: live), profile: p, live: live,
                                selection: RestoreSelection(apps: nil, desktop: 3, display: nil),
                                numbering: numbering)
    #expect(ids(kept) == [2])
}

@Test func selectionByDisplayKeepsOnlyThatScreen() {
    let p = profile([rec("com.apple.finder", "A", display: "MAC"), rec("com.apple.finder", "B", display: "IMAC")])
    let live = [win(1, "com.apple.finder", "A", display: "MAC", x: 300), win(2, "com.apple.finder", "B", display: "MAC")]
    let kept = Narrowing.gentle(moves(for: live), profile: p, live: live,
                                selection: RestoreSelection(apps: nil, desktop: nil, display: "IMAC"),
                                numbering: nil)
    #expect(ids(kept) == [2])
}

@Test func gentleModeDropsLaunchHideCreateAndNotes() {
    let actions: [RestoreAction] = [.launch(bundleID: "a"), .awaitWindows(bundleID: "a", timeout: 1),
                                    .hideApp(bundleID: "b"), .createDesktop(displayUUID: "MAC"),
                                    .note(message: "n"), .wrongDesktop(message: "w", windowID: 1), .limitation(message: "x")]
    let kept = Narrowing.gentle(actions, profile: profile([]), live: [], selection: .everything, numbering: nil)
    #expect(kept == [.limitation(message: "x")])
}

@Test func unhideIsKeptOnlyForSelectedApps() {
    let p = profile([rec("com.apple.finder", "A"), rec("com.apple.Safari", "B")])
    let kept = Narrowing.gentle([.unhideApp(bundleID: "com.apple.finder"), .unhideApp(bundleID: "com.apple.Safari")],
                                profile: p, live: [],
                                selection: RestoreSelection(apps: ["com.apple.finder"], desktop: nil, display: nil),
                                numbering: nil)
    #expect(kept == [.unhideApp(bundleID: "com.apple.finder")])
}

@Test func aSelectedRecordDoesNotStealAWindowThatBelongsToAnotherRecord() {
    // Window 1 is "Report" (record A's, outside the selection) and happens to
    // sit where record B was. Matched alone, B would take it; matched with
    // the whole layout, A keeps it and B gets window 2.
    let p = profile([rec("com.apple.finder", "Report", ordinal: 1, x: 0),
                     rec("com.apple.finder", "Report draft", ordinal: 3, x: 500)])
    let live = [win(1, "com.apple.finder", "Report", ordinal: 1, x: 500),
                win(2, "com.apple.finder", "Notes", ordinal: 1, x: 900)]
    let numbering = DesktopNumbering(displays: [.init(uuid: "MAC", desktops: 4)])
    let kept = Narrowing.gentle(moves(for: live), profile: p, live: live,
                                selection: RestoreSelection(apps: nil, desktop: 3, display: nil),
                                numbering: numbering)
    #expect(ids(kept) == [2])
}

// A selected window that cannot be found or moved
// is reported, as a restore reports it; other apps' notes are not.
@Test func theUnplacedNoteIsKeptForSelectedRecordsOnly() {
    let p = profile([rec("com.apple.Terminal", "zsh", ordinal: 2), rec("com.apple.Safari", "Web", ordinal: 2)])
    let plan = RestorePlanner.planPlacement(profile: p, live: [], capabilities: PlannerCapabilities(spacesAvailable: true))
    let kept = Narrowing.gentle(plan, profile: p, live: [],
                                selection: RestoreSelection(apps: ["com.apple.Terminal"], desktop: nil, display: nil),
                                numbering: nil)
    let notes = kept.compactMap { if case .notFound(let m) = $0 { return m } else { return nil } }
    #expect(notes == ["No window found for com.apple.Terminal (com.apple.Terminal), recorded on desktop 2; left unplaced."])
}

// A partial restore adds no desktop, so a window whose
// desktop is missing is left where it is and said so, not half-moved.
@Test func aMissingDesktopIsReportedNotMovedTo() {
    let p = profile([rec("com.apple.finder", "A", ordinal: 5)])
    let live = [win(1, "com.apple.finder", "A", ordinal: 1)]
    var caps = Narrowing.capabilities(PlannerCapabilities(spacesAvailable: true))
    caps.desktopCounts = ["MAC": 3]
    let kept = Narrowing.gentle(RestorePlanner.planPlacement(profile: p, live: live, capabilities: caps),
                                profile: p, live: live, selection: .everything, numbering: nil)
    #expect(!kept.contains { if case .moveToSpace = $0 { return true } else { return false } })
    #expect(kept.contains { if case .missingDesktop(let m, 1) = $0 { return m.contains("left where it is") } else { return false } })
}

@Test func aMissingDesktopOutsideTheSelectionIsNotReported() {
    // Two windows of one title: the text cannot tell them apart, the id can.
    let p = profile([rec("com.apple.finder", "A", ordinal: 5, x: 0), rec("com.apple.finder", "A", ordinal: 6, x: 700)])
    let live = [win(1, "com.apple.finder", "A", ordinal: 1, x: 0), win(2, "com.apple.finder", "A", ordinal: 1, x: 700)]
    var caps = Narrowing.capabilities(PlannerCapabilities(spacesAvailable: true))
    caps.desktopCounts = ["MAC": 3]
    let kept = Narrowing.gentle(RestorePlanner.planPlacement(profile: p, live: live, capabilities: caps),
                                profile: p, live: live, selection: RestoreSelection(apps: nil, desktop: 6, display: nil),
                                numbering: nil)
    let named: [UInt32] = kept.compactMap { if case .missingDesktop(_, let id) = $0 { return id } else { return nil } }
    #expect(named == [2])
}

@Test func partialCapabilitiesNeverMoveLeftoversOrAddDesktops() {
    var base = PlannerCapabilities(spacesAvailable: true)
    base.leftoverCap = 5; base.canCreateDesktop = true
    let caps = Narrowing.capabilities(base)
    #expect(caps.leftoverCap == 0)
    #expect(caps.canCreateDesktop == false)
}

// Unhiding is per app, so only an app selection (or everything) unhides;
// a desktop or screen selection would show the app's other windows too.
@Test func aDesktopOrScreenSelectionNeverUnhidesTheApp() {
    let p = profile([rec("com.apple.finder", "A", ordinal: 1)])
    let numbering = DesktopNumbering(displays: [.init(uuid: "MAC", desktops: 2)])
    for selection in [RestoreSelection(apps: nil, desktop: 1, display: nil),
                      RestoreSelection(apps: nil, desktop: nil, display: "MAC")] {
        #expect(Narrowing.gentle([.unhideApp(bundleID: "com.apple.finder")], profile: p, live: [],
                                 selection: selection, numbering: numbering).isEmpty)
    }
    #expect(Narrowing.gentle([.unhideApp(bundleID: "com.apple.finder")], profile: p, live: [],
                             selection: .everything, numbering: numbering) == [.unhideApp(bundleID: "com.apple.finder")])
}

// Two screens with the same name stay two choices.
@Test func screensWithTheSameNameGetDistinctLabels() {
    let labels = ScreenLabels.labels(uuids: ["AAAA1111-X", "BBBB2222-Y", "CCCC3333-Z"],
                                     names: ["AAAA1111-X": "LG", "BBBB2222-Y": "LG", "CCCC3333-Z": "Built-in"])
    #expect(labels == ["LG (AAAA1111)", "LG (BBBB2222)", "Built-in"])
    #expect(ScreenLabels.labels(uuids: ["DDDD4444-W"], names: [:]) == ["DDDD4444-W"])
}

@Test func rowsAboutAWindowAreKeptOnlyForSelectedWindows() {
    let p = profile([rec("com.cmux", "A", ordinal: 1, x: 0), rec("com.other", "B", ordinal: 1, x: 500)])
    let live = [win(1, "com.cmux", "A", ordinal: 2, x: 0), win(2, "com.other", "B", ordinal: 2, x: 500)]
    func rows(_ id: UInt32) -> [RestoreAction] {
        [.cannotGrab(message: "g", windowIDs: [id]), .wrongDesktop(message: "w", windowID: id),
         .missingDesktop(message: "m", windowID: id)]
    }
    let kept = Narrowing.gentle(rows(1) + rows(2), profile: p, live: live,
                                selection: RestoreSelection(apps: ["com.cmux"], desktop: nil, display: nil), numbering: nil)
    #expect(kept == rows(1))
}
