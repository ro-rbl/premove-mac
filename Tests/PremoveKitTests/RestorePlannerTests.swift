import Testing
import Foundation
@testable import PremoveKit

private let display = DisplayInfo(uuid: "AAA", widthPx: 1440, heightPx: 900,
                                  originX: 0, originY: 0, scale: 1, isMain: true)
private let fingerprint = DisplayFingerprint(displays: [display])
private let noSpaces = PlannerCapabilities(spacesAvailable: false, frameTolerance: 2, launchTimeout: 15)

private func profile(_ records: [WindowRecord]) -> Profile {
    Profile(name: "Test", displayFingerprint: fingerprint, windows: records)
}

private func record(_ bundle: String, _ title: String, minimized: Bool = false,
                    frame: Rect = Rect(x: 10, y: 20, width: 800, height: 600)) -> WindowRecord {
    WindowRecord(bundleID: bundle, appName: title, title: title, indexInApp: 0,
                 displayUUID: "AAA", frameInDisplay: frame,
                 spaceOrdinalOnDisplay: 2, isMinimized: minimized, isFullScreen: false,
                 isHidden: false, isOnAllSpaces: false)
}

private func live(_ id: UInt32, _ bundle: String, _ title: String, minimized: Bool = false) -> LiveWindow {
    LiveWindow(id: id, bundleID: bundle, appName: title, title: title, indexInApp: 0,
               displayUUID: "AAA", frameInDisplay: Rect(x: 0, y: 0, width: 100, height: 100),
               spaceOrdinalOnDisplay: 1, isMinimized: minimized, isFullScreen: false,
               isHidden: false, isOnAllSpaces: false)
}

@Test func launchesOnlyAppsThatAreNotRunning() {
    let plan = RestorePlanner.planLaunches(profile: profile([record("com.a", "A"), record("com.b", "B")]),
                                           runningBundleIDs: ["com.a"])
    #expect(plan == [.launch(bundleID: "com.b"),
                     .awaitWindows(bundleID: "com.b", timeout: 15)])
}

@Test func launchTimeoutComesFromCapabilities() {
    // PlannerCapabilities.launchTimeout must actually reach the plan, or a
    // configured timeout would be silently ignored.
    let plan = RestorePlanner.planLaunches(profile: profile([record("com.b", "B")]),
                                           runningBundleIDs: [],
                                           capabilities: PlannerCapabilities(spacesAvailable: false,
                                                                             launchTimeout: 30))
    #expect(plan.contains(.awaitWindows(bundleID: "com.b", timeout: 30)))
}

@Test func placementUnminimizesBeforeSettingFrame() {
    let plan = RestorePlanner.planPlacement(profile: profile([record("com.a", "A")]),
                                            live: [live(1, "com.a", "A", minimized: true)],
                                            capabilities: noSpaces)
    #expect(plan.firstIndex(of: .unminimize(windowID: 1))! <
            plan.firstIndex(of: .setFrame(windowID: 1, displayUUID: "AAA",
                                          frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600)))!)
}

@Test func aWindowMinimizedInTheLayoutAndNowIsLeftInTheDock() {
    let spaces = PlannerCapabilities(spacesAvailable: true, frameTolerance: 2, launchTimeout: 15,
                                     desktopCounts: ["AAA": 3])
    let plan = RestorePlanner.planPlacement(profile: profile([record("com.a", "A", minimized: true)]),
                                            live: [live(1, "com.a", "A", minimized: true)],
                                            capabilities: spaces)
    #expect(!plan.contains(.unminimize(windowID: 1)))
    // Recorded on desktop 2 of 1: a desktop must not be added for it either.
    let oneDesktop = PlannerCapabilities(spacesAvailable: true, frameTolerance: 2, launchTimeout: 15,
                                         desktopCounts: ["AAA": 1], canCreateDesktop: true)
    #expect(!RestorePlanner.planPlacement(profile: profile([record("com.a", "A", minimized: true)]),
                                          live: [live(1, "com.a", "A", minimized: true)],
                                          capabilities: oneDesktop).contains(.createDesktop(displayUUID: "AAA")))
    #expect(!plan.contains { if case .setFrame(1, _, _) = $0 { return true }
                             if case .moveToSpace(1, _, _) = $0 { return true }; return false })
}

