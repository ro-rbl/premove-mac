import Testing
@testable import PremoveKit

// Two displays as measured: the MacBook (main, 1710x1112 pt @2x)
// and the iMac over AirPlay to its right, tops aligned (1920x1080 @1x).
private let macbook = DisplayInfo(uuid: "MAC", widthPx: 3420, heightPx: 2224,
                                  originX: 0, originY: 0, scale: 2, isMain: true)
private let imac = DisplayInfo(uuid: "IMAC", widthPx: 1920, heightPx: 1080,
                               originX: 1710, originY: 0, scale: 1, isMain: false)

// MARK: - Same displays, any arrangement

@Test func rearrangedDisplaysAreTheSameDisplays() {
    // The iMac dragged to the MacBook's left in System Settings: same screens,
    // so its layout must still restore — frames are stored per display.
    var moved = imac
    moved.originX = -1920
    let recorded = DisplayFingerprint(displays: [macbook, imac])
    let now = DisplayFingerprint(displays: [macbook, moved])
    #expect(now.id != recorded.id)          // the stored hash still tells them apart
    #expect(now.sameDisplays(as: recorded))
}

@Test func aMissingDisplayIsNotTheSameDisplays() {
    let recorded = DisplayFingerprint(displays: [macbook, imac])
    #expect(!DisplayFingerprint(displays: [macbook]).sameDisplays(as: recorded))
}

@Test func anAddedDisplayIsNotTheSameDisplays() {
    // A MacBook-only layout does not restore with the iMac attached: that is
    // the other layout's job.
    let recorded = DisplayFingerprint(displays: [macbook])
    #expect(!DisplayFingerprint(displays: [macbook, imac]).sameDisplays(as: recorded))
}

@Test func differenceNamesMissingAndAdded() {
    let other = DisplayInfo(uuid: "TV", widthPx: 3840, heightPx: 2160,
                            originX: -1920, originY: 0, scale: 2, isMain: false)
    let recorded = DisplayFingerprint(displays: [macbook, imac])
    let now = DisplayFingerprint(displays: [macbook, other])
    let diff = now.difference(from: recorded)
    #expect(diff.missing.map(\.uuid) == ["IMAC"])
    #expect(diff.added.map(\.uuid) == ["TV"])
}

@Test func changedDisplaysReportsAResizeButNotAMove() {
    var rescaled = imac
    rescaled.widthPx = 2560; rescaled.heightPx = 1440
    var moved = macbook
    moved.originY = 50
    let recorded = DisplayFingerprint(displays: [macbook, imac])
    let changes = DisplayFingerprint(displays: [moved, rescaled]).changedDisplays(since: recorded)
    #expect(changes.map(\.now.uuid) == ["IMAC"])
    #expect(changes.first?.then.widthPx == 1920)
}

@Test func aResizedDisplayGetsANoteAndAMovedOneDoesNot() {
    var rescaled = imac
    rescaled.widthPx = 2560; rescaled.heightPx = 1440
    var moved = macbook
    moved.originX = 1920
    let notes = DisplayFingerprint.changeNotes(recorded: DisplayFingerprint(displays: [macbook, imac]),
                                               now: DisplayFingerprint(displays: [moved, rescaled]))
    #expect(notes == ["Display IMAC was 1920x1080 when this layout was recorded and is 2560x1440 now; "
                      + "windows on it may not fit exactly."])
}

// MARK: - Planner: a desktop number belongs to a display

private let recordedFrame = Rect(x: 40, y: 60, width: 900, height: 700)

private func onIMac(desktop: Int?) -> WindowRecord {
    WindowRecord(bundleID: "com.claude", appName: "Claude", title: "Session", indexInApp: 0,
                 displayUUID: "IMAC", frameInDisplay: recordedFrame,
                 spaceOrdinalOnDisplay: desktop, isMinimized: false, isFullScreen: false,
                 isHidden: false, isOnAllSpaces: false)
}

private func liveOnMacBook(desktop: Int?) -> LiveWindow {
    // Same display-relative frame as recorded: only the display is wrong.
    LiveWindow(id: 7, bundleID: "com.claude", appName: "Claude", title: "Session", indexInApp: 0,
               displayUUID: "MAC", frameInDisplay: recordedFrame,
               spaceOrdinalOnDisplay: desktop, isMinimized: false, isFullScreen: false,
               isHidden: false, isOnAllSpaces: false)
}

private func twoDisplayLayout(_ records: [WindowRecord]) -> Profile {
    Profile(name: "desk", displayFingerprint: DisplayFingerprint(displays: [macbook, imac]), windows: records)
}

private let canMove = PlannerCapabilities(spacesAvailable: true, frameTolerance: 2, launchTimeout: 15,
                                          desktopCounts: ["MAC": 5, "IMAC": 1])

@Test func sameDesktopNumberOnAnotherDisplayIsStillMoved() {
    // MacBook desktop 1 is not iMac desktop 1. Comparing the numbers alone
    // emitted no move, and the frame write dropped the window on whatever
    // desktop the iMac happened to show.
    let plan = RestorePlanner.planPlacement(profile: twoDisplayLayout([onIMac(desktop: 1)]),
                                            live: [liveOnMacBook(desktop: 1)], capabilities: canMove)
    #expect(plan.contains(.moveToSpace(windowID: 7, displayUUID: "IMAC", ordinal: 1)))
}

