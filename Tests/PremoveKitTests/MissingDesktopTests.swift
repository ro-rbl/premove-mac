import Foundation
import Testing
@testable import PremoveKit

// A layout recorded with an iMac on 5 desktops: after a disconnect macOS moves
// them to the MacBook, and the reconnected iMac has 2. Every move to the others
// would fail with "desktop 3 does not exist on this display (it has 2)", so
// restore adds the desktops a move needs, on
// whichever display needs them, before moving anything there.

private let mac = DisplayInfo(uuid: "MAC", widthPx: 3420, heightPx: 2224, originX: -1710, originY: 0, scale: 2, isMain: false)
private let imac = DisplayInfo(uuid: "IMAC", widthPx: 3840, heightPx: 2160, originX: 0, originY: 0, scale: 2, isMain: true)

private func rec(_ id: Int, on display: String, desktop: Int, app: String = "com.a") -> WindowRecord {
    WindowRecord(bundleID: app, appName: app, title: "w\(id)", indexInApp: id, displayUUID: display,
                 frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600), spaceOrdinalOnDisplay: desktop,
                 isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
}

private func live(_ id: UInt32, on display: String, desktop: Int, app: String = "com.a", index: Int? = nil) -> LiveWindow {
    LiveWindow(id: id, bundleID: app, appName: app, title: "w\(index ?? Int(id))", indexInApp: index ?? Int(id),
               displayUUID: display, frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600),
               spaceOrdinalOnDisplay: desktop, isMinimized: false, isFullScreen: false,
               isHidden: false, isOnAllSpaces: false)
}

private func desk(_ records: [WindowRecord]) -> Profile {
    Profile(name: "desk", displayFingerprint: DisplayFingerprint(displays: [mac, imac]), windows: records)
}

private func caps(imac: Int, mac: Int = 7, creatable: Set<String>? = nil, canCreate: Bool = true) -> PlannerCapabilities {
    PlannerCapabilities(spacesAvailable: true, desktopCounts: ["IMAC": imac, "MAC": mac],
                        canCreateDesktop: canCreate, desktopCreationDisplays: creatable)
}

private func creates(_ plan: [RestoreAction], on display: String) -> Int {
    plan.filter { $0 == .createDesktop(displayUUID: display) }.count
}

@Test func missingDesktopsAreAddedBeforeAnyMoveThatNeedsThem() {
    let plan = RestorePlanner.planPlacement(
        profile: desk([rec(1, on: "IMAC", desktop: 3), rec(2, on: "IMAC", desktop: 4)]),
        live: [live(1, on: "IMAC", desktop: 1), live(2, on: "IMAC", desktop: 1)], capabilities: caps(imac: 2))
    #expect(creates(plan, on: "IMAC") == 2)
    let lastCreate = plan.lastIndex(of: .createDesktop(displayUUID: "IMAC"))!
    let firstMove = plan.firstIndex { if case .moveToSpace = $0 { return true } else { return false } }!
    #expect(lastCreate < firstMove)
    #expect(plan.contains(.moveToSpace(windowID: 1, displayUUID: "IMAC", ordinal: 3)))
    #expect(plan.contains(.moveToSpace(windowID: 2, displayUUID: "IMAC", ordinal: 4)))
}

@Test func onlyPlannedMovesCountNotRecordsWithNoWindow() {
    // Nothing open belongs on desktop 5, so desktop 5 is not added.
    let plan = RestorePlanner.planPlacement(
        profile: desk([rec(1, on: "IMAC", desktop: 3), rec(2, on: "IMAC", desktop: 5, app: "com.gone")]),
        live: [live(1, on: "IMAC", desktop: 1)], capabilities: caps(imac: 2))
    #expect(creates(plan, on: "IMAC") == 1)
}

@Test func nothingIsAddedWhenEveryWindowIsAlreadyHome() {
    let plan = RestorePlanner.planPlacement(profile: desk([rec(1, on: "IMAC", desktop: 4)]),
                                            live: [live(1, on: "IMAC", desktop: 4)], capabilities: caps(imac: 4))
    #expect(creates(plan, on: "IMAC") == 0)
}

@Test func aWindowCrossingDisplaysAlsoGetsItsDesktopAdded() {
    // On a MacBook desktop macOS took over from the iMac; recorded on iMac desktop 4.
    let plan = RestorePlanner.planPlacement(profile: desk([rec(1, on: "IMAC", desktop: 4)]),
                                            live: [live(1, on: "MAC", desktop: 6)], capabilities: caps(imac: 2))
    #expect(creates(plan, on: "IMAC") == 2)
    #expect(plan.contains(.moveToSpace(windowID: 1, displayUUID: "IMAC", ordinal: 4)))
}

@Test func whereADesktopCannotBeAddedTheMoveIsNotPlannedAndTheUserIsTold() {
    let plan = RestorePlanner.planPlacement(profile: desk([rec(1, on: "IMAC", desktop: 4)]),
                                            live: [live(1, on: "IMAC", desktop: 1)],
                                            capabilities: caps(imac: 2, canCreate: false))
    #expect(creates(plan, on: "IMAC") == 0)
    #expect(!plan.contains { if case .moveToSpace = $0 { return true } else { return false } })
    #expect(plan.contains { if case .missingDesktop(let m, 1) = $0 { return m.contains("w1") && m.contains("only 2 desktops") } else { return false } })
}

