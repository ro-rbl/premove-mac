import Testing
import Foundation
@testable import PremoveKit

private let display = DisplayInfo(uuid: "AAA", widthPx: 1440, heightPx: 900,
                                  originX: 0, originY: 0, scale: 1, isMain: true)

private func layout(_ records: [WindowRecord]) -> Profile {
    Profile(name: "L", displayFingerprint: DisplayFingerprint(displays: [display]), windows: records)
}

private func recorded(_ bundle: String, desktop: Int, title: String = "T") -> WindowRecord {
    WindowRecord(bundleID: bundle, appName: bundle, title: title, indexInApp: 0, displayUUID: "AAA",
                 frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600),
                 spaceOrdinalOnDisplay: desktop, isMinimized: false, isFullScreen: false,
                 isHidden: false, isOnAllSpaces: false)
}

private func open(_ id: UInt32, _ bundle: String, desktop: Int?, title: String = "T",
                  minimized: Bool = false, index: Int = 0) -> LiveWindow {
    LiveWindow(id: id, bundleID: bundle, appName: bundle, title: title, indexInApp: index, displayUUID: "AAA",
               frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600),
               spaceOrdinalOnDisplay: desktop, isMinimized: minimized, isFullScreen: false,
               isHidden: false, isOnAllSpaces: false)
}

private func caps(desktops: Int, canCreate: Bool = true, cap: Int = 8) -> PlannerCapabilities {
    PlannerCapabilities(spacesAvailable: true, frameTolerance: 2, launchTimeout: 15,
                        desktopCounts: ["AAA": desktops], canCreateDesktop: canCreate, leftoverCap: cap)
}

private func moves(_ plan: [RestoreAction]) -> [UInt32: Int] {
    var out: [UInt32: Int] = [:]
    for case .moveToSpace(let id, _, let ordinal) in plan { out[id] = ordinal }
    return out
}

// MARK: - Which desktop leftovers go to

@Test func aFreeLastDesktopIsReusedRatherThanAddingAnother() {
    // What keeps a second restore from adding a second desktop: last time's
    // leftovers already sit on the free last desktop.
    #expect(RestorePlanner.leftoverDesktop(desktopCount: 6, recordedOrdinals: [1, 2, 3], canCreate: true)! == (6, false))
}

@Test func aNewDesktopIsAddedWhenTheLastOneHoldsPartOfTheLayout() {
    #expect(RestorePlanner.leftoverDesktop(desktopCount: 5, recordedOrdinals: [1, 5], canCreate: true)! == (6, true))
}

@Test func withNoFreeDesktopAndNoWayToAddOneThereIsNowhereToPutLeftovers() {
    #expect(RestorePlanner.leftoverDesktop(desktopCount: 5, recordedOrdinals: [5], canCreate: false) == nil)
}

@Test func aSingleDesktopIsNeverItsOwnSpare() {
    // Desktop 1 alone: "the last desktop" is the one the layout lives on.
    #expect(RestorePlanner.leftoverDesktop(desktopCount: 1, recordedOrdinals: [], canCreate: true)! == (2, true))
}

// MARK: - Planning

@Test func aWindowFromAnAppNotInTheLayoutIsMovedToANewDesktopInsteadOfHidden() {
    let plan = RestorePlanner.planPlacement(profile: layout([recorded("com.a", desktop: 1)]),
                                            live: [open(1, "com.a", desktop: 1), open(9, "com.new", desktop: 1)],
                                            capabilities: caps(desktops: 1))
    #expect(plan.contains(.createDesktop(displayUUID: "AAA")))
    #expect(moves(plan)[9] == 2)
    #expect(!plan.contains(.hideApp(bundleID: "com.new")))
    // The desktop must exist before anything is moved onto it.
    let create = plan.firstIndex(of: .createDesktop(displayUUID: "AAA"))!
    let move = plan.firstIndex(of: .moveToSpace(windowID: 9, displayUUID: "AAA", ordinal: 2))!
    #expect(create < move)
}

@Test func anExtraWindowOfARecordedAppIsMovedToo() {
    // Two Terminal windows open, one recorded: the second was not open then.
    let plan = RestorePlanner.planPlacement(
        profile: layout([recorded("com.term", desktop: 1, title: "main")]),
        live: [open(1, "com.term", desktop: 1, title: "main"),
               open(2, "com.term", desktop: 1, title: "scratch", index: 1)],
        capabilities: caps(desktops: 3))
    #expect(moves(plan) == [2: 3])
    #expect(!plan.contains(.createDesktop(displayUUID: "AAA")))   // desktop 3 is free
}

@Test func leftoversAlreadyOnTheSpareDesktopStayPut() {
    let plan = RestorePlanner.planPlacement(profile: layout([recorded("com.a", desktop: 1)]),
                                            live: [open(1, "com.a", desktop: 1), open(9, "com.new", desktop: 4)],
                                            capabilities: caps(desktops: 4))
    #expect(moves(plan).isEmpty)
    #expect(!plan.contains(.createDesktop(displayUUID: "AAA")))
}

