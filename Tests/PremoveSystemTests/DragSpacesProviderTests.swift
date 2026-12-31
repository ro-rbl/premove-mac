import Testing
@testable import PremoveSystem
import PremoveKit

// MARK: - Which points the macro may press

private func sample(_ x: Double, _ role: String, ours: Bool = true, web: Bool = false) -> GrabPoints.Sample {
    .init(point: Point(x: x, y: 10), role: role, ownedByWindow: ours, insideWebArea: web)
}

/// Some apps show no title bar: their top strip is web content (a WebArea
/// ancestor, read over Accessibility), and a press there is a click. Never
/// pressed.
@Test func aPointInsideWebContentIsNeverOffered() {
    let offered = GrabPoints.rank([sample(1, "AXToolbar", web: true), sample(2, "AXGroup", web: true),
                                   sample(3, "AXGroup")])
    #expect(offered.map(\.x) == [3])
}

@Test func interactiveControlsAreNeverOfferedAsGrabPoints() {
    // Measured on Finder, Claude and System Settings: these all sit in the
    // title strip, and pressing one does something other than dragging.
    let offered = GrabPoints.rank([sample(1, "AXButton"), sample(2, "AXRadioButton"),
                                   sample(3, "AXPopUpButton"), sample(4, "AXMenuButton"),
                                   sample(5, "AXTextField"), sample(6, "AXWebArea"),
                                   sample(7, "AXTextArea"), sample(8, "AXScrollArea")])
    #expect(offered.isEmpty)
}

@Test func aPointCoveredByAnotherWindowIsNeverOffered() {
    // Hit-testing reports the covering window's element; pressing there would
    // drag the wrong window.
    #expect(GrabPoints.rank([sample(1, "AXWindow", ours: false)]).isEmpty)
}

@Test func theSafestRoleIsTriedFirstAndGroupsLast() {
    // Group last: Chrome reports its whole tab strip, tabs included, as groups.
    let offered = GrabPoints.rank([sample(1, "AXGroup"), sample(2, "AXToolbar"),
                                   sample(3, "AXStaticText"), sample(4, "AXWindow")])
    #expect(offered.map(\.x) == [4, 3, 2, 1])
}

@Test func probePointsStayInTheTitleStripAndClearOfTheTrafficLights() {
    let frame = Rect(x: 100, y: 200, width: 600, height: 400)
    let points = GrabPoints.probePoints(in: frame)
    #expect(points.count >= 20)
    #expect(points.allSatisfy { $0.x > frame.x + 70 && $0.x < frame.maxX - 30 })
    #expect(points.allSatisfy { $0.y >= frame.y + 4 && $0.y <= frame.y + 24 })
    #expect(points.first == Point(x: 400, y: 205))   // centre first
}

@Test func aSmallWindowStillGetsGrabPoints() {
    // Stickies notes are 300x200; the old 90pt inset left them three points.
    #expect(GrabPoints.probePoints(in: Rect(x: 0, y: 0, width: 300, height: 200)).count >= 12)
}

@Test func anImageBehindTheTitleBarIsSafeToPress() {
    // Measured: 1Password 7's entire title strip hit-tests as AXImage.
    var strip = sample(1, "AXImage")
    strip.width = 1136
    #expect(GrabPoints.rank([strip]).map(\.x) == [1])
}

// cmux's title has its folder's icon. An image counts as safe, but pulling this
// one drags the folder, not the window.
@Test func anIconInTheTitleBarIsNeverPressed() {
    var icon = sample(1, "AXImage"), title = sample(3, "AXStaticText")
    icon.width = 18
    title.width = 69                                   // narrow, but not an image
    let unread = sample(2, "AXImage")
    #expect(GrabPoints.rank([icon, unread, title, sample(4, "AXGroup")]).map(\.x) == [3, 4])
}

