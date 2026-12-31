import Testing
import Foundation
import ApplicationServices
@testable import PremoveCLI
@testable import PremoveSystem
@testable import PremoveKit

@Test func everyActionRendersSomethingSpecific() {
    let actions: [RestoreAction] = [
        .launch(bundleID: "com.a"),
        .awaitWindows(bundleID: "com.a", timeout: 15),
        .unhideApp(bundleID: "com.a"),
        .unminimize(windowID: 1),
        .exitFullScreen(windowID: 1),
        .moveToSpace(windowID: 1, displayUUID: "AAAA-BBBB-CCCC", ordinal: 2),
        .setFrame(windowID: 1, displayUUID: "AAAA-BBBB-CCCC",
                  frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600)),
        .enterFullScreen(windowID: 1),
        .hideApp(bundleID: "com.a"),
        .note(message: "something happened"),
    ]
    var seen = Set<String>()
    for action in actions {
        let text = describe(action)
        #expect(!text.trimmingCharacters(in: .whitespaces).isEmpty)
        // Each case must render distinctly, or a plan reads as a wall of
        // identical lines and --dry-run tells the user nothing.
        #expect(seen.insert(text).inserted, "duplicate rendering: \(text)")
    }
    // The values must actually appear, not just the verb.
    #expect(describe(.setFrame(windowID: 42, displayUUID: "ZZZZ",
                               frameInDisplay: Rect(x: 1, y: 2, width: 3, height: 4))).contains("42"))
    #expect(describe(.note(message: "the message")).contains("the message"))
}

@Test func aPlanIsDataAndRenderingItPerformsNothing() {
    // What is checkable here is that a plan for a window needing work is produced as DATA, contains that work,
    // and is unchanged by rendering — the property `--dry-run` rests on.
    // Whether main.swift's dry-run branch avoids the executor belongs to that
    // branch and is covered by the end-to-end run instead.
    let display = DisplayInfo(uuid: "AAA", widthPx: 1440, heightPx: 900,
                              originX: 0, originY: 0, scale: 1, isMain: true)
    let record = WindowRecord(bundleID: "com.a", appName: "A", title: "A", indexInApp: 0,
                              displayUUID: "AAA",
                              frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600),
                              spaceOrdinalOnDisplay: 1, isMinimized: false, isFullScreen: false,
                              isHidden: false, isOnAllSpaces: false)
    let profile = Profile(name: "T", displayFingerprint: DisplayFingerprint(displays: [display]),
                          windows: [record])
    let live = LiveWindow(id: 1, bundleID: "com.a", appName: "A", title: "A", indexInApp: 0,
                          displayUUID: "AAA", frameInDisplay: Rect(x: 0, y: 0, width: 100, height: 100),
                          spaceOrdinalOnDisplay: nil, isMinimized: true, isFullScreen: false,
                          isHidden: false, isOnAllSpaces: false)
    let plan = RestorePlanner.planPlacement(profile: profile, live: [live],
                                            capabilities: PlannerCapabilities(spacesAvailable: false))

    // The plan must actually contain the work, or the rest proves nothing.
    #expect(plan.contains(.unminimize(windowID: 1)))
    #expect(plan.contains(.setFrame(windowID: 1, displayUUID: "AAA",
                                    frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600))))

    // RestoreAction is a value type, so `describe` cannot change the plan and
    // comparing it to itself would test nothing. What is worth pinning is that every action in a real plan renders to something specific.
    for action in plan {
        #expect(!describe(action).trimmingCharacters(in: .whitespaces).isEmpty)
    }
    #expect(Set(plan.map(describe)).count == plan.count)
}

@Test func recordingIntoATemporaryStoreDoesNotTouchTheRealOne() throws {
    // The end-to-end run must not write into the user's real profile store.
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("premove-cli-tests-\(UUID().uuidString)")
    let env = Environment(store: SnapshotStore(root: root), switcher: SingleDesktopSwitcher())
    #expect(env.store.root == root)
    #expect(env.store.root != SnapshotStore.defaultRoot)
    #expect(try env.store.list().isEmpty)
}

@Test func theSameWindowSourceInstanceIsReusedSoHandlesSurvive() {
    // A computed property would build a fresh AXWindowSource per access and
    // discard the CGWindowID -> AXUIElement table with it, leaving the executor
    // with no handles to act on. Checked by identity across two accesses.
    let env = Environment(store: SnapshotStore(root: URL(fileURLWithPath: NSTemporaryDirectory())),
                          switcher: SingleDesktopSwitcher())
    let first = env.windowSource
    let second = env.windowSource
    #expect(first === second)
}

// MARK: - Undo

@Test func undoNeverHidesAnApp() {
    // Hiding during an undo could remove a window the user is looking at.
    let actions: [RestoreAction] = [
        .note(message: "n"),
        .unminimize(windowID: 1),
        .setFrame(windowID: 1, displayUUID: "AAA", frameInDisplay: Rect(x: 0, y: 0, width: 10, height: 10)),
        .hideApp(bundleID: "com.stray"),
        .hideApp(bundleID: "com.other"),
    ]
    let filtered = undoActions(actions)
    #expect(!filtered.contains { if case .hideApp = $0 { return true } else { return false } })
    // Everything else must survive: dropping more than hideApp would make undo
    // silently incomplete.
    #expect(filtered.count == actions.count - 2)
    #expect(filtered.contains(.unminimize(windowID: 1)))
    #expect(filtered.contains(.setFrame(windowID: 1, displayUUID: "AAA",
                                        frameInDisplay: Rect(x: 0, y: 0, width: 10, height: 10))))
}

@Test func undoWithNoBufferSaysSoRatherThanLeakingAStoreError() throws {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("premove-undo-tests-\(UUID().uuidString)")
    let env = Environment(store: SnapshotStore(root: root), switcher: SingleDesktopSwitcher())
    // The raw store error is "No profile named 'undo'", which describes an
    // implementation detail rather than the situation the user is in.
    #expect(throws: UndoError.self) { _ = try commandUndo(env: env) }
    do {
        _ = try commandUndo(env: env)
    } catch let error as UndoError {
        #expect("\(error)".contains("Nothing to undo"))
    }
}



/// Reports one desktop, so a walking scan does exactly one scan and never asks
/// the window server to switch anything. Without this the CLI tests would drive
/// the REAL CGS switcher and throw the machine's desktops around mid-suite.
private struct SingleDesktopSwitcher: DesktopSwitching {
    func userSpaces(onDisplay uuid: String) -> [UInt64] { [1] }
    func currentSpace(onDisplay uuid: String) -> UInt64? { 1 }
    func setCurrentSpace(_ space: UInt64, onDisplay uuid: String) -> Bool {
        Issue.record("a CLI test asked the window server to switch desktops")
        return false
    }
}

// MARK: - commandUndo success path

private let undoDisplay = DisplayInfo(uuid: "AAA", widthPx: 1440, heightPx: 900,
                                      originX: 0, originY: 0, scale: 1, isMain: true)

/// Hands back a canned scan and no AX handles. Enough to drive commandUndo end
/// to end and observe which actions the executor was asked to perform, without
/// a window server.
private struct StubTopology: DisplayTopologyProvider {
    var displays: [DisplayInfo] = [undoDisplay]
    func currentFingerprint() throws -> DisplayFingerprint { DisplayFingerprint(displays: displays) }
}