@Test func overTheCapLeftoversAreLeftAndTheUserIsToldWhy() {
    let live = [open(1, "com.a", desktop: 1)] + (10...15).map { open(UInt32($0), "com.new", desktop: 1, index: $0) }
    let plan = RestorePlanner.planPlacement(profile: layout([recorded("com.a", desktop: 1)]),
                                            live: live, capabilities: caps(desktops: 2, cap: 3))
    #expect(moves(plan).isEmpty)
    #expect(plan.contains { if case .note(let m) = $0 { return m.contains("6 window(s)") } else { return false } })
    // Left where they are, so the old behaviour applies: the stray app is hidden.
    #expect(plan.contains(.hideApp(bundleID: "com.new")))
}

@Test func minimizedOrUnreadableLeftoversAreNotDragged() {
    let plan = RestorePlanner.planPlacement(
        profile: layout([recorded("com.a", desktop: 1)]),
        live: [open(1, "com.a", desktop: 1),
               open(8, "com.new", desktop: 1, minimized: true),
               open(9, "com.other", desktop: nil)],
        capabilities: caps(desktops: 2))
    #expect(moves(plan).isEmpty)
}

@Test func withLeftoverMovingOffNothingChangesFromTheOldBehaviour() {
    // Undo plans with the cap at zero: it must never add a desktop.
    let plan = RestorePlanner.planPlacement(profile: layout([recorded("com.a", desktop: 1)]),
                                            live: [open(1, "com.a", desktop: 1), open(9, "com.new", desktop: 1)],
                                            capabilities: caps(desktops: 1, cap: 0))
    #expect(moves(plan).isEmpty)
    #expect(plan.contains(.hideApp(bundleID: "com.new")))
}

// MARK: - Time estimate

@Test func aMoveCostsAJumpOutTheCarriedHopsAndAJumpBack() {
    // Standing on 1, window on 2, going to 4: jump out, carry 2 desktops, jump back.
    #expect(abs(MoveEstimate.seconds(standingOn: 1, windowOn: 2, to: 4)
                - (2 * MoveEstimate.perJump + 2 * MoveEstimate.perHop + MoveEstimate.perMove)) < 1e-9)
    // Already standing on the window's desktop: no jump out.
    #expect(abs(MoveEstimate.seconds(standingOn: 1, windowOn: 1, to: 3)
                - (MoveEstimate.perJump + 2 * MoveEstimate.perHop + MoveEstimate.perMove)) < 1e-9)
    #expect(MoveEstimate.seconds(standingOn: 1, windowOn: 3, to: 3) == 0)
}

/// A control+N carry is one switch however far (measured: two desktops, 1.43s
/// a move in all), so the countdown counts one hop for it.
@Test func aControlDigitCarryCostsOneHopHoweverFar() {
    #expect(abs(MoveEstimate.seconds(standingOn: 3, windowOn: 3, to: 1, byShortcut: true)
                - (MoveEstimate.perJump + MoveEstimate.perHop + MoveEstimate.perMove)) < 1e-9)
    #expect(abs(MoveEstimate.seconds(standingOn: 1, windowOn: 1, to: 8, byShortcut: true)
                - (MoveEstimate.perJump + MoveEstimate.perHop + MoveEstimate.perMove)) < 1e-9)
    #expect(MoveEstimate.seconds(standingOn: 1, windowOn: 3, to: 3, byShortcut: true) == 0)
    // Without the shortcut, every desktop crossed is a hop, as before.
    #expect(abs(MoveEstimate.seconds(standingOn: 1, windowOn: 1, to: 8, byShortcut: false)
                - (MoveEstimate.perJump + 7 * MoveEstimate.perHop + MoveEstimate.perMove)) < 1e-9)
}

@Test func byDefaultEveryLeftoverIsMovedHoweverMany() {
    // No cap by default, even with many more windows open than the layout holds.
    let live = [open(1, "com.a", desktop: 1)] + (10...49).map { open(UInt32($0), "com.new", desktop: 1, index: $0) }
    let defaults = PlannerCapabilities(spacesAvailable: true, desktopCounts: ["AAA": 2])
    let plan = RestorePlanner.planPlacement(profile: layout([recorded("com.a", desktop: 1)]),
                                            live: live, capabilities: defaults)
    #expect(moves(plan).count == 40)
    #expect(!plan.contains { if case .note(let m) = $0 { return m.contains("left where they are") } else { return false } })
}

// MARK: - Apps the recording could not read
//
// Fusion has answered Accessibility with 0 windows during a recording, so the
// layout held none of its windows. A restore must not treat them as "not in the
// layout" and drag them to the spare desktop.

@Test func anAppUnreadableAtRecordTimeIsNeitherMovedAsideNorHidden() {
    var profile = layout([recorded("com.finder", desktop: 1)])
    profile.unreadableBundles = ["com.fusion"]
    let live = [open(1, "com.finder", desktop: 1), open(194, "com.fusion", desktop: 1),
                open(329, "com.fusion", desktop: 1, title: "", index: 1)]
    let plan = RestorePlanner.planPlacement(profile: profile, live: live, capabilities: caps(desktops: 3))
    #expect(moves(plan).isEmpty)
    #expect(!plan.contains(.hideApp(bundleID: "com.fusion")))
    #expect(plan.filter { if case .note(let m) = $0 { return m.contains("did not answer") } else { return false } }.count == 1)
}