@Test func unknownRolesAreTriedOnlyAfterEverySafeOneAndControlsNever() {
    let offered = GrabPoints.rank([sample(1, "AXSomethingCustom"), sample(2, "AXGroup"),
                                   sample(3, "AXButton"), sample(4, "AXLink"), sample(5, "AXWindow")])
    #expect(offered.map(\.x) == [5, 2, 1])
}

// MARK: - Is the shortcut the macro presses still control-arrow?

@Test func absentHotkeyEntriesMeanTheDefaultWhichIsControlArrow() {
    #expect(SpaceSwitchHotkeys.areControlArrow([:]))
    // A common form: entries present, enabled, no parameters.
    #expect(SpaceSwitchHotkeys.areControlArrow(["79": ["enabled": true], "81": ["enabled": true]]))
}

@Test func aDisabledSpaceSwitchShortcutMakesMovingUnavailable() {
    #expect(!SpaceSwitchHotkeys.areControlArrow(["81": ["enabled": false]]))
}

@Test func aRemappedSpaceSwitchShortcutMakesMovingUnavailable() {
    let controlArrow: [String: Any] = ["enabled": true,
                                       "value": ["parameters": [65535, 123, 0x840000], "type": "standard"]]
    #expect(SpaceSwitchHotkeys.areControlArrow(["79": controlArrow]))
    let optionArrow: [String: Any] = ["enabled": true,
                                      "value": ["parameters": [65535, 123, 0xA0000], "type": "standard"]]
    #expect(!SpaceSwitchHotkeys.areControlArrow(["79": optionArrow]))
}

// MARK: - What counts as a torn-off tab

@Test func chromesTabHoverCardIsNotMistakenForATornOffTab() {
    // Measured: 365x89, plus 1x1 helper windows, appeared during a Chrome move
    // that worked. They must not fail it as "a new window appeared".
    #expect(!TearOff.isWindowSized(width: 365, height: 89))
    #expect(!TearOff.isWindowSized(width: 1, height: 1))
    // A torn-off tab opens as a real window.
    #expect(TearOff.isWindowSized(width: 913, height: 611))
}

// MARK: - Adding a desktop needs Mission Control's own shortcut

@Test func missionControlShortcutDefaultsToControlUp() {
    #expect(MissionControlDesktop.isShortcutControlUp([:]))
    #expect(MissionControlDesktop.isShortcutControlUp(["32": ["enabled": true]]))
}

@Test func aDisabledOrRemappedMissionControlShortcutMeansNoDesktopCanBeAdded() {
    #expect(!MissionControlDesktop.isShortcutControlUp(["32": ["enabled": false]]))
    let f3: [String: Any] = ["enabled": true, "value": ["parameters": [65535, 160, 0x800000]]]
    #expect(!MissionControlDesktop.isShortcutControlUp(["32": f3]))
}

// MARK: - Countdown wording

@Test func theCountdownSaysWhichMoveHowLongAndHowToStop() {
    let (head, sub) = ProgressPanel.text(done: 1, of: 4, secondsLeft: 12.2)
    #expect(head == "Moved 1 of 4 windows")
    #expect(sub == "about 13s left · Esc to cancel")
    #expect(ProgressPanel.text(done: 0, of: 9, secondsLeft: 95).1.hasPrefix("about 1m 35s left"))
    // Never "0s left" while something is still running.
    #expect(ProgressPanel.text(done: 3, of: 4, secondsLeft: 0).1.hasPrefix("about 1s left"))
}

// MARK: - Full screen

@Test func onlyWindowsOnExactlyAFullScreenSpaceAreTakenOut() {
    // 99 is full screen; 7 sits on it; 8 is on every desktop including it (not
    // a full-screen window); 9 is on an ordinary desktop.
    let plan = FullScreenExit.plan(fullScreenSpaces: [99],
                                   membership: [7: [99], 8: [10, 20, 99], 9: [10]])
    #expect(plan == [99: [7]])
}