private final class StubScanner: WindowScanning {
    let scan: AXWindowSource.Scan
    private(set) var scans = 0
    init(windows: [LiveWindow], skipped: [AXWindowSource.SkippedWindow] = []) {
        scan = AXWindowSource.Scan(fingerprint: DisplayFingerprint(displays: [undoDisplay]),
                                   windows: windows, skipped: skipped, limitations: [])
    }
    func scan(fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan { scans += 1; return scan }
    func element(for windowID: UInt32) -> AXUIElement? { nil }
}

@Test func undoTargetsTheBufferedFrameAndSkipsAWindowAlreadyThere() throws {
    // Two cases against the same buffer. If the buffered frame is what undo
    // aims at, then a window ALREADY at that frame needs no action, while a
    // window elsewhere does. That difference is what proves the buffer's frame
    // is the target — the failure detail alone only shows which window was
    // touched, not where it was being sent.
    let bufferedFrame = Rect(x: 60, y: 600, width: 420, height: 300)
    func report(liveFrame: Rect) throws -> RestoreReport {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("premove-undo-target-\(UUID().uuidString)")
        let store = SnapshotStore(root: root)
        let buffered = WindowRecord(bundleID: "com.a", appName: "A", title: "Doc", indexInApp: 0,
                                    displayUUID: "AAA", frameInDisplay: bufferedFrame,
                                    spaceOrdinalOnDisplay: nil, isMinimized: false,
                                    isFullScreen: false, isHidden: false, isOnAllSpaces: false)
        try store.saveUndo(Profile(name: "before-x",
                                   displayFingerprint: DisplayFingerprint(displays: [undoDisplay]),
                                   windows: [buffered]))
        let live = LiveWindow(id: 5, bundleID: "com.a", appName: "A", title: "Doc", indexInApp: 0,
                              displayUUID: "AAA", frameInDisplay: liveFrame,
                              spaceOrdinalOnDisplay: nil, isMinimized: false,
                              isFullScreen: false, isHidden: false, isOnAllSpaces: false)
        let env = Environment(store: store, windowSource: StubScanner(windows: [live]),
                              topology: StubTopology(), switcher: SingleDesktopSwitcher())
        return try commandUndo(env: env)
    }

    // Already at the buffered frame: nothing to do, so no attempt and no failure.
    #expect(try report(liveFrame: bufferedFrame).failed.isEmpty)
    // One point off is still within the 2pt tolerance.
    #expect(try report(liveFrame: Rect(x: 61, y: 601, width: 420, height: 300)).failed.isEmpty)
    // Somewhere else entirely: undo must attempt to move it back.
    #expect(try report(liveFrame: Rect(x: 0, y: 0, width: 100, height: 100)).failed.count == 1)
}

@Test func undoDrivesTheExecutorAtTheWindowFromTheBuffer() throws {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("premove-undo-ok-\(UUID().uuidString)")

    // The buffer says the window belonged at 60,600 420x300 — where it sat
    // immediately before the restore. A profile would say something else; undo
    // must use the buffer.
    let bufferedFrame = Rect(x: 60, y: 600, width: 420, height: 300)
    let buffered = WindowRecord(bundleID: "com.a", appName: "A", title: "Doc", indexInApp: 0,
                               displayUUID: "AAA", frameInDisplay: bufferedFrame,
                               spaceOrdinalOnDisplay: nil, isMinimized: false, isFullScreen: false,
                               isHidden: false, isOnAllSpaces: false)
    let store = SnapshotStore(root: root)
    try store.saveUndo(Profile(name: "before-x",
                               displayFingerprint: DisplayFingerprint(displays: [undoDisplay]),
                               windows: [buffered]))

    // The window is currently somewhere else entirely.
    let live = LiveWindow(id: 5, bundleID: "com.a", appName: "A", title: "Doc", indexInApp: 0,
                          displayUUID: "AAA", frameInDisplay: Rect(x: 0, y: 0, width: 100, height: 100),
                          spaceOrdinalOnDisplay: nil, isMinimized: false, isFullScreen: false,
                          isHidden: false, isOnAllSpaces: false)
    let env = Environment(store: store, windowSource: StubScanner(windows: [live]),
                          topology: StubTopology(), switcher: SingleDesktopSwitcher())

    let report = try commandUndo(env: env)

    // No AX handle is available from the stub, so the attempt is reported as a
    // failure against window 5 — which is itself the proof that undo drove the
    // executor toward THAT window rather than doing nothing.
    #expect(report.failed.count == 1)
    #expect(report.failed[0].detail.contains("window 5"))
    #expect(!report.rows.isEmpty)
}

@Test func undoRefusesWhenTheDisplaySetChanged() throws {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("premove-undo-displays-\(UUID().uuidString)")
    let store = SnapshotStore(root: root)
    // A buffer recorded against a DIFFERENT display set: undo would put windows
    // where they cannot be seen.
    let otherDisplay = DisplayInfo(uuid: "ZZZ", widthPx: 2560, heightPx: 1440,
                                   originX: 0, originY: 0, scale: 1, isMain: true)
    try store.saveUndo(Profile(name: "before-x",
                               displayFingerprint: DisplayFingerprint(displays: [otherDisplay]),
                               windows: []))
    // Current topology is the single AAA display; the buffer says ZZZ.
    let env = Environment(store: store, windowSource: StubScanner(windows: []),
                          topology: StubTopology(), switcher: SingleDesktopSwitcher())
    #expect(throws: UndoError.self) { _ = try commandUndo(env: env) }
}

// MARK: - Recording with nothing to see

/// What a scan returns with the screen locked and the display asleep: no
/// displays, no windows. `record` must not save that as a layout.
private final class LockedScreenScanner: WindowScanning {
    func scan(fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan {
        AXWindowSource.Scan(fingerprint: DisplayFingerprint(displays: []), windows: [], skipped: [], limitations: [])
    }
    func element(for windowID: UInt32) -> AXUIElement? { nil }
}

@Test func recordingAnEmptyScreenRefusesAndLeavesTheSavedLayoutAlone() throws {
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("premove-empty-\(UUID())")
    let store = SnapshotStore(root: root)
    let kept = Profile(name: "work", displayFingerprint: DisplayFingerprint(displays: [undoDisplay]),
                       windows: [WindowRecord(bundleID: "com.a", appName: "A", title: "Doc", indexInApp: 0,
                                              displayUUID: "AAA", frameInDisplay: Rect(x: 1, y: 2, width: 3, height: 4),
                                              spaceOrdinalOnDisplay: 1, isMinimized: false, isFullScreen: false,
                                              isHidden: false, isOnAllSpaces: false)])
    try store.save(kept)
    let env = Environment(store: store, windowSource: LockedScreenScanner(),
                          topology: StubTopology(displays: []), switcher: SingleDesktopSwitcher())
    #expect(throws: RecordError.self) { try commandRecord(name: "work", env: env, allDesktops: false) }
    #expect(try store.load(name: "work").windows.count == 1)
}

// MARK: - One scan when nothing launches

private func restoreScans(running: Bool) throws -> Int {
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("premove-scans-\(UUID())")
    let store = SnapshotStore(root: root)
    let record = WindowRecord(bundleID: running ? "com.apple.finder" : "com.example.not-installed",
                              appName: "A", title: "Doc", indexInApp: 0, displayUUID: "AAA",
                              frameInDisplay: Rect(x: 1, y: 2, width: 300, height: 200),
                              spaceOrdinalOnDisplay: nil, isMinimized: false, isFullScreen: false,
                              isHidden: false, isOnAllSpaces: false)
    try store.save(Profile(name: "p", displayFingerprint: DisplayFingerprint(displays: [undoDisplay]), windows: [record]))
    let scanner = StubScanner(windows: [])
    let env = Environment(store: store, windowSource: scanner, topology: StubTopology(),
                          switcher: SingleDesktopSwitcher())
    _ = try commandRestore(name: "p", env: env, allDesktops: false)
    return scanner.scans
}

@Test func aRestoreThatLaunchesNothingScansTheDesktopsOnce() throws {
    // The undo snapshot's scan IS the world placement plans against when
    // nothing was launched in between; scanning again would cost seconds.
    #expect(try restoreScans(running: true) == 1)
}

@Test func aRestoreThatLaunchesAnAppScansAgainAfterTheLaunch() throws {
    // A launch changes the world, so the second scan must stay.
    #expect(try restoreScans(running: false) == 2)
}

// MARK: - Auto-save before restart

private func autosaveWindows(_ n: Int) -> [LiveWindow] {
    (0..<n).map { i in
        LiveWindow(id: UInt32(i + 1), bundleID: "com.a", appName: "A", title: "w\(i)", indexInApp: i,
                   displayUUID: "AAA", frameInDisplay: Rect(x: 0, y: 0, width: 400, height: 300),
                   spaceOrdinalOnDisplay: 1, isMinimized: false, isFullScreen: false, isHidden: false,
                   isOnAllSpaces: false)
    }
}

private func autosaveEnv() -> Environment {
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("premove-autosave-\(UUID())")
    return Environment(store: SnapshotStore(root: root), windowSource: StubScanner(windows: []),
                       topology: StubTopology(), switcher: SingleDesktopSwitcher())
}

@Test func autosaveRotatesTheOldSnapshotAndKeepsItsShortcut() throws {
    let env = autosaveEnv()
    let fp = DisplayFingerprint(displays: [undoDisplay])
    _ = try commandAutoSave(env: env, windows: autosaveWindows(10), fingerprint: fp, lowRunBefore: 0)
    var first = try env.store.load(name: AutoSave.name)
    first.hotkey = Hotkey(keyCode: 29, modifiers: [.control, .option, .command])
    try env.store.save(first)

    let outcome = try commandAutoSave(env: env, windows: autosaveWindows(9), fingerprint: fp, lowRunBefore: 0)
    #expect(outcome.savedAs == AutoSave.name)
    #expect(try env.store.load(name: AutoSave.name).windows.count == 9)
    #expect(try env.store.load(name: AutoSave.name).hotkey == first.hotkey)
    #expect(try env.store.load(name: AutoSave.previousName).windows.count == 10)
    #expect(try env.store.load(name: AutoSave.previousName).hotkey == nil)   // one chord, one layout
}

@Test func aShrunkenSnapshotNeverOverwritesTheGoodOne() throws {
    let env = autosaveEnv()
    let fp = DisplayFingerprint(displays: [undoDisplay])
    _ = try commandAutoSave(env: env, windows: autosaveWindows(40), fingerprint: fp, lowRunBefore: 0)
    let outcome = try commandAutoSave(env: env, windows: autosaveWindows(5), fingerprint: fp, lowRunBefore: 0)
    #expect(outcome.savedAs == AutoSave.partialName)
    #expect(try env.store.load(name: AutoSave.name).windows.count == 40)
}

// MARK: - Same displays, new arrangement (multi-display part 1)

private let undoDisplayMoved = DisplayInfo(uuid: "AAA", widthPx: 1440, heightPx: 900,
                                           originX: 0, originY: 300, scale: 1, isMain: true)
private let secondDisplay = DisplayInfo(uuid: "BBBB1234-IMAC", widthPx: 1920, heightPx: 1080,
                                        originX: 1440, originY: 0, scale: 1, isMain: false)

private func layoutEnv(now: [DisplayInfo]) -> Environment {
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("premove-md-\(UUID())")
    return Environment(store: SnapshotStore(root: root), windowSource: StubScanner(windows: []),
                       topology: StubTopology(displays: now), switcher: SingleDesktopSwitcher())
}

@Test func restoreAcceptsTheSameDisplaysInANewArrangement() throws {
    // Same screens, one moved in System Settings: the old exact check refused.
    let profile = Profile(name: "two", displayFingerprint: DisplayFingerprint(displays: [undoDisplay, secondDisplay]),
                          windows: [])
    var movedSecond = secondDisplay
    movedSecond.originX = -1920
    try checkDisplays(profile: profile, env: layoutEnv(now: [undoDisplayMoved, movedSecond]))
}

@Test func restoreRefusalNamesTheMissingDisplay() throws {
    let profile = Profile(name: "two", displayFingerprint: DisplayFingerprint(displays: [undoDisplay, secondDisplay]),
                          windows: [])
    do {
        try checkDisplays(profile: profile, env: layoutEnv(now: [undoDisplay]))
        Issue.record("a layout with a missing display restored")
    } catch {
        #expect("\(error)".contains("not connected: BBBB1234 (1920x1080)"))
    }
}

@Test func undoAcceptsTheSameDisplaysInANewArrangement() throws {
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("premove-md-undo-\(UUID())")
    let store = SnapshotStore(root: root)
    try store.saveUndo(Profile(name: "before-x",
                               displayFingerprint: DisplayFingerprint(displays: [undoDisplay]), windows: []))
    let env = Environment(store: store, windowSource: StubScanner(windows: []),
                          topology: StubTopology(displays: [undoDisplayMoved]), switcher: SingleDesktopSwitcher())
    _ = try commandUndo(env: env)
}

// MARK: - Updating a layout by recording over it

@Test func reRecordingALayoutKeepsItsShortcutAndIdentity() throws {
    // Building a brand-new profile for an existing name would silently throw
    // away its shortcut. Updating
    // replaces the windows; the shortcut, id and creation date are the layout's.
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("premove-update-\(UUID())")
    let store = SnapshotStore(root: root)
    let created = Date(timeIntervalSince1970: 1_700_000_000)
    let hotkey = Hotkey(keyCode: 29, modifiers: [.control, .option, .command])
    let old = Profile(name: "work", createdAt: created, updatedAt: created,
                      displayFingerprint: DisplayFingerprint(displays: [undoDisplay]),
                      windows: [WindowRecord(bundleID: "com.a", appName: "A", title: "Old", indexInApp: 0,
                                             displayUUID: "AAA", frameInDisplay: Rect(x: 1, y: 2, width: 300, height: 200),
                                             spaceOrdinalOnDisplay: 1, isMinimized: false, isFullScreen: false,
                                             isHidden: false, isOnAllSpaces: false)],
                      hotkey: hotkey)
    try store.save(old)
    func live(_ id: UInt32, _ title: String) -> LiveWindow {
        LiveWindow(id: id, bundleID: "com.a", appName: "A", title: title, indexInApp: Int(id) - 1,
                   displayUUID: "AAA", frameInDisplay: Rect(x: 10, y: 20, width: 400, height: 300),
                   spaceOrdinalOnDisplay: 1, isMinimized: false, isFullScreen: false,
                   isHidden: false, isOnAllSpaces: false)
    }
    let env = Environment(store: store, windowSource: StubScanner(windows: [live(1, "New"), live(2, "Two")]),
                          topology: StubTopology(), switcher: SingleDesktopSwitcher())
    try commandRecord(name: "work", env: env, allDesktops: false)
    let updated = try store.load(name: "work")
    #expect(updated.windows.map(\.title) == ["New", "Two"])   // the windows really were replaced
    #expect(updated.hotkey == hotkey)
    #expect(updated.id == old.id)
    #expect(updated.createdAt == created)
    #expect(updated.updatedAt > created)
}

// MARK: - A restore stopped with Esc says so

private final class EscPressingScanner: WindowScanning {
    func scan(fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan { throw DesktopMoveError.cancelled }
    func element(for windowID: UInt32) -> AXUIElement? { nil }
}

@Test func escDuringTheScanEndsTheRestoreWithAPlainStoppedMessage() throws {
    // Not "could not move it: cancelled — you pressed Esc — drag it across in
    // Mission Control" and an error exit. Stopping is what the user asked for,
    // not a failure.
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("premove-esc-\(UUID())")
    let store = SnapshotStore(root: root)
    try store.save(Profile(name: "p", displayFingerprint: DisplayFingerprint(displays: [undoDisplay]), windows: []))
    let env = Environment(store: store, windowSource: EscPressingScanner(), topology: StubTopology(),
                          switcher: SingleDesktopSwitcher())
    let report = try commandRestore(name: "p", env: env, allDesktops: false)
    #expect(report.headline.hasPrefix("Stopped"))
    #expect(report.failed.isEmpty)
    #expect(!report.rendered().contains("Mission Control"))
}

@Test func aRestoreStoppedPartWayLeadsWithStoppedNotEveryWindowInPlace() {
    var report = RestoreReport()
    report.add(.note, "Stopped: you pressed Esc. 3 remaining step(s) were not done.")
    #expect(report.headline.hasPrefix("Stopped"))
    #expect(!report.headline.contains("already in place"))
}

@Test func aTestRestoreNeverOpensNewWindowsInRealApps() throws {
    // Finder is always running; with no live window matching its record the
    // real launcher would press New Finder Window on the Mac running the tests.
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("premove-nw-\(UUID())")
    let store = SnapshotStore(root: root)
    let record = WindowRecord(bundleID: "com.apple.finder", appName: "Finder", title: "Doc", indexInApp: 0,
                              displayUUID: "AAA", frameInDisplay: Rect(x: 1, y: 2, width: 300, height: 200),
                              spaceOrdinalOnDisplay: nil, isMinimized: false, isFullScreen: false,
                              isHidden: false, isOnAllSpaces: false)
    try store.save(Profile(name: "p", displayFingerprint: DisplayFingerprint(displays: [undoDisplay]), windows: [record]))
    let env = Environment(store: store, windowSource: StubScanner(windows: []), topology: StubTopology(),
                          switcher: SingleDesktopSwitcher())
    // Stop here if the guard is off: going on would open a real window.
    guard !env.opensNewWindows else { Issue.record("a test environment would open real windows"); return }
    let report = try commandRestore(name: "p", env: env, allDesktops: false)
    #expect(!report.rows.contains { $0.detail.contains("new Finder window") })
}


@Test func recordSavesWhichAppsCouldNotBeRead() throws {
    // Fusion answering with 0 windows must be remembered, or a later restore
    // treats its windows as not part of the layout and moves them aside.
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("premove-unread-\(UUID())")
    let store = SnapshotStore(root: root)
    let window = LiveWindow(id: 1, bundleID: "com.a", appName: "A", title: "Doc", indexInApp: 0, displayUUID: "AAA",
                            frameInDisplay: Rect(x: 1, y: 2, width: 300, height: 200), spaceOrdinalOnDisplay: nil,
                            isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    let skipped = [
        AXWindowSource.SkippedWindow(appName: "Fusion", bundleID: "com.autodesk.fusion360",
                                     reason: .axListedFewerThanCGWindowList, detail: "3 could not be read"),
        // An id-less hosting view is not an unreadable app: cmux's real windows were recorded.
        AXWindowSource.SkippedWindow(appName: "cmux", bundleID: "com.cmuxterm.app",
                                     reason: .noWindowID, detail: "window 0 has no CGWindowID"),
    ]
    let env = Environment(store: store, windowSource: StubScanner(windows: [window], skipped: skipped),
                          topology: StubTopology(), switcher: SingleDesktopSwitcher())
    try commandRecord(name: "u", env: env, allDesktops: false)
    #expect(try store.load(name: "u").unreadableBundles == ["com.autodesk.fusion360"])
}

// MARK: - Full screen: whose windows, and Esc puts them back
//
// A restore must not take an app the layout does not hold out of full screen,
// and Esc during the scan must not leave windows out of full screen.

private final class FullScreenSpaces: SpacesProvider, @unchecked Sendable {
    var asked: [Set<String>?] = []
    var reentered: [UInt32] = []
    var isAvailable: Bool { false }
    var canReadSpaces: Bool { false }
    func userSpaceOrdinals() -> [String: [UInt64]] { [:] }
    func spaceOrdinal(forWindow id: UInt32, displayUUID: String) -> Int? { nil }
    func windowsOnVisibleSpaces(among ids: [UInt32]) -> Set<UInt32>? { nil }
    func move(windowID: UInt32, toOrdinal ordinal: Int, onDisplay displayUUID: String) throws {}
    func exitFullScreen(onlyApps: Set<String>?) -> FullScreenOutcome {
        asked.append(onlyApps); return FullScreenOutcome(exited: [42])
    }
    func reenterFullScreen(_ windowIDs: [UInt32]) -> [String] { reentered += windowIDs; return [] }
}

private final class CancellingScanner: WindowScanning {
    func scan(fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan { throw DesktopMoveError.cancelled }
    func element(for windowID: UInt32) -> AXUIElement? { nil }
}

private func fullScreenEnv(_ spaces: FullScreenSpaces, scanner: any WindowScanning) throws -> Environment {
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("premove-fs-\(UUID())")
    let store = SnapshotStore(root: root)
    // Not installed and not running, so nothing real is launched or opened.
    let record = WindowRecord(bundleID: "com.example.layout-app", appName: "A", title: "Doc", indexInApp: 0,
                              displayUUID: "AAA", frameInDisplay: Rect(x: 1, y: 2, width: 300, height: 200),
                              spaceOrdinalOnDisplay: nil, isMinimized: false, isFullScreen: false,
                              isHidden: false, isOnAllSpaces: false)
    try store.save(Profile(name: "p", displayFingerprint: DisplayFingerprint(displays: [undoDisplay]), windows: [record]))
    return Environment(store: store, windowSource: scanner, topology: StubTopology(),
                       switcher: SingleDesktopSwitcher(), spaces: spaces)
}

@Test func aRestoreTakesOnlyTheLayoutsAppsOutOfFullScreen() throws {
    let spaces = FullScreenSpaces()
    let env = try fullScreenEnv(spaces, scanner: StubScanner(windows: []))
    _ = try commandRestore(name: "p", env: env, allDesktops: false)
    #expect(spaces.asked.count == 1)
    #expect(spaces.asked.first! == ["com.example.layout-app"])
}

@Test func recordStillTakesEveryAppOutOfFullScreen() throws {
    // Record must see every window, whatever app it belongs to.
    let spaces = FullScreenSpaces()
    let window = LiveWindow(id: 1, bundleID: "com.a", appName: "A", title: "Doc", indexInApp: 0, displayUUID: "AAA",
                            frameInDisplay: Rect(x: 1, y: 2, width: 300, height: 200), spaceOrdinalOnDisplay: nil,
                            isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    let env = try fullScreenEnv(spaces, scanner: StubScanner(windows: [window]))
    try commandRecord(name: "r", env: env, allDesktops: true)
    #expect(spaces.asked.count == 1)
    #expect(spaces.asked.first! == nil)
}

@Test func escDuringTheScanPutsFullScreenWindowsBackAndOffersNoUndo() throws {
    let spaces = FullScreenSpaces()
    let env = try fullScreenEnv(spaces, scanner: CancellingScanner())
    let report = try commandRestore(name: "p", env: env, allDesktops: false)
    #expect(spaces.reentered == [42])
    #expect(report.stoppedBeforeAnyMove)
}

// MARK: - A restore's first look skips the walk

/// Two desktops; the user stands on desktop 1. Every switch is remembered.
private final class TwoDesktopSwitcher: DesktopSwitching, @unchecked Sendable {
    private(set) var requested: [UInt64] = []
    private var current: UInt64 = 1
    func userSpaces(onDisplay uuid: String) -> [UInt64] { [1, 2] }
    func currentSpace(onDisplay uuid: String) -> UInt64? { current }
    func setCurrentSpace(_ space: UInt64, onDisplay uuid: String) -> Bool {
        requested.append(space); current = space; return true
    }
}

private let finderFrame = Rect(x: 1, y: 2, width: 300, height: 200)

/// A layout with one Finder window on desktop 2 (Finder is always running,
/// so nothing is launched), and the window list showing it at `liveFrame`.
private func restoreWithWindowOnDesktop2(liveFrame: Rect, liveTitle: String = "Docs",
                                         spaces: SpacesProvider? = nil) throws -> (TwoDesktopSwitcher, StubScanner, Profile) {
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("premove-quick-\(UUID())")
    let store = SnapshotStore(root: root)
    let record = WindowRecord(bundleID: "com.apple.finder", appName: "Finder", title: "Docs", indexInApp: 0,
                              displayUUID: "AAA", frameInDisplay: finderFrame, spaceOrdinalOnDisplay: 2,
                              isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    try store.save(Profile(name: "p", displayFingerprint: DisplayFingerprint(displays: [undoDisplay]), windows: [record]))
    let onDesktop2 = LiveWindow(id: 7, bundleID: "com.apple.finder", appName: "Finder", title: liveTitle, indexInApp: 0,
                                displayUUID: "AAA", frameInDisplay: liveFrame, spaceOrdinalOnDisplay: 2,
                                isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    let switcher = TwoDesktopSwitcher()
    let scanner = StubScanner(windows: [])
    let env = Environment(store: store, windowSource: scanner, topology: StubTopology(), switcher: switcher,
                          spaces: spaces, windowList: { _ in [onDesktop2] }, titlesReadable: { true })
    _ = try commandRestore(name: "p", env: env)
    return (switcher, scanner, try store.loadUndo())
}

@Test func aRestoreWithNothingToDoOnOtherDesktopsNeverSwitchesDesktops() throws {
    let (switcher, scanner, undo) = try restoreWithWindowOnDesktop2(liveFrame: finderFrame)
    #expect(switcher.requested.isEmpty, "the undo scan walked")
    #expect(scanner.scans == 1, "one read of the desktop on screen")
    // The undo buffer still holds the window on desktop 2, read from the
    // window list, so it says its minimized state was not seen.
    #expect(undo.windows.count == 1)
    #expect(undo.windows.first?.spaceOrdinalOnDisplay == 2)
    #expect(undo.windows.first?.minimizedUnknown == true)
}

@Test func aRestoreThatMustFrameAWindowOnAnotherDesktopWalksForItsHandle() throws {
    let (switcher, _, _) = try restoreWithWindowOnDesktop2(liveFrame: Rect(x: 90, y: 90, width: 300, height: 200))
    #expect(switcher.requested.contains(2), "the window on desktop 2 needs a handle: the restore must walk")
}

@Test func aRestoreThatTookAWindowOutOfFullScreenWalksAsBefore() throws {
    // A window leaving full screen is still settling on its desktop when the
    // window list would be read; the walk reads it later and over
    // Accessibility, the path that is proven for it.
    let (switcher, _, _) = try restoreWithWindowOnDesktop2(liveFrame: finderFrame, spaces: FullScreenSpaces())
    #expect(!switcher.requested.isEmpty, "the undo scan should have walked")
}

@Test func aRestoreWhoseWindowListTitlesDisagreeWithTheLayoutWalksAsBefore() throws {
    let (switcher, _, _) = try restoreWithWindowOnDesktop2(liveFrame: finderFrame, liveTitle: "Docs — renamed")
    #expect(!switcher.requested.isEmpty, "the undo scan should have walked")
}


// MARK: - Record and verify without a walk

/// One desktop on screen (empty here) and window 7 on desktop 2, readable
/// through "tokens" with a handle.
private final class TokenStubScanner: WindowScanning {
    private(set) var scans = 0
    let onDesktop2: LiveWindow
    init(_ window: LiveWindow) { onDesktop2 = window }
    func scan(fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan {
        scans += 1
        return AXWindowSource.Scan(fingerprint: fingerprint, windows: [], skipped: [], limitations: [])
    }
    /// The desktop on screen is empty: no handle here. Window 7's comes
    /// with the token reading, as `AXWindowSource`'s does.
    func element(for windowID: UInt32) -> AXUIElement? { nil }
    func readOtherDesktops(fingerprint: DisplayFingerprint) throws -> OtherDesktopsReading? {
        OtherDesktopsReading(windows: [onDesktop2], handles: [onDesktop2.id: AXUIElementCreateApplication(getpid())])
    }
}

private func tokenEnv(spaces: SpacesProvider? = nil) -> (Environment, TwoDesktopSwitcher, SnapshotStore) {
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("premove-tokens-\(UUID())")
    let store = SnapshotStore(root: root)
    let window = LiveWindow(id: 7, bundleID: "com.example.notes", appName: "Notes", title: "Plan", indexInApp: 0,
                            displayUUID: "AAA", frameInDisplay: finderFrame, spaceOrdinalOnDisplay: 2,
                            isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    let switcher = TwoDesktopSwitcher()
    let env = Environment(store: store, windowSource: TokenStubScanner(window), topology: StubTopology(),
                          switcher: switcher, spaces: spaces, windowList: { _ in [window] }, titlesReadable: { true })
    return (env, switcher, store)
}

@Test func recordReadsOtherDesktopsWithoutWalking() throws {
    let (env, switcher, store) = tokenEnv()
    try commandRecord(name: "r", env: env, allDesktops: true)
    #expect(switcher.requested.isEmpty, "record walked")
    let saved = try store.load(name: "r")
    #expect(saved.windows.map(\.title) == ["Plan"])
    #expect(saved.windows.first?.spaceOrdinalOnDisplay == 2)
}

@Test func verifyReadsOtherDesktopsWithoutWalking() throws {
    let (env, switcher, _) = tokenEnv()
    try commandRecord(name: "r", env: env, allDesktops: true)
    let rows = try commandVerify(name: "r", env: env, allDesktops: true)
    #expect(switcher.requested.isEmpty, "verify walked")
    #expect(rows.count == 1)
}

@Test func aDryRunReadsOtherDesktopsWithoutWalking() throws {
    let (env, switcher, _) = tokenEnv()
    try commandRecord(name: "r", env: env, allDesktops: true)
    _ = try buildPlan(profileName: "r", env: env, allDesktops: true)
    #expect(switcher.requested.isEmpty, "the dry run walked")
}

@Test func undoReadsOtherDesktopsWithoutWalking() throws {
    let (env, switcher, store) = tokenEnv()
    try commandRecord(name: "r", env: env, allDesktops: true)
    try store.saveUndo(try store.load(name: "r"))
    _ = try commandUndo(env: env, allDesktops: true)
    #expect(switcher.requested.isEmpty, "undo walked")
}

@Test func recordAndUndoWalkAfterTakingWindowsOutOfFullScreen() throws {
    // Those windows may still be settling on their desktops; the walk reads
    // them later and over Accessibility, as a restore does.
    let (env, switcher, store) = tokenEnv(spaces: FullScreenSpaces())
    // The stub's walk sees no windows, so nothing is saved: only the walk matters here.
    _ = try? commandRecord(name: "r", env: env, allDesktops: true)
    #expect(!switcher.requested.isEmpty, "record should have walked")
    let walkedForRecord = switcher.requested.count
    try store.saveUndo(Profile(name: "u", displayFingerprint: DisplayFingerprint(displays: [undoDisplay]), windows: []))
    _ = try commandUndo(env: env, allDesktops: true)
    #expect(switcher.requested.count > walkedForRecord, "undo should have walked")
}

// MARK: - Partial restore and Tidy

@Test func restoreOnlyTakesOnlyTheSelectedAppsOutOfFullScreen() throws {
    let spaces = FullScreenSpaces()
    let env = try fullScreenEnv(spaces, scanner: StubScanner(windows: []))
    _ = try commandRestoreOnly(name: "p", selection: RestoreSelection(apps: ["com.example.layout-app"],
                                                                     desktop: nil, display: nil),
                               env: env, allDesktops: false)
    #expect(spaces.asked == [["com.example.layout-app"]])
}

@Test func aSelectionThatMatchesNothingSaysWhatExistsAndMovesNothing() throws {
    let spaces = FullScreenSpaces()
    let env = try fullScreenEnv(spaces, scanner: StubScanner(windows: []))
    let profile = try env.store.load(name: "p")
    #expect(throws: PartialRestoreError.self) {
        _ = try resolveSelection(app: "Nope", desktop: nil, display: nil, profile: profile, displayNames: [:])
    }
    do {
        _ = try resolveSelection(app: "Nope", desktop: nil, display: nil, profile: profile, displayNames: [:])
    } catch let error as PartialRestoreError {
        #expect(error.description == "Nothing in 'p' matches app 'Nope'. It has: A.")
    }
    #expect(throws: PartialRestoreError.self) {
        _ = try commandRestoreOnly(name: "p", selection: RestoreSelection(apps: ["com.nope"], desktop: nil, display: nil),
                                   env: env, allDesktops: false)
    }
    #expect(spaces.asked.isEmpty)                       // no session, nothing taken out of full screen
    #expect(throws: StoreError.self) { _ = try env.store.loadUndo() }   // no undo buffer written
}

@Test func anAppIsFoundByItsNameOrBundleIDInAnyCase() throws {
    let env = try fullScreenEnv(FullScreenSpaces(), scanner: StubScanner(windows: []))
    let profile = try env.store.load(name: "p")
    #expect(try resolveSelection(app: "a", desktop: nil, display: nil, profile: profile, displayNames: [:]).apps
            == ["com.example.layout-app"])
    #expect(try resolveSelection(app: "COM.EXAMPLE.LAYOUT-APP", desktop: nil, display: nil, profile: profile,
                                 displayNames: [:]).apps == ["com.example.layout-app"])
    #expect(try resolveSelection(app: nil, desktop: nil, display: "built-in", profile: profile,
                                 displayNames: ["AAA": "Built-in Retina Display"]).display == "AAA")
}

@Test func tidyWithoutAHomeSaysHowToSetOne() throws {
    let env = try fullScreenEnv(FullScreenSpaces(), scanner: StubScanner(windows: []))
    do { _ = try commandTidy(env: env, allDesktops: false); Issue.record("expected an error") }
    catch let error as PartialRestoreError {
        #expect(error.description == "No home layout set. Choose one with: premove tidy --home <layout>")
    }
}

@Test func tidyWithADeletedHomeSaysSo() throws {
    let env = try fullScreenEnv(FullScreenSpaces(), scanner: StubScanner(windows: []))
    try env.store.saveTidyHome("gone")
    do { _ = try commandTidy(env: env, allDesktops: false); Issue.record("expected an error") }
    catch let error as PartialRestoreError {
        #expect(error.description == "Home layout 'gone' no longer exists. Choose one with: premove tidy --home <layout>")
    }
}

@Test func tidyTakesNothingOutOfFullScreen() throws {
    let spaces = FullScreenSpaces()
    let env = try fullScreenEnv(spaces, scanner: StubScanner(windows: []))
    try env.store.saveTidyHome("p")
    _ = try commandTidy(env: env, allDesktops: false)
    #expect(spaces.asked.isEmpty)
    #expect(spaces.reentered.isEmpty)
}

@Test func bothRefuseWhenTheDisplaysChanged() throws {
    let spaces = FullScreenSpaces()
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("premove-pr-\(UUID())")
    let store = SnapshotStore(root: root)
    let other = DisplayInfo(uuid: "BBB", widthPx: 3840, heightPx: 2160, originX: 1440, originY: 0, scale: 2, isMain: false)
    let record = WindowRecord(bundleID: "com.a", appName: "A", title: "Doc", indexInApp: 0, displayUUID: "BBB",
                              frameInDisplay: Rect(x: 1, y: 2, width: 300, height: 200), spaceOrdinalOnDisplay: 1,
                              isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    try store.save(Profile(name: "two", displayFingerprint: DisplayFingerprint(displays: [undoDisplay, other]),
                           windows: [record]))
    try store.saveTidyHome("two")
    let env = Environment(store: store, windowSource: StubScanner(windows: []), topology: StubTopology(),
                          switcher: SingleDesktopSwitcher(), spaces: spaces)
    var restoreError = ""
    do { _ = try commandRestore(name: "two", env: env, allDesktops: false) } catch { restoreError = "\(error)" }
    #expect(!restoreError.isEmpty)
    for run in [{ _ = try commandRestoreOnly(name: "two", selection: .everything, env: env, allDesktops: false) },
                { _ = try commandTidy(env: env, allDesktops: false) }] {
        do { try run(); Issue.record("expected a refusal") } catch { #expect("\(error)" == restoreError) }
    }
}

@Test func theHomeLayoutRoundTrips() throws {
    let store = SnapshotStore(root: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("premove-h-\(UUID())"))
    #expect(store.loadTidyHome() == nil)
    try store.saveTidyHome("laptop")
    #expect(store.loadTidyHome() == "laptop")
    try store.saveTidyHome(nil)
    #expect(store.loadTidyHome() == nil)
}

// An app's full-screen window outside the selection comes
// out with the app; whatever the narrowed plan did not place goes back in.
@Test func restoreOnlyPutsBackFullScreenWindowsItDidNotPlace() throws {
    let spaces = FullScreenSpaces()      // reports window 42 taken out
    let env = try fullScreenEnv(spaces, scanner: StubScanner(windows: []))
    _ = try commandRestoreOnly(name: "p", selection: RestoreSelection(apps: ["com.example.layout-app"],
                                                                     desktop: nil, display: nil),
                               env: env, allDesktops: false)
    #expect(spaces.reentered == [42])
}

// Esc is a stop, not a failure, and full screen goes back.
@Test func escDuringAPartialRestoreIsAStopAndPutsFullScreenBack() throws {
    let spaces = FullScreenSpaces()
    let env = try fullScreenEnv(spaces, scanner: CancellingScanner())
    let report = try commandRestoreOnly(name: "p", selection: RestoreSelection(apps: ["com.example.layout-app"],
                                                                              desktop: nil, display: nil),
                                        env: env, allDesktops: true)
    #expect(report.stoppedBeforeAnyMove)
    #expect(spaces.reentered == [42])
}

@Test func escDuringTidyIsAStop() throws {
    let env = try fullScreenEnv(FullScreenSpaces(), scanner: CancellingScanner())
    try env.store.saveTidyHome("p")
    #expect(try commandTidy(env: env, allDesktops: true).stoppedBeforeAnyMove)
}

// MARK: - Partial restore: smaller rules

private func onDesktop(_ ordinal: Int, bundle: String = "com.a", app: String = "A") -> WindowRecord {
    WindowRecord(bundleID: bundle, appName: app, title: "Doc", indexInApp: 0, displayUUID: "AAA",
                 frameInDisplay: Rect(x: 1, y: 2, width: 300, height: 200), spaceOrdinalOnDisplay: ordinal,
                 isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
}

// A desktop that matches nothing lists the layout's desktops, not its apps;
// an app selection is described by name.
@Test func aMissedDesktopListsTheLayoutsDesktops() {
    let p = Profile(name: "w", displayFingerprint: DisplayFingerprint(displays: []),
                    windows: [onDesktop(1), onDesktop(3), onDesktop(3, bundle: "com.b", app: "B")])
    let error = nothingSelected(p, RestoreSelection(apps: nil, desktop: 9, display: nil), numbering: nil)
    #expect(error.description == "Nothing in 'w' matches desktop 9. It has: desktops 1, 3.")
    let byApp = nothingSelected(p, RestoreSelection(apps: ["com.b"], desktop: 1, display: nil), numbering: nil)
    #expect(byApp.description.hasPrefix("Nothing in 'w' matches app B on desktop 1."))
}

// --home with --dry-run plans against that layout without saving it, and
// an automatic save cannot be the home (it changes every 10 minutes).
@Test func aDryRunWithAHomeDoesNotSaveIt() throws {
    let env = try fullScreenEnv(FullScreenSpaces(), scanner: StubScanner(windows: []))
    let plan = try planTidy(env: env, allDesktops: false, home: "p")
    #expect(plan.home == "p")
    #expect(env.store.loadTidyHome() == nil)
}

@Test func anAutomaticSaveCannotBeTheHome() throws {
    let env = try fullScreenEnv(FullScreenSpaces(), scanner: StubScanner(windows: []))
    try env.store.save(Profile(name: AutoSave.name, displayFingerprint: DisplayFingerprint(displays: [undoDisplay]),
                               windows: [onDesktop(1)]))
    #expect(throws: (any Error).self) { try setTidyHome(AutoSave.name, env: env) }
    #expect(env.store.loadTidyHome() == nil)
    try setTidyHome("p", env: env)
    #expect(env.store.loadTidyHome() == "p")
    #expect(throws: (any Error).self) { try setTidyHome("nope", env: env) }
}

// The report of a partial restore lists scan gaps only for selected apps.
@Test func aPartialRestoreReportsOnlyTheSelectedAppsScanGaps() throws {
    let skipped = [AXWindowSource.SkippedWindow(appName: "A", bundleID: "com.example.layout-app",
                                                reason: .noWindowID, detail: "window 0 has no CGWindowID"),
                   AXWindowSource.SkippedWindow(appName: "Other", bundleID: "com.other",
                                                reason: .noWindowID, detail: "window 0 has no CGWindowID")]
    let env = try fullScreenEnv(FullScreenSpaces(), scanner: StubScanner(windows: [], skipped: skipped))
    let report = try commandRestoreOnly(name: "p", selection: RestoreSelection(apps: ["com.example.layout-app"],
                                                                              desktop: nil, display: nil),
                                        env: env, allDesktops: false)
    let unreadable = report.rows.filter { $0.status == .unreadable }.map(\.detail)
    #expect(unreadable.contains { $0.hasPrefix("A — ") })
    #expect(!unreadable.contains { $0.hasPrefix("Other — ") })
}

// Flags may come before the layout name.
@Test func flagValuesAreNotTakenForTheLayoutName() {
    #expect(positionalArguments(["restore", "--app", "Finder", "laptop"]) == ["restore", "laptop"])
    #expect(positionalArguments(["restore", "laptop", "--desktop", "3", "--dry-run"]) == ["restore", "laptop"])
    #expect(positionalArguments(["tidy", "--home", "laptop"]) == ["tidy"])
    #expect(positionalArguments(["record", "--current-only", "work"]) == ["record", "work"])
}

// MARK: - Remembered ungrabbable apps

/// Moves are possible and recorded; `failWith` makes every move throw it.
/// Three desktops; `canCreateDesktop` lets more be added, recorded too.
private final class RecordingMoveSpaces: SpacesProvider, @unchecked Sendable {
    var moved: [UInt32] = []
    var created: [String] = []
    var failWith: DesktopMoveError?
    var canCreateDesktop = false
    /// Whether an app can be moved with all its windows at once; recorded too.
    var movesWhole = false
    var movedWhole: [UInt32] = []
    func canMoveWholeApp(_ bundleID: String) -> Bool { movesWhole }
    func moveWholeApp(owning windowID: UInt32, planned: Set<UInt32>, toOrdinal ordinal: Int,
                      onDisplay displayUUID: String) throws { movedWhole.append(windowID) }
    var isAvailable: Bool { true }
    var canReadSpaces: Bool { true }
    func userSpaceOrdinals() -> [String: [UInt64]] { ["AAA": [10, 20, 30]] }
    func spaceOrdinal(forWindow id: UInt32, displayUUID: String) -> Int? { nil }
    func windowsOnVisibleSpaces(among ids: [UInt32]) -> Set<UInt32>? { nil }
    func move(windowID: UInt32, toOrdinal ordinal: Int, onDisplay displayUUID: String) throws {
        moved.append(windowID)
        if let failWith { throw failWith }
    }
    func createDesktop(onDisplay displayUUID: String) throws { created.append(displayUUID) }
}

/// Not installed and not running, so nothing real is launched.
private let grabless = "com.example.grabless"

/// Window 5 is on desktop 2; the layout has it on `desktop`. `version` is
/// asked for the app's version, given the scanner to tell when it is asked.
/// What is remembered was seen in "login"; `login` is the one now.
private func grablessEnv(remembered: Bool, file: Bool = true, spaces: RecordingMoveSpaces = RecordingMoveSpaces(),
                         app: String = grabless, desktop: Int = 1, login: String? = "login",
                         version: @escaping (StubScanner) -> String? = { _ in "1.0" }) throws -> (Environment, URL) {
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("premove-grab-\(UUID())")
    let store = SnapshotStore(root: root)
    let frame = Rect(x: 10, y: 20, width: 300, height: 200)
    let record = WindowRecord(bundleID: app, appName: "Grabless", title: "Doc", indexInApp: 0, displayUUID: "AAA",
                              frameInDisplay: frame, spaceOrdinalOnDisplay: desktop, isMinimized: false,
                              isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    let layout = Profile(name: "p", displayFingerprint: DisplayFingerprint(displays: [undoDisplay]), windows: [record])
    try store.save(layout)
    try store.saveTidyHome("p")
    try store.saveUndo(layout)
    let live = LiveWindow(id: 5, bundleID: app, appName: "Grabless", title: "Doc", indexInApp: 0, displayUUID: "AAA",
                          frameInDisplay: frame, spaceOrdinalOnDisplay: 2, isMinimized: false,
                          isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    let url = root.appendingPathComponent("ungrabbable.json")
    if remembered {
        var apps = UngrabbableApps()
        apps.remember(bundleID: app, version: "1.0", session: "login", now: Date())
        try apps.save(to: url)
    }
    let scanner = StubScanner(windows: [live])
    let env = Environment(store: store, windowSource: scanner, topology: StubTopology(),
                          switcher: SingleDesktopSwitcher(), spaces: spaces,
                          ungrabbableFile: file ? url : nil, appVersion: { _ in version(scanner) }, loginSession: login)
    return (env, url)
}

private func movesWindow5(_ actions: [RestoreAction]) -> Bool {
    actions.contains { if case .moveToSpace(5, _, _) = $0 { return true } else { return false } }
}

private func saysGrabless(_ actions: [RestoreAction]) -> Bool {
    actions.contains { if case .cannotGrab(let m, [5]) = $0 { return m.hasPrefix("Grabless: not moved") } else { return false } }
}

@Test func plansMoveTheWindowWhenTheAppIsNotRemembered() throws {
    let (env, _) = try grablessEnv(remembered: false)
    #expect(movesWindow5(try buildPlan(profileName: "p", env: env, allDesktops: false).2))
    #expect(movesWindow5(try planTidy(env: env, allDesktops: false).actions))
    #expect(movesWindow5(try planRestoreOnly(name: "p", selection: .everything, env: env, allDesktops: false).actions))
}

@Test func dryRunsOfRestoreTidyAndRestoreOnlySkipARememberedApp() throws {
    let (env, _) = try grablessEnv(remembered: true)
    let restore = try buildPlan(profileName: "p", env: env, allDesktops: false).2
    let tidy = try planTidy(env: env, allDesktops: false).actions
    let only = try planRestoreOnly(name: "p", selection: .everything, env: env, allDesktops: false).actions
    for plan in [restore, tidy, only] {
        #expect(!movesWindow5(plan))
        #expect(saysGrabless(plan))
    }
}

@Test func restoreTidyRestoreOnlyAndUndoDoNotDragARememberedApp() throws {
    let runs: [(Environment) throws -> RestoreReport] = [
        { try commandRestore(name: "p", env: $0, allDesktops: false) },
        { try commandTidy(env: $0, allDesktops: false) },
        { try commandRestoreOnly(name: "p", selection: .everything, env: $0, allDesktops: false) },
        { try commandUndo(env: $0, allDesktops: false) },
    ]
    for (index, run) in runs.enumerated() {
        let spaces = RecordingMoveSpaces()
        let (env, _) = try grablessEnv(remembered: true, spaces: spaces)
        let report = try run(env)
        #expect(spaces.moved.isEmpty, "run \(index) dragged the remembered app")
        #expect(report.rows.contains { $0.status == .cannotGrab && $0.windows == [5] && $0.detail.hasPrefix("Grabless: not moved") },
                "run \(index) did not say why")
    }
}

// A restart clears what made macOS refuse, so nothing may still be skipped
// after one.
@Test func everyCommandTriesARememberedAppAgainInTheNextLogin() throws {
    for (index, run) in everyCommand.enumerated() {
        let spaces = RecordingMoveSpaces()
        let (env, _) = try grablessEnv(remembered: true, spaces: spaces, login: "next login")
        let report = try run(env)
        #expect(spaces.moved == [5], "run \(index) still skips it")
        #expect(!report.rows.contains { $0.status == .cannotGrab }, "run \(index)")
    }
}

// While macOS refuses drags, an app can still go home as a whole.
@Test func everyCommandMovesARememberedAppAsAWholeWhenThatWorks() throws {
    for (index, run) in everyCommand.enumerated() {
        let spaces = RecordingMoveSpaces()
        spaces.movesWhole = true
        let (env, _) = try grablessEnv(remembered: true, spaces: spaces)
        let report = try run(env)
        #expect(spaces.moved.isEmpty, "run \(index) pressed on it")
        #expect(spaces.movedWhole == [5], "run \(index)")
        #expect(report.rows.contains { $0.status == .placed && $0.windows == [5] }, "run \(index)")
        #expect(!report.rows.contains { $0.status == .cannotGrab }, "run \(index)")
    }
}

private var everyCommand: [(Environment) throws -> RestoreReport] {
    [{ try commandRestore(name: "p", env: $0, allDesktops: false) },
     { try commandTidy(env: $0, allDesktops: false) },
     { try commandRestoreOnly(name: "p", selection: .everything, env: $0, allDesktops: false) },
     { try commandUndo(env: $0, allDesktops: false) }]
}

@Test func noFileMeansNothingIsSkipped() throws {
    let (env, _) = try grablessEnv(remembered: true, file: false)
    #expect(movesWindow5(try planTidy(env: env, allDesktops: false).actions))
}

@Test func aWindowThatCouldNotBeGrabbedIsRememberedByEveryCommand() throws {
    let runs: [(Environment) throws -> RestoreReport] = [
        { try commandRestore(name: "p", env: $0, allDesktops: false) },
        { try commandTidy(env: $0, allDesktops: false) },
        { try commandRestoreOnly(name: "p", selection: .everything, env: $0, allDesktops: false) },
        { try commandUndo(env: $0, allDesktops: false) },
    ]
    for (index, run) in runs.enumerated() {
        let spaces = RecordingMoveSpaces()
        spaces.failWith = DesktopMoveError("no part of its title bar would drag it", everyPressMissed: true)
        let (env, url) = try grablessEnv(remembered: false, spaces: spaces)
        _ = try run(env)
        #expect(spaces.moved == [5], "run \(index) did not try the move")
        #expect(UngrabbableApps.load(from: url).entry(bundleID: grabless, version: "1.0", session: "login") != nil,
                "run \(index) did not remember the app")
    }
}

// The note counts windows, so the rows must keep naming
// them all the way out of every command.
@Test func everyCommandsReportStillNamesTheWindowItMoved() throws {
    let runs: [(Environment) throws -> RestoreReport] = [
        { try commandRestore(name: "p", env: $0, allDesktops: false) },
        { try commandTidy(env: $0, allDesktops: false) },
        { try commandRestoreOnly(name: "p", selection: .everything, env: $0, allDesktops: false) },
        { try commandUndo(env: $0, allDesktops: false) },
    ]
    for (index, run) in runs.enumerated() {
        let (env, _) = try grablessEnv(remembered: false)
        let moved = try run(env).rows.filter { $0.status == .placed }
        #expect(moved.map(\.windows) == [[5]], "run \(index)")
    }
}

// The full-screen row names its window; without that, a restore that only took
// one out of full screen would say "No windows were moved."
@Test func aWindowTakenOutOfFullScreenIsCountedUnlessRestoreOnlyPutsItBack() throws {
    let restoring = FullScreenSpaces(), undoing = FullScreenSpaces(), only = FullScreenSpaces()
    let empty = StubScanner(windows: [])
    #expect(try commandRestore(name: "p", env: try fullScreenEnv(restoring, scanner: empty), allDesktops: false).placedWindows == 1)
    let undoEnv = try fullScreenEnv(undoing, scanner: empty)
    try undoEnv.store.saveUndo(try undoEnv.store.load(name: "p"))
    #expect(try commandUndo(env: undoEnv, allDesktops: false).placedWindows == 1)
    let report = try commandRestoreOnly(name: "p", selection: .everything, env: try fullScreenEnv(only, scanner: empty),
                                        allDesktops: false)
    #expect(only.reentered == [42])
    #expect(report.placedWindows == 0)
}

@Test func chromeIsDraggedUnlessItIsRemembered() throws {
    // Tidy and its plan only: they never launch an app, and the launcher
    // here is the real one.
    for remembered in [false, true] {
        let spaces = RecordingMoveSpaces()
        let (env, _) = try grablessEnv(remembered: remembered, spaces: spaces, app: "com.google.Chrome")
        #expect(movesWindow5(try planTidy(env: env, allDesktops: false).actions) == !remembered)
        let report = try commandTidy(env: env, allDesktops: false)
        #expect(spaces.moved == (remembered ? [] : [5]))
        #expect(report.rows.contains { $0.status == .cannotGrab && $0.windows == [5] } == remembered)
    }
}

// MARK: - No desktop for a window that is then skipped
//
// The fake Mac here has 3 desktops and window 5 belongs on a fourth. Not remembered,
// it is moved, so the fourth is added; remembered, it stays, so none is.

private func canAddDesktops() -> RecordingMoveSpaces {
    let spaces = RecordingMoveSpaces()
    spaces.canCreateDesktop = true
    return spaces
}

private func desktopsAdded(_ actions: [RestoreAction]) -> Int {
    actions.filter { if case .createDesktop = $0 { return true } else { return false } }.count
}

@Test func aDryRunAddsADesktopOnlyForAWindowThatMoves() throws {
    let (moving, _) = try grablessEnv(remembered: false, spaces: canAddDesktops(), desktop: 4)
    let moved = try buildPlan(profileName: "p", env: moving, allDesktops: false).2
    #expect(desktopsAdded(moved) == 1)
    #expect(movesWindow5(moved))
    let plan = try buildPlan(profileName: "p", env: try grablessEnv(remembered: true, spaces: canAddDesktops(), desktop: 4).0,
                             allDesktops: false).2
    #expect(desktopsAdded(plan) == 0)
    #expect(!movesWindow5(plan))
    #expect(saysGrabless(plan))
    // Remembered, but it goes as a whole: it moves, so its desktop is added.
    let whole = canAddDesktops()
    whole.movesWhole = true
    let together = try buildPlan(profileName: "p", env: try grablessEnv(remembered: true, spaces: whole, desktop: 4).0,
                                 allDesktops: false).2
    #expect(desktopsAdded(together) == 1)
    #expect(movesWindow5(together))
    #expect(!saysGrabless(together))
}

@Test func restoreAndUndoAddADesktopOnlyForAWindowTheyMove() throws {
    let runs: [(Environment) throws -> RestoreReport] = [
        { try commandRestore(name: "p", env: $0, allDesktops: false) },
        { try commandUndo(env: $0, allDesktops: false) },
    ]
    for (index, run) in runs.enumerated() {
        let moving = canAddDesktops()
        _ = try run(try grablessEnv(remembered: false, spaces: moving, desktop: 4).0)
        #expect(moving.created == ["AAA"], "run \(index)")
        #expect(moving.moved == [5], "run \(index)")
        let staying = canAddDesktops()
        let report = try run(try grablessEnv(remembered: true, spaces: staying, desktop: 4).0)
        #expect(staying.created.isEmpty, "run \(index) added a desktop for the window it skipped")
        #expect(staying.moved.isEmpty, "run \(index)")
        // Why it stays: it cannot be grabbed, not that its desktop is missing.
        #expect(report.rows.contains { $0.status == .cannotGrab && $0.windows == [5] }, "run \(index)")
        #expect(!report.rows.contains { $0.status == .missingDesktop }, "run \(index)")
    }
}

@Test func anAppTheRestoreLaunchesIsSkippedToo() throws {
    // An app that is not running has no version to be remembered by, and after
    // a restart no app is. The second scan is the one made after the launches.
    let spaces = canAddDesktops()
    let (env, _) = try grablessEnv(remembered: true, spaces: spaces, desktop: 4, version: { $0.scans > 1 ? "1.0" : nil })
    _ = try commandRestore(name: "p", env: env, allDesktops: false)
    #expect(spaces.created.isEmpty)
    #expect(spaces.moved.isEmpty)
}