@Test func leftoversGoAfterTheAddedDesktopsAndAddAtMostOneMore() {
    // Desk needs iMac desktops 3 and 4; a window not in the layout sits on iMac
    // desktop 1. After adding 3 and 4, the last desktop holds layout windows,
    // so exactly one more is added for the leftover — not two.
    let plan = RestorePlanner.planPlacement(
        profile: desk([rec(1, on: "IMAC", desktop: 3), rec(2, on: "IMAC", desktop: 4)]),
        live: [live(1, on: "IMAC", desktop: 1), live(2, on: "IMAC", desktop: 1),
               live(9, on: "IMAC", desktop: 1, app: "com.stray")],
        capabilities: caps(imac: 2))
    #expect(creates(plan, on: "IMAC") == 3)
    #expect(plan.contains(.moveToSpace(windowID: 9, displayUUID: "IMAC", ordinal: 5)))
}

@Test func aWindowWhoseDesktopCannotBeReadAddsNothing() {
    // Full screen or on every desktop: the drag cannot carry it, so no move.
    var w = live(1, on: "IMAC", desktop: 1)
    w.spaceOrdinalOnDisplay = nil
    let plan = RestorePlanner.planPlacement(profile: desk([rec(1, on: "IMAC", desktop: 4)]), live: [w],
                                            capabilities: caps(imac: 2))
    #expect(creates(plan, on: "IMAC") == 0)
}

@Test func theSameDesktopNumberOnTheOtherDisplayStillNeedsItAdded() {
    // MacBook desktop 3 is not iMac desktop 3, and the iMac has only 2.
    let plan = RestorePlanner.planPlacement(profile: desk([rec(1, on: "IMAC", desktop: 3)]),
                                            live: [live(1, on: "MAC", desktop: 3)], capabilities: caps(imac: 2))
    #expect(creates(plan, on: "IMAC") == 1)
}

// MARK: - Desktops only a skipped window needed
//
// An app macOS refuses to let be dragged is skipped. Were desktops counted from
// its moves all the same, a restore would click Mission Control's "+" for a
// window it then skips and leave an empty desktop behind.

private let chrome = "com.google.Chrome"

/// A full restore's plan as it is carried out while macOS refuses Chrome's
/// drags: only Chrome is skipped, unless it can be moved `whole`.
private func restorePlan(_ records: [WindowRecord], _ windows: [LiveWindow],
                         _ capabilities: PlannerCapabilities, whole: Bool = false) -> [RestoreAction] {
    var apps = UngrabbableApps()
    apps.remember(bundleID: chrome, version: "159", session: "login", now: Date(timeIntervalSince1970: 0))
    return apps.planPlacement(profile: desk(records), live: windows, capabilities: capabilities,
                              version: { _ in "159" }, session: "login", movesWhole: { _ in whole })
}

private func moves(_ plan: [RestoreAction]) -> [UInt32: Int] {
    var out: [UInt32: Int] = [:]
    for case .moveToSpace(let id, _, let ordinal) in plan { out[id] = ordinal }
    return out
}

private func skipped(_ plan: [RestoreAction]) -> [UInt32] {
    var out: [UInt32] = []
    for case .cannotGrab(_, let ids) in plan { out += ids }
    return out
}

@Test func aSkippedWindowAddsNoDesktop() {
    let plan = restorePlan([rec(1, on: "IMAC", desktop: 4, app: chrome)],
                           [live(1, on: "IMAC", desktop: 1, app: chrome)], caps(imac: 2))
    #expect(creates(plan, on: "IMAC") == 0)
    #expect(moves(plan).isEmpty)
    // Its row says why it stays; "one cannot be added there" is not why.
    #expect(skipped(plan) == [1])
    #expect(!plan.contains { if case .missingDesktop = $0 { return true } else { return false } })
}

@Test func aDesktopIsAddedForAnAppThatMovesAsAWhole() {
    // Refused, but its one window goes with the app, so desktops 3 and 4 are
    // needed after all. With a second window elsewhere it stays, as before.
    let records = [rec(1, on: "IMAC", desktop: 4, app: chrome)]
    let alone = restorePlan(records, [live(1, on: "IMAC", desktop: 1, app: chrome)], caps(imac: 2), whole: true)
    #expect(creates(alone, on: "IMAC") == 2)
    #expect(moves(alone) == [1: 4])
    #expect(skipped(alone).isEmpty)
    let two = restorePlan(records + [rec(2, on: "IMAC", desktop: 1, app: chrome)],
                          [live(1, on: "IMAC", desktop: 1, app: chrome), live(2, on: "IMAC", desktop: 1, app: chrome)],
                          caps(imac: 2), whole: true)
    #expect(creates(two, on: "IMAC") == 0)
    #expect(moves(two).isEmpty)
    #expect(skipped(two).count == 1)
}