@Test func aSplitViewSpaceHasBothItsWindowsTakenOut() {
    #expect(FullScreenExit.plan(fullScreenSpaces: [99], membership: [3: [99], 4: [99]]) == [99: [3, 4]])
}

// With Fusion full screen, 19 hidden 250pt panels can be listed on its
// full-screen space. Counted as "left full screen", they would cost a walk and
// 19 "no handle" notes.

@Test func onlyWindowsShownOnTheFullScreenSpaceAreTakenOut() {
    // 7 is Fusion's main window, 8 and 9 hidden panels on the same space.
    #expect(FullScreenExit.visible([7, 8, 9], onScreen: [7, 500]) == [7])
    // The on-screen read comes after the jump: the main window is off screen
    // while the user's own desktop shows, and must not be dropped then.
    #expect(FullScreenExit.visible([7], onScreen: [7]) == [7])
    #expect(FullScreenExit.visible([7], onScreen: []).isEmpty)
}

@Test func aWindowIsOutOnlyWhenItLandsOnADesktop() {
    let fs: UInt64 = 99, desktops: Set<UInt64> = [10, 20]
    #expect(FullScreenExit.verdict(now: [20], fullScreenSpace: fs, desktops: desktops) == .exited)
    // No space at all: hidden or closed, neither out nor a failure.
    #expect(FullScreenExit.verdict(now: [], fullScreenSpace: fs, desktops: desktops) == .gone)
    #expect(FullScreenExit.verdict(now: [99], fullScreenSpace: fs, desktops: desktops) == .stuck)
    // Another full-screen space is not a desktop.
    #expect(FullScreenExit.verdict(now: [98], fullScreenSpace: fs, desktops: desktops) == .stuck)
    #expect(FullScreenExit.verdict(now: [99, 20], fullScreenSpace: fs, desktops: desktops) == .stuck)
}

@Test func aWindowThatLeavesFullScreenOntoTheOtherDisplaysDesktopIsOut() {
    // Counting only the full-screen space's own display, a window landing on
    // the other display's desktop would read as stuck, and Esc then
    // control-command-F would be sent, which could put it back INTO full
    // screen. Display A: desktops 10, 20, full screen 99.
    // Display B: desktops 30, 40, full screen 98.
    let desktops = FullScreenExit.landingDesktops(byDisplay: ["A": [10, 20], "B": [30, 40]])
    #expect(FullScreenExit.verdict(now: [40], fullScreenSpace: 99, desktops: desktops) == .exited)
    #expect(FullScreenExit.verdict(now: [10], fullScreenSpace: 99, desktops: desktops) == .exited)
    // The other display's full-screen space is still not a desktop.
    #expect(FullScreenExit.verdict(now: [98], fullScreenSpace: 99, desktops: desktops) == .stuck)
}

@Test func hiddenPanelsAreNeitherTakenOutNorFailures() {
    // The Fusion case: 20 windows planned, 1 on screen. Every attempt would
    // report "exited" (the panels follow the app off the space).
    var tried: [UInt32] = []
    var outcome = FullScreenOutcome()
    FullScreenExit.takeOut(Array(1...20), landed: true, onScreen: [1], frame: { _ in nil }, show: { true }, stillOn: { _ in true },
                           attempt: { tried.append($0); return .exited },
                           failure: { "\($0)" }, notShown: { _ in "" }, splitLeft: { _ in "split" }, into: &outcome)
    #expect(outcome.exited == [1])
    #expect(outcome.failures.isEmpty)
    #expect(tried == [1])   // no Esc or control-command-F aimed at a hidden panel
}

@Test func aWindowThatEndsOnNoSpaceIsNotAFailureAndForcesNoWalk() {
    var outcome = FullScreenOutcome()
    FullScreenExit.takeOut([4, 5], landed: true, onScreen: [4, 5], frame: { _ in nil }, show: { true }, stillOn: { _ in true },
                           attempt: { $0 == 4 ? .gone : .stuck },
                           failure: { "window \($0)" }, notShown: { _ in "" }, splitLeft: { _ in "split" }, into: &outcome)
    #expect(outcome.exited.isEmpty)          // record walks only when this is non-empty
    #expect(outcome.failures == ["window 5"])
}

