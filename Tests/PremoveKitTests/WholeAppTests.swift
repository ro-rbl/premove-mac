import Testing
@testable import PremoveKit

// Moving an app with all its windows at once.

private func win(_ id: UInt32, on desktop: Int?, display: String = "MAC", app: String = "com.cmux",
                 fullScreen: Bool = false, everywhere: Bool = false) -> LiveWindow {
    LiveWindow(id: id, bundleID: app, appName: app, title: "t", indexInApp: 0, displayUUID: display,
               frameInDisplay: Rect(x: 0, y: 0, width: 600, height: 400), spaceOrdinalOnDisplay: desktop,
               isMinimized: false, isFullScreen: fullScreen, isHidden: false, isOnAllSpaces: everywhere)
}

private func to(_ id: UInt32, _ ordinal: Int, on display: String = "MAC") -> RestoreAction {
    .moveToSpace(windowID: id, displayUUID: display, ordinal: ordinal)
}

private func end(_ live: [LiveWindow], _ actions: [RestoreAction]) -> WholeApp.Destination? {
    WholeApp.destination(of: "com.cmux", live: live, after: actions)
}

@Test func anAppWhoseWindowsAllEndOnOneDesktopHasADestination() {
    let desktop3 = WholeApp.Destination(displayUUID: "MAC", ordinal: 3)
    #expect(end([win(1, on: 1)], [to(1, 3)]) == desktop3)
    #expect(end([win(1, on: 1), win(2, on: 3)], [to(1, 3)]) == desktop3, "the other one is there already")
    #expect(end([win(1, on: 1), win(9, on: 1, app: "com.other")], [to(1, 3)]) == desktop3, "another app's window")
}

@Test func anAppWithAWindowThatEndsElsewhereHasNone() {
    #expect(end([win(1, on: 1), win(2, on: 2)], [to(1, 3)]) == nil, "window 2 stays on desktop 2")
    #expect(end([win(1, on: 1), win(2, on: 1)], [to(1, 3), to(2, 4)]) == nil)
    #expect(end([win(1, on: 1), win(2, on: 3, display: "IMAC")], [to(1, 3)]) == nil, "desktop 3 of another display")
    #expect(end([], [to(1, 3)]) == nil)
}

// cmux as it really is: its window, and a hidden 500x500 one that is on no
// desktop. Counted, that one would keep the app from ever going.
@Test func aHiddenWindowOnNoDesktopDoesNotKeepTheAppBack() {
    let cmux = [win(108, on: nil), win(104, on: 1)]
    #expect(end(cmux, [to(104, 3)]) == .init(displayUUID: "MAC", ordinal: 3))
    #expect(end(cmux + [win(105, on: 2)], [to(104, 3)]) == nil)
    #expect(end([win(108, on: nil)], [to(108, 3)]) == nil, "nothing is known to be anywhere")
}

@Test func anAppWithAWindowInFullScreenOrOnEveryDesktopHasNone() {
    #expect(end([win(1, on: 1), win(2, on: 3, everywhere: true)], [to(1, 3)]) == nil)
    #expect(end([win(1, on: 1), win(2, on: 3, fullScreen: true)], [to(1, 3)]) == nil)
}

@Test func anAppStandsSinglyOnlyWithEveryWindowOnOneDesktop() {
    let desktops: Set<UInt64> = [4, 5, 6]
    #expect(WholeApp.standSingly([104: [4]], desktops: desktops))
    #expect(WholeApp.standSingly([104: [4], 105: [6]], desktops: desktops), "where they go is the plan's question")
    // Claude: its window, and two hidden ones on every desktop.
    #expect(!WholeApp.standSingly([90: [6], 105: [4, 5, 6], 106: [4, 5, 6]], desktops: desktops))
    #expect(!WholeApp.standSingly([90: [6], 91: [17]], desktops: desktops), "17 is a full-screen space")
    #expect(!WholeApp.standSingly([:], desktops: desktops))
}