@Test func noSpaceActionsAreEmittedWhenSpacesAreUnavailable() {
    let plan = RestorePlanner.planPlacement(profile: profile([record("com.a", "A")]),
                                            live: [live(1, "com.a", "A")],
                                            capabilities: noSpaces)
    #expect(!plan.contains { if case .moveToSpace = $0 { return true } else { return false } })
    #expect(plan.contains(.limitation(message: "Desktop assignment unavailable; restoring size and position only.")))
}

@Test func straysAreHiddenAndHidingComesLast() {
    let plan = RestorePlanner.planPlacement(profile: profile([record("com.a", "A")]),
                                            live: [live(1, "com.a", "A"),
                                                   live(9, "com.spotify.client", "Spotify")],
                                            capabilities: noSpaces)
    #expect(plan.contains(.hideApp(bundleID: "com.spotify.client")))
    #expect(plan.lastIndex(of: .hideApp(bundleID: "com.spotify.client"))! ==
            plan.count - 1)
}

@Test func anExtraWindowOfARecordedAppIsNeverHidden() {
    // Restore hides apps the layout does not mention. "Does not mention" is
    // per-APP, not per-window -- `Matcher` filters strays by bundleID against
    // every recorded bundle. That distinction is load-bearing: hiding is
    // app-level, so treating a recorded app's second window as a stray would
    // hide the very window placement just positioned.
    //
    // Falsified by narrowing Matcher's stray filter to unmatched WINDOWS: com.a
    // window 2 then becomes a stray, .hideApp(com.a) is planned, and the second
    // expectation fails -- while the first still passes, which is why both are
    // here.
    let plan = RestorePlanner.planPlacement(profile: profile([record("com.a", "A")]),
                                            live: [live(1, "com.a", "A"),
                                                   live(2, "com.a", "A second window")],
                                            capabilities: noSpaces)
    #expect(plan.contains { if case .setFrame(let id, _, _) = $0 { return id == 1 || id == 2 }
                            else { return false } })
    #expect(!plan.contains(.hideApp(bundleID: "com.a")))
}

@Test func unmatchedRecordsBecomeNotesNotSilentDrops() {
    let plan = RestorePlanner.planPlacement(profile: profile([record("com.a", "A"), record("com.b", "B")]),
                                            live: [live(1, "com.a", "A")],
                                            capabilities: noSpaces)
    // The fixture's records carry desktop ordinal 2, so the note names it. A
    // record with no readable ordinal is covered separately by
    // anUnplacedWindowWithNoKnownDesktopDoesNotInventOne.
    #expect(plan.contains(.notFound(message: "No window found for B (com.b), recorded on desktop 2; left unplaced.")))
}

@Test func planDoesNotDependOnInputOrder() {
    // Calling a pure function twice with identical input proves nothing: any
    // Set-iteration-order dependency would use the same per-process hash seed
    // both times. Reversing the inputs is what tests the claim -- but only if
    // the competing candidates are DISTINGUISHABLE. Two records with the same
    // title and the same frame are equal values, so whichever window each one
    // claims is unobservable and the test passes either way.
    //
    // So: two records that tie on score (same title) but carry DIFFERENT
    // frames, against two windows that tie on score but differ in id. Which
    // frame lands on which window id is then observable, and would change if
    // the assignment fell back to arrival order.
    let left = Rect(x: 100, y: 100, width: 400, height: 300)
    let right = Rect(x: 900, y: 500, width: 640, height: 480)
    let records = [record("com.a", "Shared", frame: left),
                   record("com.a", "Shared", frame: right),
                   record("com.b", "B")]
    let windows = [live(1, "com.a", "Shared"), live(2, "com.a", "Shared"), live(4, "com.b", "B")]

    let forward = RestorePlanner.planPlacement(profile: profile(records),
                                               live: windows, capabilities: noSpaces)
    let reversed = RestorePlanner.planPlacement(profile: profile(records.reversed()),
                                                live: windows.reversed(), capabilities: noSpaces)
    #expect(forward == reversed)

    // And pin the actual pairing, so a regression that reintroduced
    // order-dependence somewhere else still fails rather than merely
    // producing two equal-but-wrong plans.
    #expect(forward.contains(.setFrame(windowID: 1, displayUUID: "AAA", frameInDisplay: left)))
    #expect(forward.contains(.setFrame(windowID: 2, displayUUID: "AAA", frameInDisplay: right)))
}