@Test func extraWindowsOfAPartlyReadAppAreLeftAloneToo() {
    var profile = layout([recorded("com.fusion", desktop: 1, title: "bracket")])
    profile.unreadableBundles = ["com.fusion"]
    let live = [open(194, "com.fusion", desktop: 1, title: "bracket"),
                open(330, "com.fusion", desktop: 1, title: "", index: 1)]
    let plan = RestorePlanner.planPlacement(profile: profile, live: live, capabilities: caps(desktops: 3))
    #expect(moves(plan)[330] == nil)
}

@Test func anUnreadableAppIsSavedWithTheLayoutAndReadBack() throws {
    var profile = layout([recorded("com.finder", desktop: 1)])
    profile.unreadableBundles = ["com.fusion"]
    let data = try JSONEncoder().encode(profile)
    #expect(try JSONDecoder().decode(Profile.self, from: data).unreadableBundles == ["com.fusion"])
}

// MARK: - A window inside another window of its app

/// Chess's board overlay sits exactly inside Chess's window (measured:
/// 420,192 700x525 inside 420,160 700x557). It has no title bar, so dragging
/// it as a leftover would fail every restore ("no part of its title bar would
/// drag it"); it goes wherever its window goes.
@Test func aWindowInsideAnotherOfItsAppIsNeverMovedAsALeftover() {
    var main = open(1, "com.apple.Chess", desktop: 2)
    main.frameInDisplay = Rect(x: 420, y: 160, width: 700, height: 557)
    var overlay = open(2, "com.apple.Chess", desktop: 2, title: "")
    overlay.frameInDisplay = Rect(x: 420, y: 192, width: 700, height: 525)
    var record = recorded("com.apple.Chess", desktop: 2)
    record.frameInDisplay = main.frameInDisplay
    let plan = RestorePlanner.planPlacement(profile: layout([record]), live: [main, overlay], capabilities: caps(desktops: 4))
    #expect(moves(plan)[2] == nil, "the overlay was planned as a leftover")
    // A second real window of the app, beside the first, still is one.
    var beside = open(3, "com.apple.Chess", desktop: 2, title: "")
    beside.frameInDisplay = Rect(x: 1200, y: 160, width: 200, height: 300)
    let withBeside = RestorePlanner.planPlacement(profile: layout([record]), live: [main, overlay, beside],
                                                  capabilities: caps(desktops: 4))
    #expect(moves(withBeside)[3] == 4)
    #expect(moves(withBeside)[2] == nil)
}

// MARK: - A second restore
//
// An app that the restore before moved to the spare desktop has no move left to
// plan. It must not count as one that could not be moved aside, and be hidden.

@Test func aSecondRestoreLeavesTheAppsTheFirstOneMovedAsideAlone() {
    let profile = layout([recorded("com.a", desktop: 1)])
    var live = [open(1, "com.a", desktop: 1), open(9, "com.new", desktop: 1)]
    let first = RestorePlanner.planPlacement(profile: profile, live: live, capabilities: caps(desktops: 1))
    #expect(moves(first) == [9: 2])
    live[1].spaceOrdinalOnDisplay = 2   // what the first restore did
    #expect(RestorePlanner.planPlacement(profile: profile, live: live, capabilities: caps(desktops: 2)) == [])
}

@Test func anAppAsideIsKeptWhileAnotherIsStillMovedOrHidden() {
    // One already aside, one to move, one that cannot be moved (minimized).
    let plan = RestorePlanner.planPlacement(
        profile: layout([recorded("com.a", desktop: 1)]),
        live: [open(1, "com.a", desktop: 1), open(7, "com.aside", desktop: 3),
               open(8, "com.new", desktop: 1), open(9, "com.docked", desktop: 3, minimized: true)],
        capabilities: caps(desktops: 3))
    #expect(moves(plan) == [8: 3])
    #expect(plan.filter { if case .hideApp = $0 { return true } else { return false } } == [.hideApp(bundleID: "com.docked")])
}

@Test func overTheCapOnlyAppsWithNothingLeftBehindCountAsAside() {
    // com.new keeps windows among the layout's, so it is hidden as before;
    // com.aside has its only window on the spare desktop.
    let live = [open(1, "com.a", desktop: 1), open(7, "com.aside", desktop: 2), open(8, "com.new", desktop: 2)]
        + (10...13).map { open(UInt32($0), "com.new", desktop: 1, index: $0) }
    let plan = RestorePlanner.planPlacement(profile: layout([recorded("com.a", desktop: 1)]),
                                            live: live, capabilities: caps(desktops: 2, cap: 3))
    #expect(plan.contains(.hideApp(bundleID: "com.new")))
    #expect(!plan.contains(.hideApp(bundleID: "com.aside")))
}
