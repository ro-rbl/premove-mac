import Testing
@testable import PremoveKit

// Five user desktops whose space ids are NOT in ordinal order, as on a real
// Mac whose desktops were added and removed over time, which is why every assertion below names
// ordinals and ids separately.
private let userSpaces: [UInt64] = [3, 5, 4, 6, 7]

// MARK: - Planning the walk

@Test func theWalkStartsOnTheDesktopAlreadyShowingSoNoSwitchIsWasted() {
    // Standing on desktop 3 (space id 4). Walking in plain ordinal order would
    // switch away from desktop 3 and then switch back to it mid-walk, costing
    // a switch that buys nothing.
    let walk = DesktopWalkPlanner.plan(displayUUID: "D", userSpaces: userSpaces, currentSpace: 4)
    #expect(walk.steps.map(\.ordinal) == [3, 1, 2, 4, 5])
    #expect(walk.steps.map(\.spaceID) == [4, 3, 5, 6, 7])
    #expect(walk.steps.first?.needsSwitch == false)
    #expect(Array(walk.steps.dropFirst()).map(\.needsSwitch) == [true, true, true, true])
}

@Test func everyUserDesktopIsVisitedExactlyOnce() {
    let walk = DesktopWalkPlanner.plan(displayUUID: "D", userSpaces: userSpaces, currentSpace: 4)
    #expect(Set(walk.steps.map(\.spaceID)) == Set(userSpaces))
    #expect(walk.steps.count == userSpaces.count)
}

@Test func theWalkRemembersTheDesktopToReturnTheUserTo() {
    let walk = DesktopWalkPlanner.plan(displayUUID: "D", userSpaces: userSpaces, currentSpace: 4)
    #expect(walk.returnTo == 4)
}

@Test func aFullScreenSpaceIsReturnedToEvenThoughItIsNotWalked() {
    // A full-screen app holds the current space. 481 is not a user desktop, so it is not a
    // step — but it IS where the user was, so the walk must put them back or it
    // has thrown away their foreground app.
    let walk = DesktopWalkPlanner.plan(displayUUID: "D", userSpaces: userSpaces, currentSpace: 481)
    #expect(walk.returnTo == 481)
    #expect(walk.steps.map(\.ordinal) == [1, 2, 3, 4, 5])
    #expect(walk.steps.map(\.needsSwitch) == [true, true, true, true, true])
}

@Test func anUnreadableCurrentSpaceLeavesNothingToReturnTo() {
    // Guessing a return target would move the user somewhere they never were.
    let walk = DesktopWalkPlanner.plan(displayUUID: "D", userSpaces: userSpaces, currentSpace: nil)
    #expect(walk.returnTo == nil)
    #expect(walk.steps.map(\.ordinal) == [1, 2, 3, 4, 5])
}

@Test func aDisplayWithASingleDesktopNeedsNoSwitchAtAll() {
    let walk = DesktopWalkPlanner.plan(displayUUID: "D", userSpaces: [9], currentSpace: 9)
    #expect(walk.steps.map(\.needsSwitch) == [false])
    #expect(walk.returnTo == 9)
}

// MARK: - Merging what each desktop's scan saw

private func window(id: UInt32, bundle: String = "com.a", title: String = "",
                    index: Int = 0, ordinal: Int?) -> LiveWindow {
    LiveWindow(id: id, bundleID: bundle, appName: "A", title: title, indexInApp: index,
               displayUUID: "D", frameInDisplay: Rect(x: 0, y: 0, width: 10, height: 10),
               spaceOrdinalOnDisplay: ordinal, isMinimized: false, isFullScreen: false,
               isHidden: false, isOnAllSpaces: false)
}

@Test func aWindowPinnedToEveryDesktopIsRecordedOnceNotOncePerDesktop() {
    // A pinned window is seen by every desktop's scan. Concatenating would put
    // five copies of it in the profile, and restore would then try to place the
    // same window five times.
    let pinned = window(id: 1, title: "Pinned", ordinal: nil)
    let merged = DesktopScanMerge.merge([[pinned, window(id: 2, title: "One", ordinal: 1)],
                                         [pinned, window(id: 3, title: "Two", ordinal: 2)]])
    #expect(merged.map(\.id) == [1, 2, 3])
}

@Test func indexInAppIsRenumberedSoTwoDesktopsWindowsNeverShareAnIndex() {
    // Each desktop's scan numbers that app's windows from zero independently,
    // so the same app's window on desktop 1 and on desktop 2 both arrive as
    // index 0. The matcher scores an equal indexInApp at 10 — its whole
    // fallback for windows with no usable title — so a collision there makes it
    // pair an untitled window with the wrong desktop's record.
    let merged = DesktopScanMerge.merge([[window(id: 1, index: 0, ordinal: 1),
                                          window(id: 2, index: 1, ordinal: 1)],
                                         [window(id: 3, index: 0, ordinal: 2),
                                          window(id: 4, index: 1, ordinal: 2)]])
    #expect(merged.map(\.id) == [1, 2, 3, 4])
    #expect(merged.map(\.indexInApp) == [0, 1, 2, 3])
}

@Test func renumberingIsPerAppNotAcrossTheWholeScan() {
    let merged = DesktopScanMerge.merge([[window(id: 1, bundle: "com.a", index: 0, ordinal: 1),
                                          window(id: 2, bundle: "com.b", index: 0, ordinal: 1)],
                                         [window(id: 3, bundle: "com.a", index: 0, ordinal: 2)]])
    let indexByID = Dictionary(uniqueKeysWithValues: merged.map { ($0.id, $0.indexInApp) })
    #expect(indexByID[1] == 0)
    #expect(indexByID[3] == 1)   // com.a's second window, counting across desktops
    #expect(indexByID[2] == 0)   // com.b starts its own numbering
}

@Test func theMergedOrderDoesNotDependOnWhichDesktopWasWalkedFirst() {
    // AX enumeration order is not stable across runs, and the walk order shifts
    // with wherever the user happened to be standing. Two records of the same
    // machine must still come out identical, or every profile diff is noise.
    let deskOne = [window(id: 7, bundle: "com.b", title: "B", ordinal: 1),
                   window(id: 2, bundle: "com.a", title: "A", ordinal: 1)]
    let deskTwo = [window(id: 5, bundle: "com.a", title: "C", ordinal: 2)]
    #expect(DesktopScanMerge.merge([deskOne, deskTwo]) == DesktopScanMerge.merge([deskTwo, deskOne]))
}

@Test func aWindowKeepsTheDesktopOrdinalItWasReadWith() {
    // The ordinal comes from space membership, not from which desktop we were
    // standing on when we saw it. Dropping it would make every window look like
    // it lived on the desktop the walk happened to end on.
    let merged = DesktopScanMerge.merge([[window(id: 1, ordinal: 1)], [window(id: 2, ordinal: 4)]])
    #expect(merged.first(where: { $0.id == 2 })?.spaceOrdinalOnDisplay == 4)
}

// MARK: - Arriving home through the real transition

@Test func homeIsReachedFromTheRightWithControlLeft() {
    #expect(HomeTransition.plan(order: [3, 5, 4], home: 5) == .init(neighbour: 4, pressRight: false))
}

@Test func theLastDesktopIsReachedFromTheLeftWithControlRight() {
    #expect(HomeTransition.plan(order: [3, 5, 4], home: 4) == .init(neighbour: 5, pressRight: true))
}

@Test func aLoneDesktopOrAnUnknownHomeHasNoTransition() {
    #expect(HomeTransition.plan(order: [3], home: 3) == nil)
    #expect(HomeTransition.plan(order: [3, 5], home: 9) == nil)
}