/// The window server, as far as this call goes.
private final class FakeApp: WholeAppInput {
    var windows: [UInt32: [UInt64]]? = [7: [10]]
    var assigned: [UInt64] = []
    /// Reads until the windows show on the new desktop; nil: they never do.
    var readsUntilThere: Int? = 0
    /// The windows go back when the assignment ends.
    var fallsBack = false
    private var before: [UInt32: [UInt64]] = [:]
    private var target: UInt64 = 0
    var waited = 0.0

    init(_ windows: [UInt32: [UInt64]]? = [7: [10]]) { self.windows = windows }
    func userSpaces(display: String) -> [UInt64] { display == "MAC" ? [10, 20, 30] : [99] }
    func desktopsOfAppWindows(owning id: UInt32) -> [UInt32: [UInt64]]? {
        if target != 0, let left = readsUntilThere {
            if left == 0 { windows = windows?.mapValues { _ in [target] } } else { readsUntilThere = left - 1 }
        }
        return windows
    }
    func assignApp(owning id: UInt32, to space: UInt64) {
        assigned.append(space)
        if space == 0, fallsBack { windows = before }
        if space != 0 { before = windows ?? [:] }
        target = space
    }
    func wait(_ seconds: Double) { waited += seconds }
}

private func move(_ app: FakeApp, planned: Set<UInt32> = [7], to ordinal: Int = 3) throws {
    try WholeApp.move(windowID: 7, planned: planned, toOrdinal: ordinal, onDisplay: "MAC", input: app)
}

@Test func theWholeAppIsSentThereAndTheAssignmentIsEnded() throws {
    let app = FakeApp([7: [10], 8: [20], 9: [30]])   // 9 is there already
    try move(app, planned: [7, 8])
    #expect(app.windows == [7: [30], 8: [30], 9: [30]])
    #expect(app.assigned == [30, 0], "left assigned, every window the app opens would land there")
}

@Test func windowsThatShowThereLateAreWaitedFor() throws {
    let app = FakeApp()
    app.readsUntilThere = 8
    try move(app)
    #expect(app.windows == [7: [30]])
}

@Test func windowsThatNeverArriveAreAFailureAndTheAssignmentStillEnds() {
    let app = FakeApp()
    app.readsUntilThere = nil
    #expect(throws: DesktopMoveError.self) { try move(app) }
    #expect(app.assigned == [30, 0])
    #expect(app.waited < 2)
}

@Test func windowsThatGoBackWhenTheAssignmentEndsAreAFailure() {
    let app = FakeApp()
    app.fallsBack = true
    #expect(throws: DesktopMoveError.self) { try move(app) }
}

@Test func anAppWithAWindowThatWouldBeTakenAlongIsNotTouched() {
    let others: [[UInt64]] = [[20], [10, 20, 30], [99], [10, 20]]   // elsewhere, everywhere, another display, two
    for on in others {
        let app = FakeApp([7: [10], 8: on])
        #expect(throws: DesktopMoveError.self) { try move(app) }
        #expect(app.assigned.isEmpty, "\(on)")
    }
    // Planned to go there is not enough when it is on every desktop, or not
    // yet on this display.
    for on in [[10, 20, 30], [99]] as [[UInt64]] {
        let app = FakeApp([7: [10], 8: on])
        #expect(throws: DesktopMoveError.self) { try move(app, planned: [7, 8]) }
        #expect(app.assigned.isEmpty, "\(on)")
    }
}

@Test func aWindowTakenAlongByAnEarlierOneNeedsNothing() throws {
    let app = FakeApp([7: [30], 8: [10]])
    try move(app)
    #expect(app.assigned.isEmpty)
}

@Test func aDesktopThatDoesNotExistOrWindowsThatCannotBeReadMoveNothing() {
    for (app, ordinal) in [(FakeApp(), 4), (FakeApp(), 0), (FakeApp(nil), 3), (FakeApp([8: [10]]), 3)] {
        #expect(throws: DesktopMoveError.self) { try move(app, to: ordinal) }
        #expect(app.assigned.isEmpty)
    }
}