@Test func frameToleranceSkipsAWindowAlreadyInPlace() {
    // frameTolerance must reach the plan, not sit declared and unread. A window already where it belongs needs no AX write.
    let placed = LiveWindow(id: 1, bundleID: "com.a", appName: "A", title: "A", indexInApp: 0,
                            displayUUID: "AAA",
                            frameInDisplay: Rect(x: 11, y: 21, width: 800, height: 600),
                            spaceOrdinalOnDisplay: 1, isMinimized: false, isFullScreen: false,
                            isHidden: false, isOnAllSpaces: false)
    // Saved frame is (10,20,800x600); the window is 1pt off on each axis.
    let within = RestorePlanner.planPlacement(profile: profile([record("com.a", "A")]),
                                              live: [placed],
                                              capabilities: PlannerCapabilities(spacesAvailable: false,
                                                                                frameTolerance: 2))
    #expect(!within.contains { if case .setFrame = $0 { return true } else { return false } })

    // The same window with a tighter tolerance must still be repositioned.
    let outside = RestorePlanner.planPlacement(profile: profile([record("com.a", "A")]),
                                               live: [placed],
                                               capabilities: PlannerCapabilities(spacesAvailable: false,
                                                                                 frameTolerance: 0.5))
    #expect(outside.contains { if case .setFrame = $0 { return true } else { return false } })
}

@Test func planRoundTripsThroughJSONForDryRun() throws {
    // --dry-run prints the plan and golden tests pin it, so the action
    // vocabulary must survive encoding intact.
    let plan = RestorePlanner.planPlacement(profile: profile([record("com.a", "A")]),
                                            live: [live(1, "com.a", "A", minimized: true)],
                                            capabilities: noSpaces)
    let data = try JSONEncoder().encode(plan)
    #expect(try JSONDecoder().decode([RestoreAction].self, from: data) == plan)
}

// MARK: - Windows recorded on a desktop restore cannot reach