@Test func aWindowOnTheWrongDisplayIsCarriedAcrossBeforeItsDesktopMove() {
    // The drag only moves a window between desktops of the display it is on,
    // so the frame write that carries it to the iMac must come first.
    let plan = RestorePlanner.planPlacement(profile: twoDisplayLayout([onIMac(desktop: 1)]),
                                            live: [liveOnMacBook(desktop: 3)], capabilities: canMove)
    let frame = RestoreAction.setFrame(windowID: 7, displayUUID: "IMAC", frameInDisplay: recordedFrame)
    #expect(plan == [frame, .moveToSpace(windowID: 7, displayUUID: "IMAC", ordinal: 1), frame])
}

@Test func crossDisplayWithoutDesktopMovesIsJustAFrame() {
    let noMoves = PlannerCapabilities(spacesAvailable: false, frameTolerance: 2, launchTimeout: 15)
    let plan = RestorePlanner.planPlacement(profile: twoDisplayLayout([onIMac(desktop: 1)]),
                                            live: [liveOnMacBook(desktop: 3)], capabilities: noMoves)
    #expect(plan.filter { if case .limitation = $0 { return false } else { return true } }
            == [.setFrame(windowID: 7, displayUUID: "IMAC", frameInDisplay: recordedFrame)])
}

@Test func theDesktopBonusNeedsTheSameDisplay() {
    let record = onIMac(desktop: 2)
    var sameDisplay = liveOnMacBook(desktop: 2)
    sameDisplay.displayUUID = "IMAC"
    #expect(Matcher.score(record, sameDisplay) == Matcher.score(record, liveOnMacBook(desktop: 2))
                                                  + Matcher.sameDesktopBonus)
}

// MARK: - Adding a desktop only where it was measured

private func leftoverOnIMac(desktop: Int) -> LiveWindow {
    LiveWindow(id: 9, bundleID: "com.stray", appName: "Stray", title: "S", indexInApp: 0,
               displayUUID: "IMAC", frameInDisplay: recordedFrame,
               spaceOrdinalOnDisplay: desktop, isMinimized: false, isFullScreen: false,
               isHidden: false, isOnAllSpaces: false)
}

private func creating(imacDesktops: Int) -> PlannerCapabilities {
    PlannerCapabilities(spacesAvailable: true, frameTolerance: 2, launchTimeout: 15,
                        desktopCounts: ["MAC": 5, "IMAC": imacDesktops], canCreateDesktop: true,
                        desktopCreationDisplays: ["MAC"])
}

@Test func noDesktopIsAddedOnADisplayWhereAddingWasNotMeasured() {
    // Mission Control's "+" was only measured on the main display. Planning
    // one on the iMac was a certain failure, followed by a move to a desktop
    // that does not exist.
    let plan = RestorePlanner.planPlacement(profile: twoDisplayLayout([onIMac(desktop: 1)]),
                                            live: [leftoverOnIMac(desktop: 1)],
                                            capabilities: creating(imacDesktops: 1))
    #expect(!plan.contains { if case .createDesktop = $0 { return true } else { return false } })
    #expect(!plan.contains { if case .moveToSpace = $0 { return true } else { return false } })
}

@Test func aFreeLastDesktopOnTheOtherDisplayIsStillUsed() {
    let plan = RestorePlanner.planPlacement(profile: twoDisplayLayout([onIMac(desktop: 1)]),
                                            live: [leftoverOnIMac(desktop: 1)],
                                            capabilities: creating(imacDesktops: 2))
    #expect(plan.contains(.moveToSpace(windowID: 9, displayUUID: "IMAC", ordinal: 2)))
    #expect(!plan.contains { if case .createDesktop = $0 { return true } else { return false } })
}

@Test func theMainDisplayCanStillAddADesktop() {
    var leftover = leftoverOnIMac(desktop: 1)
    leftover.displayUUID = "MAC"
    var record = onIMac(desktop: 1)
    record.displayUUID = "MAC"
    var caps = creating(imacDesktops: 1)
    caps.desktopCounts["MAC"] = 1
    let plan = RestorePlanner.planPlacement(profile: twoDisplayLayout([record]), live: [leftover],
                                            capabilities: caps)
    #expect(plan.contains(.createDesktop(displayUUID: "MAC")))
}

// MARK: - verify: the wrong display is not ok

@Test func aWindowOnTheWrongDisplayIsNotOk() {
    // Frames are display-relative, so a window on the MacBook at the spot it
    // was recorded at on the iMac compares as zero drift. It is not in place.
    var live = liveOnMacBook(desktop: 1)
    live.spaceOrdinalOnDisplay = nil
    let rows = LayoutDiff.compare(profile: twoDisplayLayout([onIMac(desktop: 1)]), live: [live], tolerance: 2)
    #expect(rows.map(\.verdict) == [.wrongDisplay])
}

@Test func desktopNumbersOnDifferentDisplaysAreNotCompared() {
    // Desktop 1 on the MacBook "matches" desktop 1 on the iMac only by number.
    let rows = LayoutDiff.compare(profile: twoDisplayLayout([onIMac(desktop: 1)]),
                                  live: [liveOnMacBook(desktop: 1)], tolerance: 2)
    #expect(rows.map(\.verdict) == [.wrongDisplay])
    #expect(LayoutDiff.render(rows).contains("Not matching: 1 wrongDisplay"))
}

@Test func theRightDisplayAndDesktopIsStillOk() {
    var live = liveOnMacBook(desktop: 1)
    live.displayUUID = "IMAC"
    let rows = LayoutDiff.compare(profile: twoDisplayLayout([onIMac(desktop: 1)]), live: [live], tolerance: 2)
    #expect(rows.map(\.verdict) == [.ok])
}