@Test func aJumpThatDidNotLandIsOneFailureNotASilentSkip() {
    // The switch is a void SPI. If the full-screen space never showed, its
    // window reads off screen, and without this it would just drop: record
    // would miss it with no word.
    var tried: [UInt32] = []
    var outcome = FullScreenOutcome()
    FullScreenExit.takeOut([7], landed: false, onScreen: [7], frame: { _ in nil }, show: { true },
                           stillOn: { _ in true }, attempt: { tried.append($0); return .exited },
                           failure: { "\($0)" }, notShown: { "not shown: \($0)" }, splitLeft: { _ in "split" },
                           into: &outcome)
    #expect(outcome.failures == ["not shown: [7]"])
    #expect(outcome.exited.isEmpty)
    #expect(tried.isEmpty)
}

@Test func eachWindowIsTriedWithItsFullScreenSpaceShowing() {
    // Seen: in a TextEdit split view the first window left,
    // the display moved to its desktop, and the second "would not leave full
    // screen" and was not recorded. The space is shown again before each try.
    var log: [String] = []
    var outcome = FullScreenOutcome()
    FullScreenExit.takeOut([1, 2], landed: true, onScreen: [1, 2], frame: { _ in nil }, show: { log.append("show"); return true },
                           stillOn: { _ in true }, attempt: { log.append("try \($0)"); return .exited },
                           failure: { "\($0)" }, notShown: { "\($0)" }, splitLeft: { _ in "split" }, into: &outcome)
    #expect(log == ["show", "try 1", "show", "try 2"])
    #expect(outcome.exited == [1, 2])
}

@Test func aSpaceThatCannotBeShownAgainIsAFailureForThatWindow() {
    var shows = 0
    var tried: [UInt32] = []
    var outcome = FullScreenOutcome()
    FullScreenExit.takeOut([1, 2], landed: true, onScreen: [1, 2], frame: { _ in nil }, show: { shows += 1; return shows == 1 },
                           stillOn: { _ in true }, attempt: { tried.append($0); return .exited },
                           failure: { "\($0)" }, notShown: { "not shown: \($0)" }, splitLeft: { _ in "split" },
                           into: &outcome)
    #expect(tried == [1])
    #expect(outcome.exited == [1])
    #expect(outcome.failures == ["not shown: [2]"])
}

@Test func aSplitViewIsLeftInFullScreenAndSaidSo() {
    // Taking one apart worked in 1 try of 4, so a split view is not taken
    // apart. Nothing is tried on it, nothing counts as out (no walk),
    // and it is one failure ("not recorded" in record).
    let tiles: [UInt32: Rect] = [1: Rect(x: 0, y: 38, width: 853, height: 1074),
                                 2: Rect(x: 865, y: 38, width: 845, height: 1074)]
    var tried: [UInt32] = []
    var outcome = FullScreenOutcome()
    FullScreenExit.takeOut([1, 2], landed: true, onScreen: [1, 2], frame: { tiles[$0] }, show: { true },
                           stillOn: { _ in true }, attempt: { tried.append($0); return .exited },
                           failure: { "\($0)" }, notShown: { "\($0)" },
                           splitLeft: { "split \($0)" }, into: &outcome)
    #expect(tried.isEmpty)
    #expect(outcome.exited.isEmpty)
    #expect(outcome.failures == ["split [1, 2]"])
}