@Test func desktopsAreStillAddedForTheWindowsThatMove() {
    // iMac: Chrome belongs on 5 and com.a on 4, so 3 and 4 are added, not 5.
    // MacBook: only Chrome belongs on a new desktop, so none is added.
    let plan = restorePlan([rec(1, on: "IMAC", desktop: 5, app: chrome), rec(2, on: "IMAC", desktop: 4),
                            rec(3, on: "MAC", desktop: 8, app: chrome)],
                           [live(1, on: "IMAC", desktop: 1, app: chrome), live(2, on: "IMAC", desktop: 1),
                            live(3, on: "MAC", desktop: 1, app: chrome)], caps(imac: 2, mac: 7))
    #expect(creates(plan, on: "IMAC") == 2)
    #expect(creates(plan, on: "MAC") == 0)
    #expect(moves(plan) == [2: 4])
    // Desktop 4 is Chrome's alone, but there is no fifth without a fourth.
    let further = restorePlan([rec(1, on: "IMAC", desktop: 4, app: chrome), rec(2, on: "IMAC", desktop: 5)],
                              [live(1, on: "IMAC", desktop: 1, app: chrome), live(2, on: "IMAC", desktop: 1)],
                              caps(imac: 3))
    #expect(creates(further, on: "IMAC") == 2)
    #expect(moves(further) == [2: 5])
}

@Test func aSkippedLeftoverAddsNoDesktop() {
    // Chrome is not in this layout, and com.a keeps the last desktop.
    let records = [rec(2, on: "IMAC", desktop: 2)]
    let windows = [live(2, on: "IMAC", desktop: 2), live(9, on: "IMAC", desktop: 1, app: chrome)]
    let plan = restorePlan(records, windows, caps(imac: 2))
    #expect(creates(plan, on: "IMAC") == 0)
    // Otherwise as before: it is named in a row, and its app is not hidden.
    #expect(skipped(plan) == [9])
    #expect(!plan.contains(.hideApp(bundleID: chrome)))
    // A leftover beside it that does move still gets its desktop.
    let both = restorePlan(records, windows + [live(10, on: "IMAC", desktop: 1, app: "com.stray")], caps(imac: 2))
    #expect(creates(both, on: "IMAC") == 1)
    #expect(moves(both) == [10: 3])
    #expect(skipped(both) == [9])
}

@Test func aLeftoverIsNotNumberedAfterASkippedWindowsDesktop() {
    // Chrome belongs on desktop 4 and stays on 1. com.a keeps desktop 3, so
    // the leftover's own desktop is the fourth, not a fifth.
    let plan = restorePlan([rec(1, on: "IMAC", desktop: 4, app: chrome), rec(2, on: "IMAC", desktop: 3)],
                           [live(1, on: "IMAC", desktop: 1, app: chrome), live(2, on: "IMAC", desktop: 3),
                            live(9, on: "IMAC", desktop: 1, app: "com.stray")], caps(imac: 3))
    #expect(creates(plan, on: "IMAC") == 1)
    #expect(moves(plan) == [9: 4])
}

@Test func aSecondRestoreAddsNoDesktopEither() {
    // The first puts the leftover on a new desktop 4, the number the layout has
    // for Chrome. Were that desktop then taken for the layout's, the second
    // would add a fifth, move the leftover on and leave the fourth empty.
    let records = [rec(1, on: "IMAC", desktop: 4, app: chrome), rec(2, on: "IMAC", desktop: 3)]
    var windows = [live(1, on: "IMAC", desktop: 1, app: chrome), live(2, on: "IMAC", desktop: 3),
                   live(9, on: "IMAC", desktop: 1, app: "com.stray")]
    let first = restorePlan(records, windows, caps(imac: 3))
    for i in windows.indices { if let to = moves(first)[windows[i].id] { windows[i].spaceOrdinalOnDisplay = to } }
    let second = restorePlan(records, windows, caps(imac: 3 + creates(first, on: "IMAC")))
    #expect(creates(second, on: "IMAC") == 0)
    #expect(moves(second).isEmpty)
}

@Test func aLastDesktopOnlyASkippedWindowBelongsOnIsFreeForLeftovers() {
    // Nothing of the layout gets to desktop 3, so the leftover needs no fourth.
    let records = [rec(1, on: "IMAC", desktop: 3, app: chrome)]
    let away = restorePlan(records, [live(1, on: "IMAC", desktop: 1, app: chrome),
                                     live(9, on: "IMAC", desktop: 1, app: "com.stray")], caps(imac: 3))
    #expect(creates(away, on: "IMAC") == 0)
    #expect(moves(away) == [9: 3])
    // Dragged there by hand, Chrome has it to itself again.
    let home = restorePlan(records, [live(1, on: "IMAC", desktop: 3, app: chrome),
                                     live(9, on: "IMAC", desktop: 3, app: "com.stray")], caps(imac: 3))
    #expect(creates(home, on: "IMAC") == 1)
    #expect(moves(home) == [9: 4])
}