@Test func anUnplacedWindowSaysWhichDesktopItWasRecordedOn() {
    // Since `record` walks every desktop, a profile routinely contains windows
    // Accessibility cannot see from where the user is standing. "No window
    // found for Terminal" sends them looking for a window that is plainly open
    // on the next desktop over; naming the desktop turns a wrong answer into an
    // actionable one.
    let onAnotherDesktop = WindowRecord(bundleID: "com.apple.Terminal", appName: "Terminal",
                                        title: "zsh", indexInApp: 0, displayUUID: "D",
                                        frameInDisplay: Rect(x: 0, y: 0, width: 10, height: 10),
                                        spaceOrdinalOnDisplay: 2, isMinimized: false,
                                        isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    let profile = Profile(name: "p", displayFingerprint: DisplayFingerprint(displays: []),
                          windows: [onAnotherDesktop])
    let actions = RestorePlanner.planPlacement(profile: profile, live: [],
                                               capabilities: PlannerCapabilities(spacesAvailable: false))
    let notes = actions.compactMap { action -> String? in
        if case .notFound(let message) = action { return message }
        return nil
    }
    #expect(notes.contains { $0.contains("Terminal") && $0.contains("desktop 2") })
}

@Test func anUnplacedWindowWithNoKnownDesktopDoesNotInventOne() {
    // A nil ordinal means the desktop could not be read — a full-screen space,
    // or a window pinned to every desktop. Printing "desktop 0", or guessing 1,
    // would be a fabricated instruction.
    let noDesktop = WindowRecord(bundleID: "com.apple.Terminal", appName: "Terminal",
                                 title: "zsh", indexInApp: 0, displayUUID: "D",
                                 frameInDisplay: Rect(x: 0, y: 0, width: 10, height: 10),
                                 spaceOrdinalOnDisplay: nil, isMinimized: false,
                                 isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    let profile = Profile(name: "p", displayFingerprint: DisplayFingerprint(displays: []),
                          windows: [noDesktop])
    let actions = RestorePlanner.planPlacement(profile: profile, live: [],
                                               capabilities: PlannerCapabilities(spacesAvailable: false))
    let notes = actions.compactMap { action -> String? in
        if case .notFound(let message) = action { return message }
        return nil
    }
    #expect(notes.contains { $0.contains("Terminal") })
    #expect(!notes.contains { $0.lowercased().contains("desktop 0") })
    #expect(!notes.contains { $0.contains("recorded on desktop") })
}

// MARK: - A window on the wrong desktop, when it cannot be moved
//
// Reported from a live run: restore on an 11-window profile printed "2 hidden,
// 1 note" and its headline read "every window was already in place", while five
// windows were sitting on the wrong desktop. `premove verify` on the same
// layout listed all five. Restore could not have moved them there, but saying
// nothing at all made a half-restored layout read as a finished one.

@Test func aMatchedWindowOnTheWrongDesktopIsReportedEvenWhenItCannotBeMoved() {
    // The record sits on desktop 2, the live window on desktop 1, and spaces
    // are unavailable — so no move is possible. The row has to appear anyway.
    let plan = RestorePlanner.planPlacement(profile: profile([record("com.a", "A")]),
                                            live: [live(1, "com.a", "A")],
                                            capabilities: noSpaces)
    let rows = plan.compactMap { action -> String? in
        if case .wrongDesktop(let message, 1) = action { return message }
        return nil
    }
    #expect(rows.count == 1)
    #expect(rows[0].contains("2"))   // where it belongs
    #expect(rows[0].contains("1"))   // where it actually is
}

@Test func aWindowAlreadyOnTheRightDesktopIsNotReportedAsWrong() {
    // Guards the other direction: a row on every window would be noise, and
    // noise is how the desktop line stops being read at all.
    let onDesktopTwo = LiveWindow(id: 1, bundleID: "com.a", appName: "A", title: "A",
                                  indexInApp: 0, displayUUID: "AAA",
                                  frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600),
                                  spaceOrdinalOnDisplay: 2, isMinimized: false,
                                  isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    let plan = RestorePlanner.planPlacement(profile: profile([record("com.a", "A")]),
                                            live: [onDesktopTwo], capabilities: noSpaces)
    #expect(!plan.contains { if case .wrongDesktop = $0 { return true } else { return false } })
}

@Test func aWindowWhoseCurrentDesktopIsUnknownIsNotAccusedOfBeingOnTheWrongOne() {
    // A nil ordinal means the desktop could not be read, not that it is wrong.
    // Naming a desktop here would be a fabricated instruction — the planner
    // already refuses to guess one in the unmatched-record note.
    let unknownDesktop = LiveWindow(id: 1, bundleID: "com.a", appName: "A", title: "A",
                                    indexInApp: 0, displayUUID: "AAA",
                                    frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600),
                                    spaceOrdinalOnDisplay: nil, isMinimized: false,
                                    isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    let plan = RestorePlanner.planPlacement(profile: profile([record("com.a", "A")]),
                                            live: [unknownDesktop], capabilities: noSpaces)
    #expect(!plan.contains { if case .wrongDesktop = $0 { return true } else { return false } })
}

@Test func whenDesktopsCanBeSetTheWindowIsMovedRatherThanMerelyReported() {
    // The report must not replace the action on a build where the move works.
    let withSpaces = PlannerCapabilities(spacesAvailable: true, frameTolerance: 2, launchTimeout: 15)
    let plan = RestorePlanner.planPlacement(profile: profile([record("com.a", "A")]),
                                            live: [live(1, "com.a", "A")],
                                            capabilities: withSpaces)
    #expect(plan.contains(.moveToSpace(windowID: 1, displayUUID: "AAA", ordinal: 2)))
    #expect(!plan.contains { if case .wrongDesktop = $0 { return true } else { return false } })
}

// The desktop move is a synthetic drag: the window is grabbed, carried, and put
// back under the cursor, and measured on macOS 27.0 it lands 4pt off — the drag
// threshold. A window whose frame was already right before the move would get
// no setFrame and be left those 4pt out, so a move must always be followed by
// one, whatever the pre-move frame said.
@Test func aMovedWindowAlwaysGetsItsFrameSetEvenIfItWasAlreadyInPlace() {
    let withSpaces = PlannerCapabilities(spacesAvailable: true, frameTolerance: 2, launchTimeout: 15)
    let inPlaceOnDesktopOne = LiveWindow(id: 1, bundleID: "com.a", appName: "A", title: "A",
                                         indexInApp: 0, displayUUID: "AAA",
                                         frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600),
                                         spaceOrdinalOnDisplay: 1, isMinimized: false,
                                         isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    let plan = RestorePlanner.planPlacement(profile: profile([record("com.a", "A")]),
                                            live: [inPlaceOnDesktopOne], capabilities: withSpaces)
    let move = RestoreAction.moveToSpace(windowID: 1, displayUUID: "AAA", ordinal: 2)
    let frame = RestoreAction.setFrame(windowID: 1, displayUUID: "AAA",
                                       frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600))
    guard let moveAt = plan.firstIndex(of: move), let frameAt = plan.firstIndex(of: frame) else {
        Issue.record("expected both a move and a setFrame, got \(plan)"); return
    }
    #expect(moveAt < frameAt)
}

// A nil live ordinal means the desktop could not be read — a window on every
// desktop, or on a full-screen space. The mover refuses those, so planning a
// move would turn every such window into a failed row on every restore.
@Test func aWindowWhoseDesktopCannotBeReadIsNotMovedEvenWhenMovingWorks() {
    let withSpaces = PlannerCapabilities(spacesAvailable: true, frameTolerance: 2, launchTimeout: 15)
    let unknownDesktop = LiveWindow(id: 1, bundleID: "com.a", appName: "A", title: "A",
                                    indexInApp: 0, displayUUID: "AAA",
                                    frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600),
                                    spaceOrdinalOnDisplay: nil, isMinimized: false,
                                    isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    let plan = RestorePlanner.planPlacement(profile: profile([record("com.a", "A")]),
                                            live: [unknownDesktop], capabilities: withSpaces)
    #expect(!plan.contains { if case .moveToSpace = $0 { return true } else { return false } })
}

@Test func theReasonDesktopsCannotBeSetReachesTheUser() {
    // "Unavailable" with no cause sends people to the wrong fix; the cause is
    // something the user can act on.
    let caps = PlannerCapabilities(spacesAvailable: false, frameTolerance: 2, launchTimeout: 15,
                                   spacesUnavailableReason: "shortcuts are off")
    let plan = RestorePlanner.planPlacement(profile: profile([record("com.a", "A")]),
                                            live: [live(1, "com.a", "A")], capabilities: caps)
    #expect(plan.contains(.limitation(message:
        "Desktop assignment unavailable (shortcuts are off); restoring size and position only.")))
}