@Test func onlySideBySideFullHeightWindowsAreASplitView() {
    let left = Rect(x: 0, y: 38, width: 853, height: 1074), right = Rect(x: 865, y: 38, width: 845, height: 1074)
    #expect(FullScreenExit.isSplitView([left, right]))
    #expect(FullScreenExit.isSplitView([right, left]))   // order does not matter
    // A small panel floating over one tile does not hide the split view.
    #expect(FullScreenExit.isSplitView([left, right, Rect(x: 100, y: 200, width: 300, height: 450)]))
    // One app in full screen with a floating panel (Fusion): the panel
    // overlaps the full-width window.
    let main = Rect(x: 0, y: 38, width: 1710, height: 1074), panel = Rect(x: 100, y: 200, width: 300, height: 450)
    #expect(!FullScreenExit.isSplitView([main, panel]))
    // Even a tall panel overlaps it.
    #expect(!FullScreenExit.isSplitView([main, Rect(x: 1400, y: 38, width: 300, height: 1074)]))
    #expect(!FullScreenExit.isSplitView([main]))
    #expect(!FullScreenExit.isSplitView([]))
}

@Test func theSplitViewMessageNamesTheAppsAndWhy() {
    #expect(FullScreenExit.splitViewLeft(windows: [66496, 66500], apps: ["TextEdit", "TextEdit"])
            == "2 TextEdit windows (66496, 66500) are in a split view, left in full screen: "
             + "Premove cannot put a split view back together")
    #expect(FullScreenExit.splitViewLeft(windows: [1, 2], apps: ["TextEdit", "Safari"])
                .hasPrefix("2 TextEdit and Safari windows (1, 2) are in a split view"))
}

@Test func aFullScreenSpaceIsJumpedToAgainUntilItShows() {
    // Seen: one jump back right after a split view's first
    // window left did not land; the second window was not recorded.
    var jumps = 0
    #expect(FullScreenExit.reshow(isShowing: { false }, jumpAndCheck: { jumps += 1; return jumps == 2 }))
    #expect(jumps == 2)
    jumps = 0
    #expect(!FullScreenExit.reshow(isShowing: { false }, jumpAndCheck: { jumps += 1; return false }))
    #expect(jumps == 3)
    jumps = 0
    #expect(FullScreenExit.reshow(isShowing: { true }, jumpAndCheck: { jumps += 1; return true }))
    #expect(jumps == 0)   // already showing: no jump at all
}

@Test func escAndControlCommandFGoOnlyToTheWindowBeingTakenOut() {
    // Suspected: keys meant for one window of a split
    // view put the other, already out, back into full screen.
    // The app's focused window decides when Accessibility shows one…
    #expect(FullScreenExit.keyGoesTo(7, focused: 7, frontToBack: [8]))
    #expect(!FullScreenExit.keyGoesTo(7, focused: 8, frontToBack: [7]))
    // …else the front window-sized window on screen (Fusion shows none).
    #expect(FullScreenExit.keyGoesTo(7, focused: nil, frontToBack: [7, 8]))
    #expect(!FullScreenExit.keyGoesTo(7, focused: nil, frontToBack: [8, 7]))
    #expect(!FullScreenExit.keyGoesTo(7, focused: nil, frontToBack: []))
}

@Test func aWindowPutBackIntoFullScreenByAnotherIsNotCountedOut() {
    var outcome = FullScreenOutcome(exited: [1, 2], failures: ["earlier"])
    FullScreenExit.recheck(&outcome, stillOut: { $0 == 1 }, lost: { "\($0) went back" })
    #expect(outcome.exited == [1])
    #expect(outcome.failures == ["earlier", "2 went back"])
    // All still out: nothing changes.
    var fine = FullScreenOutcome(exited: [1, 2])
    FullScreenExit.recheck(&fine, stillOut: { _ in true }, lost: { "\($0)" })
    #expect(fine == FullScreenOutcome(exited: [1, 2]))
}