// Apps that were hidden when the layout was recorded stay hidden.
private func hiddenPair(recordedHidden: Bool) -> (WindowRecord, LiveWindow) {
    var r = record("com.a", "A")
    r.isHidden = recordedHidden
    var w = live(1, "com.a", "A")
    w.isHidden = true
    return (r, w)
}

@Test func anAppRecordedHiddenIsNotUnhidden() {
    let (r, w) = hiddenPair(recordedHidden: true)
    let plan = RestorePlanner.planPlacement(profile: profile([r]), live: [w], capabilities: noSpaces)
    #expect(!plan.contains(.unhideApp(bundleID: "com.a")))
}

@Test func anAppRecordedVisibleButHiddenNowIsUnhidden() {
    let (r, w) = hiddenPair(recordedHidden: false)
    let plan = RestorePlanner.planPlacement(profile: profile([r]), live: [w], capabilities: noSpaces)
    #expect(plan.first { if case .unhideApp = $0 { return true } else { return false } } == .unhideApp(bundleID: "com.a"))
}

// MARK: - An undo record read from the window list

/// The undo buffer of a restore that skipped the desktop walk holds windows on
/// other desktops as the window list saw them, and the window list cannot tell
/// a minimized window there from any other. Undo must not unminimize a window
/// the restore never touched just because the buffer could not see it.
@Test func aRecordWhoseMinimizedStateWasUnknownNeverUnminimizes() {
    var unknown = record("com.a", "A")
    unknown.minimizedUnknown = true
    let spaces = PlannerCapabilities(spacesAvailable: true, frameTolerance: 2, launchTimeout: 15,
                                     desktopCounts: ["AAA": 1], canCreateDesktop: true)
    let plan = RestorePlanner.planPlacement(profile: profile([unknown]),
                                            live: [live(1, "com.a", "A", minimized: true)],
                                            capabilities: spaces)
    #expect(!plan.contains(.unminimize(windowID: 1)))
    #expect(!plan.contains(.createDesktop(displayUUID: "AAA")))
    #expect(!plan.contains { if case .setFrame(1, _, _) = $0 { return true }
                             if case .moveToSpace(1, _, _) = $0 { return true }; return false })
    // The same window not minimized now is placed as usual: only the
    // minimized case is left alone.
    let notMinimized = RestorePlanner.planPlacement(profile: profile([unknown]),
                                                    live: [live(1, "com.a", "A")], capabilities: noSpaces)
    #expect(notMinimized.contains { if case .setFrame(1, _, _) = $0 { return true }; return false })
}

/// Leaving such a window in the Dock must not be silent, or a window the
/// restore had minimized would stay minimized after undo without a word.
@Test func aWindowLeftInTheDockBecauseItsStateWasUnknownIsNamedInANote() {
    var unknown = record("com.a", "Notes Draft")
    unknown.minimizedUnknown = true
    let plan = RestorePlanner.planPlacement(profile: profile([unknown]),
                                            live: [live(1, "com.a", "Notes Draft", minimized: true)],
                                            capabilities: noSpaces)
    let notes = plan.compactMap { if case .note(let m) = $0 { return m }; return nil }
    #expect(notes.contains { $0.contains("“Notes Draft”") && $0.contains("left in the Dock") }, "\(notes)")
    // Recorded minimized: staying in the Dock is what was asked, no note.
    let asked = RestorePlanner.planPlacement(profile: profile([record("com.a", "Notes Draft", minimized: true)]),
                                             live: [live(1, "com.a", "Notes Draft", minimized: true)],
                                             capabilities: noSpaces)
    #expect(!asked.contains { if case .note = $0 { return true }; return false })
}

// MARK: - A full-screen app the layout does not mention

/// Dictionary in full screen, not in the layout: the restore leaves it in full
/// screen, and must not then hide it as a stray, which would leave its
/// full-screen space showing nothing. Full screen is its own space, not one of the
/// layout's desktops, so there is nothing to tidy away.
@Test func aStrayAppWithAFullScreenWindowIsNotHidden() {
    var fullScreen = live(9, "com.apple.Dictionary", "Dictionary")
    fullScreen.isFullScreen = true
    let plan = RestorePlanner.planPlacement(profile: profile([record("com.a", "A")]),
                                            live: [live(1, "com.a", "A"), fullScreen,
                                                   live(8, "com.spotify.client", "Spotify")],
                                            capabilities: noSpaces)
    #expect(!plan.contains(.hideApp(bundleID: "com.apple.Dictionary")))
    #expect(plan.contains(.hideApp(bundleID: "com.spotify.client")), "other strays are hidden as before")
}