@Test func aWindowThatLeftWithAnotherIsNotCountedAsTakenOut() {
    // A visible panel shown with the main window follows it off the space;
    // by its turn it is on desktop 9 already. Counting it would ask to put a
    // window back into full screen that never was.
    var onSpace: Set<UInt32> = [1, 2]
    var outcome = FullScreenOutcome()
    FullScreenExit.takeOut([1, 2], landed: true, onScreen: [1, 2], frame: { _ in nil }, show: { true }, stillOn: { onSpace.contains($0) },
                           attempt: { _ in onSpace = []; return .exited },
                           failure: { "\($0)" }, notShown: { _ in "" }, splitLeft: { _ in "split" }, into: &outcome)
    #expect(outcome.exited == [1])
    #expect(outcome.failures.isEmpty)
}

// MARK: - Premove's own Esc never stops it

@Test func premovesOwnEscPassesThroughAndDoesNotStopTheRestore() {
    // Full-screen exit presses Esc. It carries the marker, so the lock lets it
    // through to the app and does NOT read it as the user asking to stop.
    let ours = InputLock.decide(isKeyDown: true, keycode: 53, userData: InputLock.marker)
    #expect(ours.pass && !ours.escape)
    let theirs = InputLock.decide(isKeyDown: true, keycode: 53, userData: 0)
    #expect(!theirs.pass && theirs.escape)
    let otherKey = InputLock.decide(isKeyDown: true, keycode: 0, userData: 0)
    #expect(!otherKey.pass && !otherKey.escape)
}

// MARK: - Esc gives input back at once

@Test func afterTheUsersEscEverythingPassesStraightAway() {
    // Acting on Esc only between moves would leave the user's clicks and keys
    // swallowed through a long scan. Once Esc is seen, nothing more is swallowed.
    let click = InputLock.decide(isKeyDown: false, keycode: 0, userData: 0, released: true)
    #expect(click.pass)
    let key = InputLock.decide(isKeyDown: true, keycode: 0, userData: 0, released: true)
    #expect(key.pass)
    // Before release the same click is still swallowed.
    #expect(!InputLock.decide(isKeyDown: false, keycode: 0, userData: 0, released: false).pass)
}

@Test func onlyTheNamedAppsLeaveFullScreenDuringARestore() {
    #expect(FullScreenExit.shouldExit(bundleID: "com.a", onlyApps: ["com.a"]))
    #expect(!FullScreenExit.shouldExit(bundleID: "com.apple.TextEdit", onlyApps: ["com.a"]))
    // An app that cannot be named is not in the layout either.
    #expect(!FullScreenExit.shouldExit(bundleID: nil, onlyApps: ["com.a"]))
    // Record: every app.
    #expect(FullScreenExit.shouldExit(bundleID: nil, onlyApps: nil))
}

// Ending a whole-app move would end this until the app is
// opened again.
@Test func anAppWithADesktopFromTheDockIsRecognizedWhateverTheCase() {
    let bindings: [String: Any] = ["com.apple.textedit": "00000000-0000-0000-0000-0000000000AA"]
    #expect(DockAssignments.contains("com.apple.TextEdit", in: bindings))
    #expect(!DockAssignments.contains("com.cmuxterm.app", in: bindings))
    #expect(!DockAssignments.contains("com.apple", in: bindings))
}

@Test func aLoginIsAnotherOneAfterARestartAndAfterALogOut() {
    let id = LoginSession.id(boot: "AAAAAAAA", audit: 100022)
    #expect(id != nil)
    #expect(LoginSession.id(boot: "BBBBBBBB", audit: 100022) != id, "a restart numbers logins afresh")
    #expect(LoginSession.id(boot: "AAAAAAAA", audit: 100023) != id, "a log out")
    #expect(LoginSession.id(boot: "AAAAAAAA", audit: 100022) == id)
    for (boot, audit) in [(nil, 100022), ("", 100022), ("AAAAAAAA", nil)] as [(String?, UInt32?)] {
        #expect(LoginSession.id(boot: boot, audit: audit) == nil)
    }
}
