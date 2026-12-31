import Testing
import Foundation
import ApplicationServices
@testable import PremoveSystem
@testable import PremoveKit

private let display = DisplayInfo(uuid: "AAA", widthPx: 1440, heightPx: 900,
                                  originX: 0, originY: 0, scale: 1, isMain: true)
private let fingerprint = DisplayFingerprint(displays: [display])

/// Returns a canned scan and no AX handles, so the executor's wiring can be
/// exercised without a window server. Every real AX handle is nil, which drives
/// the "no live handle" path — itself worth pinning, since that path is what
/// runs whenever a window disappears mid-restore.
private final class FakeScanner: WindowScanning {
    var scan: AXWindowSource.Scan
    private(set) var scanCount = 0
    /// When set, `element(for:)` hands back a REAL AXUIElement — this test
    /// process's own application element. It is a valid handle, so code paths
    /// past the "no live handle" guard actually execute; it simply owns no
    /// windows, so writes to it fail rather than disturbing anything.
    var provideHandle = false
    /// Observed at scan time, so a test can assert what had already happened
    /// when the scan ran.
    var launchedAtScanTime: [String] = []
    private let launcher: RecordingLauncher?

    init(_ scan: AXWindowSource.Scan, launcher: RecordingLauncher? = nil) {
        self.scan = scan
        self.launcher = launcher
    }

    func scan(fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan {
        scanCount += 1
        launchedAtScanTime = launcher?.launched ?? []
        return scan
    }

    func element(for windowID: UInt32) -> AXUIElement? {
        provideHandle ? AXUIElementCreateApplication(getpid()) : nil
    }
    /// The apps each quick look was told about, in order.
    private(set) var rescans: [Set<String>] = []
    func rescan(after previous: AXWindowSource.Scan, changedApps: Set<String>,
                fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan {
        rescans.append(changedApps)
        return try scan(fingerprint: fingerprint)
    }
}

private struct FixedTopology: DisplayTopologyProvider {
    func currentFingerprint() throws -> DisplayFingerprint { fingerprint }
}

private final class RecordingLauncher: AppLauncher, @unchecked Sendable {
    var running: Set<String>
    var failOn: Set<String> = []
    /// Seconds each launch takes, to measure whether launches overlap.
    var launchDelay: Double = 0
    private(set) var launched: [String] = []
    private(set) var hidden: [String] = []
    /// Launches now run in parallel, so the fake is called from several threads.
    private let lock = NSLock()
    init(running: Set<String> = []) { self.running = running }
    func runningBundleIDs() -> Set<String> { running }
    func launch(bundleID: String) throws {
        if launchDelay > 0 { usleep(useconds_t(launchDelay * 1_000_000)) }
        if failOn.contains(bundleID) { throw Failure() }
        lock.lock(); launched.append(bundleID); running.insert(bundleID); lock.unlock()
    }
    func hide(bundleID: String) throws {
        if failOn.contains(bundleID) { throw Failure() }
        hidden.append(bundleID)
    }
    func unhide(bundleID: String) throws {
        if failOn.contains(bundleID) { throw Failure() }
        unhidden.append(bundleID)
    }
    private(set) var unhidden: [String] = []
    private(set) var openedDocuments: [(URL, String)] = []
    func openDocument(_ url: URL, bundleID: String) throws {
        if failOn.contains(url.lastPathComponent) { throw Failure() }
        openedDocuments.append((url, bundleID))
    }
    /// Apps that have no New Window item.
    var noNewWindow: Set<String> = []
    private(set) var newWindows: [(String, String?)] = []
    private(set) var newWindowTitles: [String?] = []
    func openNewWindow(bundleID: String, folder: String?, title: String?) throws {
        if noNewWindow.contains(bundleID) { throw NewWindowUnavailable(appName: bundleID) }
        if failOn.contains(bundleID) { throw Failure() }
        newWindows.append((bundleID, folder))
        newWindowTitles.append(title)
    }
    struct Failure: Error {}
}

private func emptyScan(skipped: [AXWindowSource.SkippedWindow] = [],
                       limitations: [String] = []) -> AXWindowSource.Scan {
    AXWindowSource.Scan(fingerprint: fingerprint, windows: [], skipped: skipped, limitations: limitations)
}

private func executor(_ scanner: FakeScanner, _ launcher: RecordingLauncher) -> RestoreExecutor {
    RestoreExecutor(source: scanner, launcher: launcher, spaces: UnavailableSpacesProvider(),
                    topology: FixedTopology(), tolerance: 2)
}

@Test func aSuccessfulLaunchIsReportedAsLaunched() throws {
    let launcher = RecordingLauncher()
    let report = try executor(FakeScanner(emptyScan()), launcher)
        .run(launches: [.launch(bundleID: "com.a")]) { _ in [] }
    #expect(launcher.launched == ["com.a"])
    #expect(report.rows.contains(ReportRow(status: .launched, detail: "com.a")))
    #expect(report.failed.isEmpty)
}

@Test func aFailedLaunchIsReportedAsFailedNotSwallowed() throws {
    let launcher = RecordingLauncher()
    launcher.failOn = ["com.a"]
    let report = try executor(FakeScanner(emptyScan()), launcher)
        .run(launches: [.launch(bundleID: "com.a")]) { _ in [] }
    #expect(launcher.launched.isEmpty)
    #expect(report.failed.count == 1)
    #expect(report.failed[0].detail.contains("com.a"))
}

@Test func skippedWindowsAreUnreadableAndDoNotCountAsFailures() throws {
    // The exit code must mean "what I was asked to do failed", not "something
    // went wrong somewhere". A window an unrelated app would not hand over is
    // not a restore failure.
    let skipped = AXWindowSource.SkippedWindow(appName: "Unrelated", bundleID: "com.unrelated",
                                               reason: .axListedFewerThanCGWindowList,
                                               detail: "1 could not be read")
    let report = try executor(FakeScanner(emptyScan(skipped: [skipped])), RecordingLauncher())
        .run(launches: []) { _ in [] }
    #expect(report.failed.isEmpty)
    #expect(report.rows.contains { $0.status == .unreadable })
    // And it must still be visible in the output, not merely uncounted.
    #expect(report.rendered().contains("Unrelated"))
}

@Test func scanLimitationsAreReportedAsLimitationsNotOutcomes() throws {
    let report = try executor(FakeScanner(emptyScan(limitations: ["desktops are unreadable"])),
                              RecordingLauncher()).run(launches: []) { _ in [] }
    #expect(report.rows.contains(ReportRow(status: .limitation, detail: "desktops are unreadable")))
}

@Test func aWindowWithNoLiveHandleIsReportedFailedRatherThanIgnored() throws {
    // The fake returns no handles, standing in for a window that vanished
    // between the scan and the write.
    let report = try executor(FakeScanner(emptyScan()), RecordingLauncher())
        .run(launches: []) { _ in
            [.setFrame(windowID: 7, displayUUID: "AAA",
                       frameInDisplay: Rect(x: 0, y: 0, width: 10, height: 10)),
             .unminimize(windowID: 7)]
        }
    #expect(report.failed.count == 2)
    #expect(report.failed.allSatisfy { $0.detail.contains("no live handle") })
}

@Test func aSetFrameForAVanishedDisplayIsReportedFailed() throws {
    // The handle guard runs BEFORE the display lookup, so with a nil handle this
    // test could never reach the branch it is named for. A real handle is supplied
    // so the display lookup is the thing that fails.
    let scanner = FakeScanner(emptyScan())
    scanner.provideHandle = true
    let report = try executor(scanner, RecordingLauncher())
        .run(launches: []) { _ in
            [.setFrame(windowID: 7, displayUUID: "GONE",
                       frameInDisplay: Rect(x: 0, y: 0, width: 10, height: 10))]
        }
    #expect(report.failed.count == 1)
    #expect(report.failed[0].detail.contains("display GONE"))
    #expect(!report.rows.contains { $0.status == .placed })
}

@Test func aSetFrameOnAHandleThatOwnsNoWindowIsNeverReportedPlaced() throws {
    // A real handle, a real display — but the element owns no window, so the
    // write cannot take. The executor must not claim success it did not observe.
    let scanner = FakeScanner(emptyScan())
    scanner.provideHandle = true
    let report = try executor(scanner, RecordingLauncher())
        .run(launches: []) { _ in
            [.setFrame(windowID: 7, displayUUID: "AAA",
                       frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600))]
        }
    #expect(!report.rows.contains { $0.status == .placed })
    #expect(report.rows.contains { $0.status == .failed || $0.status == .approximate })
}

@Test func aRefusedUnminimizeIsReportedFailedNotPlaced() throws {
    let scanner = FakeScanner(emptyScan())
    scanner.provideHandle = true
    let report = try executor(scanner, RecordingLauncher())
        .run(launches: []) { _ in [.unminimize(windowID: 7)] }
    #expect(!report.rows.contains { $0.status == .placed })
    #expect(report.failed.count == 1)
}

@Test func hideIsPerformedAndReportedAndNothingIsEverQuit() throws {
    let launcher = RecordingLauncher()
    let report = try executor(FakeScanner(emptyScan()), launcher)
        .run(launches: []) { _ in [.hideApp(bundleID: "com.stray")] }
    #expect(launcher.hidden == ["com.stray"])
    #expect(report.rows.contains(ReportRow(status: .hidden, detail: "com.stray")))
}

@Test func theWorldIsRescannedAfterLaunchesSoPlacementSeesWhatExists() throws {
    // Planning placement against the pre-launch world would place windows that
    // do not exist yet.
    //
    // Asserting `scanCount == 1` inside the closure proved nothing: run() scans
    // exactly once unconditionally, so that holds however the calls are ordered.
    // The fake records what the launcher had already done AT SCAN TIME, which is
    // what actually pins the ordering.
    let launcher = RecordingLauncher()
    let scanner = FakeScanner(emptyScan(), launcher: launcher)
    _ = try executor(scanner, launcher).run(launches: [.launch(bundleID: "com.a")]) { _ in [] }
    #expect(scanner.scanCount == 1)
    #expect(scanner.launchedAtScanTime == ["com.a"],
            "the scan ran before the launch, so placement would be planned against a stale world")
}

@Test func aMoveToSpaceIsReportedFailedWhileSpacesCannotMove() throws {
    // Unreachable while the planner emits no space work, but a silent return
    // here would be a lost instruction if it ever is reached.
    let report = try executor(FakeScanner(emptyScan()), RecordingLauncher())
        .run(launches: []) { _ in [.moveToSpace(windowID: 7, displayUUID: "AAA", ordinal: 2)] }
    #expect(report.failed.count == 1)
    #expect(report.failed[0].detail.contains("desktop 2"))
}

@Test func awaitFailureDistinguishesNeverStartedFromStartedWithoutAWindow() throws {
    // A bundle ID that cannot be running, so the "did not start" branch is the
    // one taken. The other branch is exercised in reality rather than here —
    // Preview and Font Book both launched and showed no AX window within 15s —
    // and the point of the split is that the two messages send the user to
    // different places.
    let report = try RestoreExecutor(source: FakeScanner(emptyScan()), launcher: RecordingLauncher(),
                                     spaces: UnavailableSpacesProvider(), topology: FixedTopology(),
                                     tolerance: 2)
        .run(launches: [.awaitWindows(bundleID: "com.example.definitely.not.installed", timeout: 0.2)]) { _ in [] }
    #expect(report.failed.count == 1)
    #expect(report.failed[0].detail.contains("did not start"))
    #expect(!report.failed[0].detail.contains("showed no window"))
}


// MARK: - Launching several apps at once
//
// Launches and window waits one after another would make a restore after a
// restart pay the sum of every app's start-up. These pin that they overlap.

private func timedExecutor(_ launcher: RecordingLauncher, ready: @escaping @Sendable (String) -> Bool,
                           running: @escaping @Sendable (String) -> Bool = { _ in true }) -> RestoreExecutor {
    RestoreExecutor(source: FakeScanner(emptyScan()), launcher: launcher, spaces: UnavailableSpacesProvider(),
                    topology: FixedTopology(), tolerance: 2,
                    windowReady: ready, isRunning: running, pollInterval: 20_000)
}

private func plan(_ ids: [String], timeout: Double) -> [RestoreAction] {
    ids.flatMap { [RestoreAction.launch(bundleID: $0), .awaitWindows(bundleID: $0, timeout: timeout)] }
}

@Test func fourAppsLaunchAndAreAwaitedTogetherNotOneAfterAnother() throws {
    // Each launch takes 0.3s, and every app shows its window 0.6s after the
    // restore began. One after another that is >= 1.2s of launching alone;
    // together it is about 0.6s.
    let launcher = RecordingLauncher()
    launcher.launchDelay = 0.3
    let start = Date()
    let report = try timedExecutor(launcher, ready: { _ in Date().timeIntervalSince(start) >= 0.6 })
        .run(launches: plan(["com.a", "com.b", "com.c", "com.d"], timeout: 5)) { _ in [] }
    let took = Date().timeIntervalSince(start)
    #expect(report.failed.isEmpty)
    #expect(Set(launcher.launched) == ["com.a", "com.b", "com.c", "com.d"])
    #expect(took < 1.0, "took \(took)s: launches or waits ran one after another")
}

@Test func anAppWithNoWindowCostsOnlyItsOwnTimeoutNotTheOthersToo() throws {
    // Three apps never show a window, each with a 0.5s timeout. Waited one
    // after another that is 1.5s; waited together, 0.5s.
    let start = Date()
    let report = try timedExecutor(RecordingLauncher(), ready: { $0 == "com.fast" })
        .run(launches: plan(["com.x", "com.y", "com.fast", "com.z"], timeout: 0.5)) { _ in [] }
    let took = Date().timeIntervalSince(start)
    #expect(took < 1.0, "took \(took)s: each silent app's timeout was paid in turn")
    #expect(report.failed.map(\.detail).map { $0.components(separatedBy: " ").first! } == ["com.x", "com.y", "com.z"],
            "failures must come out in plan order")
    #expect(report.failed.allSatisfy { $0.detail.contains("showed no window") })
}

@Test func reportRowsFollowThePlanWhateverOrderLaunchesFinishIn() throws {
    let launcher = RecordingLauncher()
    launcher.failOn = ["com.a"]
    let report = try timedExecutor(launcher, ready: { _ in true })
        .run(launches: plan(["com.a", "com.b", "com.c"], timeout: 1)) { _ in [] }
    let rows = report.rows.filter { $0.status == .launched || $0.status == .failed }
    #expect(rows.map(\.detail) == ["com.a — Failure()", "com.b", "com.c"])
    // A launch that failed is not waited for, so it fails once, not twice.
    #expect(report.failed.count == 1)
}

// MARK: - Opening a missing second window

private func missingWindow(_ bundle: String, _ title: String, folder: String? = nil) -> WindowRecord {
    var r = WindowRecord(bundleID: bundle, appName: bundle, title: title, indexInApp: 1, displayUUID: "AAA",
                         frameInDisplay: Rect(x: 0, y: 0, width: 800, height: 600), spaceOrdinalOnDisplay: 1,
                         isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    r.documentURL = folder
    return r
}

@Test func missingWindowsAreOpenedThenTheWorldIsScannedOnceBeforePlacing() throws {
    let launcher = RecordingLauncher()
    let scanner = FakeScanner(emptyScan())
    let report = try executor(scanner, launcher).run(
        launches: [.launch(bundleID: "com.x")],
        windowsToOpen: { _, _ in [missingWindow("com.apple.finder", "output", folder: "file:///Users/me/output/"),
                                  missingWindow("com.apple.Terminal", "zsh")] }) { _ in [] }
    #expect(launcher.newWindows.map(\.0) == ["com.apple.finder", "com.apple.Terminal"])
    #expect(launcher.newWindows.first?.1 == "file:///Users/me/output/", "Finder must get the recorded folder")
    // The title goes along: an app with no New Window reopens from Open
    // Recent by it (Obsidian's vault).
    #expect(launcher.newWindowTitles == ["output", "zsh"])
    #expect(report.rows.filter { $0.status == .launched }.count == 3)
    // One scan after the launches, one after the new windows: not one per window.
    #expect(scanner.scanCount == 2)
}

@Test func anAppWithoutNewWindowGetsOneNoteNotAFailurePerWindow() throws {
    let launcher = RecordingLauncher()
    launcher.noNewWindow = ["com.apple.Notes"]
    let scanner = FakeScanner(emptyScan())
    let report = try executor(scanner, launcher).run(
        launches: [], initialScan: emptyScan(),
        windowsToOpen: { _, _ in [missingWindow("com.apple.Notes", "a"), missingWindow("com.apple.Notes", "b")] }) { _ in [] }
    #expect(report.failed.isEmpty)
    #expect(report.rows.filter { $0.status == .note }.count == 1)
    #expect(scanner.scanCount == 0, "nothing opened, so no rescan")
}

// MARK: - Hiding and unhiding
//
// Measured: NSRunningApplication.hide() and unhide() BOTH return false while doing
// exactly what they were asked — isHidden flips either way. Reading that Bool as
// a refusal would report a failure, and a nonzero exit, for work the system had
// carried out.

@Test func anUnhideThatTheSystemCarriedOutIsNotReportedAsARefusal() throws {
    let launcher = RecordingLauncher(running: ["com.a"])
    let scanner = FakeScanner(emptyScan())
    let report = try executor(scanner, launcher).run(launches: []) { _ in
        [.unhideApp(bundleID: "com.a")]
    }
    #expect(launcher.unhidden == ["com.a"])
    #expect(report.rows.contains { $0.status == RowStatus.placed })
    #expect(!report.rows.contains { $0.status == RowStatus.failed })
}

@Test func anUnhideThatLeftTheAppHiddenIsStillReportedFailed() throws {
    // The other direction: now that the Bool is ignored, a genuine failure has
    // to survive. The launcher throws only when the app is still hidden after
    // everything it can try.
    let launcher = RecordingLauncher(running: ["com.a"])
    launcher.failOn = ["com.a"]
    let scanner = FakeScanner(emptyScan())
    let report = try executor(scanner, launcher).run(launches: []) { _ in
        [.unhideApp(bundleID: "com.a")]
    }
    #expect(report.rows.contains { $0.status == RowStatus.failed })
}

@Test func aHideThatFailedIsReportedRatherThanAssumedDone() throws {
    // hide() has the same lying Bool. A hide that did nothing must not be
    // reported as done.
    let launcher = RecordingLauncher(running: ["com.a"])
    launcher.failOn = ["com.a"]
    let scanner = FakeScanner(emptyScan())
    let report = try executor(scanner, launcher).run(launches: []) { _ in
        [.hideApp(bundleID: "com.a")]
    }
    #expect(report.rows.contains { $0.status == RowStatus.failed })
    #expect(!report.rows.contains { $0.status == RowStatus.hidden })
}

// MARK: - Esc

private struct EscPressedSpaces: SpacesProvider {
    var isAvailable: Bool { false }
    var canReadSpaces: Bool { false }
    func userSpaceOrdinals() -> [String: [UInt64]] { [:] }
    func spaceOrdinal(forWindow id: UInt32, displayUUID: String) -> Int? { nil }
    func windowsOnVisibleSpaces(among ids: [UInt32]) -> Set<UInt32>? { nil }
    func move(windowID: UInt32, toOrdinal ordinal: Int, onDisplay displayUUID: String) throws {}
    var cancelRequested: Bool { true }
}

@Test func escStopsTheRemainingStepsAndSaysUndoCanPutBackTheRest() throws {
    let launcher = RecordingLauncher(running: ["com.a"])
    let report = try RestoreExecutor(source: FakeScanner(emptyScan()), launcher: launcher,
                                     spaces: EscPressedSpaces(), topology: FixedTopology(), tolerance: 2)
        .run(launches: []) { _ in [.hideApp(bundleID: "com.a"), .note(message: "x")] }
    #expect(launcher.hidden.isEmpty)
    #expect(report.rendered().contains("Stopped: you pressed Esc. 2 remaining step(s)"))
}


// MARK: - Reopening closed windows

private func closedRecord(_ file: String) -> WindowRecord {
    var r = WindowRecord(bundleID: "com.apple.TextEdit", appName: "TextEdit", title: "notes", indexInApp: 0,
                         displayUUID: "AAA", frameInDisplay: Rect(x: 0, y: 0, width: 400, height: 300),
                         spaceOrdinalOnDisplay: nil, isMinimized: false, isFullScreen: false,
                         isHidden: false, isOnAllSpaces: false)
    r.documentURL = file
    return r
}

@Test func aClosedWindowsFileIsOpenedAndTheWorldScannedAgainBeforePlacing() throws {
    let launcher = RecordingLauncher()
    let scanner = FakeScanner(emptyScan())
    let report = try RestoreExecutor(source: scanner, launcher: launcher, spaces: UnavailableSpacesProvider(),
                                     topology: FixedTopology(), tolerance: 2)
        .run(launches: [], documentsToOpen: { _ in [closedRecord("file:///Users/me/notes.txt")] }) { _ in [] }
    #expect(launcher.openedDocuments.map { $0.0.path } == ["/Users/me/notes.txt"])
    #expect(launcher.openedDocuments.map(\.1) == ["com.apple.TextEdit"])
    #expect(report.rows.contains { $0.detail == "reopened notes.txt in TextEdit" })
    #expect(scanner.scanCount == 2)
}

@Test func aFileThatCannotBeReopenedIsReportedAndPlacementGoesOn() throws {
    let launcher = RecordingLauncher()
    launcher.failOn = ["gone.txt"]
    let scanner = FakeScanner(emptyScan())
    let report = try RestoreExecutor(source: scanner, launcher: launcher, spaces: UnavailableSpacesProvider(),
                                     topology: FixedTopology(), tolerance: 2)
        .run(launches: [], documentsToOpen: { _ in [closedRecord("file:///Users/me/gone.txt")] }) { _ in [] }
    #expect(report.failed.contains { $0.detail.hasPrefix("reopen gone.txt in TextEdit") })
    #expect(scanner.scanCount == 1)   // nothing opened, nothing new to see
}


@Test func afterLaunchesTheScannerIsAskedForAQuickLookNamingTheLaunchedApps() throws {
    let launcher = RecordingLauncher()
    let scanner = FakeScanner(emptyScan())
    _ = try executor(scanner, launcher).run(
        launches: [.launch(bundleID: "com.a"), .awaitWindows(bundleID: "com.a", timeout: 0.01)],
        initialScan: emptyScan(),
        windowsToOpen: { _, _ in [missingWindow("com.apple.Terminal", "zsh")] }) { _ in [] }
    #expect(scanner.rescans == [["com.a"], ["com.apple.Terminal"]])
}


@Test func anAppThatHidWindowsFromAccessibilityGetsNoDuplicateWindows() throws {
    // Terminal has listed 0 of its 6 windows in one scan. All six look missing
    // then; opening them again would make six duplicates.
    let launcher = RecordingLauncher()
    let skip = AXWindowSource.SkippedWindow(appName: "Terminal", bundleID: "com.apple.Terminal",
                                            reason: .axListedFewerThanCGWindowList, detail: "0 of 6")
    let scan = emptyScan(skipped: [skip])
    let report = try executor(FakeScanner(scan), launcher).run(
        launches: [], initialScan: scan,
        documentsToOpen: { _ in [missingWindow("com.apple.Terminal", "a", folder: "file:///Users/me/")] },
        windowsToOpen: { _, _ in [missingWindow("com.apple.Terminal", "b"), missingWindow("com.apple.finder", "c")] }) { _ in [] }
    #expect(launcher.openedDocuments.isEmpty)
    #expect(launcher.newWindows.map(\.0) == ["com.apple.finder"], "a readable app is still reopened")
    #expect(report.rows.filter { $0.detail.contains("did not show all its windows") }.count == 1)
}

@Test func chromeHidingWindowsFromAccessibilityGetsNoDuplicateProfileWindow() throws {
    let skip = AXWindowSource.SkippedWindow(appName: "Google Chrome", bundleID: "com.google.Chrome",
                                            reason: .axListedFewerThanCGWindowList, detail: "0 of 4")
    let scan = emptyScan(skipped: [skip])
    let report = try executor(FakeScanner(scan), RecordingLauncher()).run(
        launches: [], initialScan: scan, profilesToOpen: { _ in ["Alex"] }) { _ in [] }
    // The fake launcher cannot open profiles: any attempt is a failed row.
    #expect(!report.rows.contains { $0.detail.contains("Chrome profile") })
    #expect(report.rows.contains { $0.detail.contains("Google Chrome did not show all its windows") })
}


// MARK: - Walking only when the first look was not enough

/// The world a restore sees when its first look read only the desktop on
/// screen over Accessibility: `scan` is the walk, counted; a quick look keeps
/// the previous reading.
private final class QuickWorldScanner: WindowScanning {
    let walked: AXWindowSource.Scan
    private(set) var walks = 0
    private(set) var rescans = 0
    init(walked: AXWindowSource.Scan) { self.walked = walked }
    func scan(fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan { walks += 1; return walked }
    func element(for windowID: UInt32) -> AXUIElement? { nil }
    func rescan(after previous: AXWindowSource.Scan, changedApps: Set<String>,
                fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan {
        rescans += 1
        return previous
    }
}

private func liveWindow(_ id: UInt32, _ bundle: String, ordinal: Int, x: Double = 0) -> LiveWindow {
    LiveWindow(id: id, bundleID: bundle, appName: bundle, title: "w\(id)", indexInApp: 0, displayUUID: "AAA",
               frameInDisplay: Rect(x: x, y: 0, width: 800, height: 600), spaceOrdinalOnDisplay: ordinal,
               isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
}

private func quickLook(_ windows: [LiveWindow], windowListOnly: Set<UInt32>) -> AXWindowSource.Scan {
    var scan = AXWindowSource.Scan(fingerprint: fingerprint, windows: windows, skipped: [], limitations: [])
    scan.otherDesktopsFromWindowList = true
    scan.windowListOnly = windowListOnly
    return scan
}

private func walk(_ windows: [LiveWindow]) -> AXWindowSource.Scan {
    AXWindowSource.Scan(fingerprint: fingerprint, windows: windows, skipped: [], limitations: [])
}

private func quickExecutor(_ scanner: QuickWorldScanner, _ launcher: RecordingLauncher,
                           offScreen: @escaping (Set<String>) -> Set<UInt32> = { _ in [] }) -> RestoreExecutor {
    RestoreExecutor(source: scanner, launcher: launcher, spaces: UnavailableSpacesProvider(),
                    topology: FixedTopology(), tolerance: 2, windowsOffScreen: offScreen)
}

/// Sets the frame of window 7 wherever it is found.
private func frameWindow7(_ live: [LiveWindow]) -> [RestoreAction] {
    live.filter { $0.id == 7 }.map {
        .setFrame(windowID: $0.id, displayUUID: "AAA", frameInDisplay: Rect(x: 50, y: 50, width: 800, height: 600))
    }
}

@Test func aWindowOnlyTheWindowListSawIsActedOnAfterAWalk() throws {
    // Window 7 is on desktop 3; the first look has no handle for it, so the
    // frame write would fail with "no live handle". Walk, then plan again.
    let scanner = QuickWorldScanner(walked: walk([liveWindow(7, "com.a", ordinal: 3, x: 9)]))
    var planned: [[LiveWindow]] = []
    _ = try quickExecutor(scanner, RecordingLauncher()).run(
        launches: [], initialScan: quickLook([liveWindow(7, "com.a", ordinal: 3)], windowListOnly: [7])) { live in
        planned.append(live)
        return frameWindow7(live)
    }
    #expect(scanner.walks == 1)
    #expect(planned.last?.first?.frameInDisplay.x == 9, "the plan that runs is made against the walk")
}

@Test func actingOnlyOnWindowsReadOnScreenNeedsNoWalk() throws {
    // Window 7 is on the desktop on screen; window 8 is elsewhere and
    // already in place, so nothing needs its handle.
    let scanner = QuickWorldScanner(walked: walk([]))
    _ = try quickExecutor(scanner, RecordingLauncher()).run(
        launches: [], initialScan: quickLook([liveWindow(7, "com.a", ordinal: 2),
                                              liveWindow(8, "com.a", ordinal: 3)], windowListOnly: [8]),
        replanPlacement: frameWindow7)
    #expect(scanner.walks == 0)
}

/// cmux's second window is missing from the first look, but the window server
/// shows a cmux window (42) on another desktop that the window list left out:
/// a 64x64 widget, say. Opening a New Window now could make a duplicate.
@Test func beforeOpeningAWindowAWindowTheFirstLookLeftOutMakesItWalk() throws {
    let launcher = RecordingLauncher(running: ["com.cmux"])
    let scanner = QuickWorldScanner(walked: walk([liveWindow(42, "com.cmux", ordinal: 3)]))
    _ = try quickExecutor(scanner, launcher, offScreen: { _ in [42] }).run(
        launches: [], initialScan: quickLook([], windowListOnly: []),
        windowsToOpen: { live, _ in live.contains { $0.bundleID == "com.cmux" } ? [] : [missingWindow("com.cmux", "w")] }
    ) { _ in [] }
    #expect(scanner.walks == 1)
    #expect(launcher.newWindows.isEmpty, "the walk found the window, so none is opened")
}

@Test func whenTheFirstLookSawEveryWindowOfTheAppItOpensWithoutWalking() throws {
    let launcher = RecordingLauncher(running: ["com.cmux"])
    let scanner = QuickWorldScanner(walked: walk([]))
    _ = try quickExecutor(scanner, launcher, offScreen: { _ in [5] }).run(
        launches: [], initialScan: quickLook([liveWindow(5, "com.cmux", ordinal: 3)], windowListOnly: [5]),
        windowsToOpen: { _, _ in [missingWindow("com.cmux", "second")] }) { _ in [] }
    #expect(scanner.walks == 0)
    #expect(launcher.newWindows.map(\.0) == ["com.cmux"])
}

@Test func aScanThatWalkedNeverAsksTheWindowListBeforeOpening() throws {
    // A walk already read every desktop; the window-list check is only for a
    // first look that skipped it.
    let launcher = RecordingLauncher(running: ["com.cmux"])
    let scanner = QuickWorldScanner(walked: walk([]))
    var asked = false
    _ = try quickExecutor(scanner, launcher, offScreen: { _ in asked = true; return [42] }).run(
        launches: [], initialScan: walk([]),
        windowsToOpen: { _, _ in [missingWindow("com.cmux", "second")] }) { _ in [] }
    #expect(!asked)
    #expect(scanner.walks == 0)
    #expect(launcher.newWindows.map(\.0) == ["com.cmux"])
}

@Test func anAppThatDidNotShowAllItsWindowsIsNoReasonToWalkBeforeOpening() throws {
    // Nothing is opened for it anyway, and a walk finds nothing more (24.7s for
    // a Fusion window with no window id).
    let launcher = RecordingLauncher(running: ["com.fusion"])
    let scanner = QuickWorldScanner(walked: walk([]))
    var first = quickLook([], windowListOnly: [])
    first.skipped = [AXWindowSource.SkippedWindow(appName: "Fusion", bundleID: "com.fusion",
                                                  reason: .axListedFewerThanCGWindowList, detail: "d")]
    _ = try quickExecutor(scanner, launcher, offScreen: { _ in [78] }).run(
        launches: [], initialScan: first,
        windowsToOpen: { _, _ in [missingWindow("com.fusion", "bracket")] }) { _ in [] }
    #expect(scanner.walks == 0)
    #expect(launcher.newWindows.isEmpty, "and nothing is opened for it")
}

@Test func eachAppsLaunchRowsStandTogetherInPlanOrder() throws {
    // Not every launch first and then every wait failure: an app's "showed no
    // window" would sit far from its "launched".
    let launcher = RecordingLauncher()
    let report = try timedExecutor(launcher, ready: { $0 != "com.a" })
        .run(launches: plan(["com.a", "com.b"], timeout: 0.2)) { _ in [] }
    let rows = report.rows.filter { $0.status == .launched || $0.status == .failed }.map(\.detail)
    #expect(rows.count == 3)
    #expect(rows.first == "com.a")
    #expect(rows.dropFirst().first?.hasPrefix("com.a — ") == true, "com.a's wait failure right after its launch: \(rows)")
    #expect(rows.last == "com.b")
}

// MARK: - Remembering apps that cannot be grabbed

private struct FailingMoveSpaces: SpacesProvider {
    let error: DesktopMoveError
    var isAvailable: Bool { true }
    var canReadSpaces: Bool { false }
    func userSpaceOrdinals() -> [String: [UInt64]] { [:] }
    func spaceOrdinal(forWindow id: UInt32, displayUUID: String) -> Int? { nil }
    func windowsOnVisibleSpaces(among ids: [UInt32]) -> Set<UInt32>? { nil }
    func move(windowID: UInt32, toOrdinal ordinal: Int, onDisplay displayUUID: String) throws { throw error }
}

private func learned(from error: DesktopMoveError) throws -> (apps: [String], report: RestoreReport) {
    let window = LiveWindow(id: 5, bundleID: "com.cmux", appName: "cmux", title: "t", indexInApp: 0,
                            displayUUID: "AAA", frameInDisplay: Rect(x: 0, y: 0, width: 600, height: 400),
                            spaceOrdinalOnDisplay: 2, isMinimized: false, isFullScreen: false,
                            isHidden: false, isOnAllSpaces: false)
    let scan = AXWindowSource.Scan(fingerprint: fingerprint, windows: [window], skipped: [], limitations: [])
    var apps: [String] = []
    let report = try RestoreExecutor(source: FakeScanner(scan), launcher: RecordingLauncher(),
                                     spaces: FailingMoveSpaces(error: error), topology: FixedTopology(), tolerance: 2,
                                     learnedUngrabbable: { apps.append($0) })
        .run(launches: []) { _ in [.moveToSpace(windowID: 5, displayUUID: "AAA", ordinal: 1)] }
    return (apps, report)
}

@Test func aMoveWhereEveryPressMissedReportsTheAppAndStillFails() throws {
    let (apps, report) = try learned(from: DesktopMoveError("no part of its title bar would drag it", everyPressMissed: true))
    #expect(apps == ["com.cmux"])
    #expect(report.rows.contains { $0.status == RowStatus.failed && $0.detail.contains("window 5") })
}

// MARK: - Moving an app as a whole when a drag cannot

private final class WholeAppSpaces: SpacesProvider, @unchecked Sendable {
    var dragged: [UInt32] = []
    var whole: [UInt32] = []
    var planned: Set<UInt32> = []
    var sentTo: Int?
    /// What each drag throws; nil: it works.
    var dragError: DesktopMoveError?
    var wholeError: DesktopMoveError?
    var isAvailable: Bool { true }
    var canReadSpaces: Bool { false }
    func userSpaceOrdinals() -> [String: [UInt64]] { [:] }
    func spaceOrdinal(forWindow id: UInt32, displayUUID: String) -> Int? { nil }
    func windowsOnVisibleSpaces(among ids: [UInt32]) -> Set<UInt32>? { nil }
    func move(windowID: UInt32, toOrdinal ordinal: Int, onDisplay displayUUID: String) throws {
        dragged.append(windowID)
        if let dragError { throw dragError }
    }
    func moveWholeApp(owning windowID: UInt32, planned: Set<UInt32>, toOrdinal ordinal: Int,
                      onDisplay displayUUID: String) throws {
        whole.append(windowID)
        self.planned = planned
        sentTo = ordinal
        if let wholeError { throw wholeError }
    }
}

private func window(_ id: UInt32, _ app: String, on desktop: Int? = 1) -> LiveWindow {
    LiveWindow(id: id, bundleID: app, appName: app, title: "t", indexInApp: 0, displayUUID: "AAA",
               frameInDisplay: Rect(x: 0, y: 0, width: 600, height: 400), spaceOrdinalOnDisplay: desktop,
               isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
}

/// Runs `moves` (window: desktop) over `windows`; returns the apps learned.
private func run(_ spaces: WholeAppSpaces, _ windows: [LiveWindow], _ moves: [(UInt32, Int)],
                 refused: Set<String> = []) throws -> (learned: [String], report: RestoreReport) {
    let scan = AXWindowSource.Scan(fingerprint: fingerprint, windows: windows, skipped: [], limitations: [])
    var learned: [String] = []
    let report = try RestoreExecutor(source: FakeScanner(scan), launcher: RecordingLauncher(), spaces: spaces,
                                     topology: FixedTopology(), tolerance: 2,
                                     learnedUngrabbable: { learned.append($0) }, cannotDrag: refused.contains)
        .run(launches: []) { _ in moves.map { .moveToSpace(windowID: $0.0, displayUUID: "AAA", ordinal: $0.1) } }
    return (learned, report)
}

private let missed = DesktopMoveError("no part of its title bar would drag it", everyPressMissed: true)
private let nowhere = DesktopMoveError("no part of its title bar would drag it", cannotBeDragged: true)

@Test func aWindowThatCannotBeDraggedGoesWithItsWholeApp() throws {
    for (error, learns) in [(missed, true), (nowhere, false)] {
        let spaces = WholeAppSpaces()
        spaces.dragError = error
        let (learned, report) = try run(spaces, [window(5, "com.cmux"), window(6, "com.cmux", on: 3),
                                                 window(8, "com.cmux", on: nil), window(9, "com.other")], [(5, 3)])
        #expect(spaces.dragged == [5])
        #expect(spaces.whole == [5])
        #expect(spaces.planned == [5], "window 6 is there already, 8 is hidden, 9 is another app's")
        #expect(spaces.sentTo == 3)
        #expect(report.rows.map(\.status) == [.placed])
        #expect(report.rows.first?.windows == [5])
        #expect(learned == (learns ? ["com.cmux"] : []))
    }
}

@Test func anAppWithWindowsForSeveralDesktopsIsNotMovedAsAWhole() throws {
    let spaces = WholeAppSpaces()
    spaces.dragError = missed
    let (learned, report) = try run(spaces, [window(5, "com.chrome"), window(6, "com.chrome"), window(7, "com.chrome")],
                                    [(5, 4), (6, 5)])
    #expect(spaces.whole.isEmpty)
    #expect(report.rows.map(\.status) == [.failed, .failed])
    #expect(learned == ["com.chrome"])
    // Its second window is not pressed as well: the first press said it.
    #expect(spaces.dragged == [5])
    #expect(report.rows.last?.detail.contains("logging out or restarting") == true)
}

@Test func anAppKnownToBeRefusedIsMovedWithoutAPress() throws {
    let spaces = WholeAppSpaces()
    let (learned, report) = try run(spaces, [window(5, "com.cmux"), window(6, "com.cmux"), window(9, "com.other")],
                                    [(5, 3), (6, 3), (9, 2)], refused: ["com.cmux"])
    #expect(spaces.dragged == [9])
    #expect(spaces.whole == [5, 6])
    #expect(spaces.planned == [5, 6])
    #expect(report.rows.map(\.status) == [.placed, .placed, .placed])
    #expect(learned.isEmpty, "nothing new was found out")
}

@Test func aWholeAppThatDoesNotMoveIsReportedWithTheDragsReason() throws {
    let spaces = WholeAppSpaces()
    spaces.dragError = missed
    spaces.wholeError = DesktopMoveError("macOS did not move its app to that desktop")
    let report = try run(spaces, [window(5, "com.cmux")], [(5, 3)]).report
    #expect(report.rows.map(\.status) == [.failed])
    #expect(report.rows.first?.detail.contains("no part of its title bar would drag it") == true)
    // Known before: no news, so the corner note fades (`ResultNote.outcome`).
    let again = try run(spaces, [window(5, "com.cmux"), window(9, "com.other")], [(5, 3), (9, 3)], refused: ["com.cmux"]).report
    #expect(again.rows.map(\.status) == [.cannotGrab, .failed], "9 is another app, and its failure is news")
    #expect(again.rows.first?.windows == [5])
    #expect(again.rows.first?.detail.contains("logging out or restarting") == true)
}

@Test func aMoveThatFailedForAnotherReasonDoesNotMoveTheWholeApp() throws {
    // Esc, a banner in the way, a torn-off tab: those have to be seen.
    for error in [DesktopMoveError.cancelled, DesktopMoveError("its title bar is covered by a banner")] {
        let spaces = WholeAppSpaces()
        spaces.dragError = error
        let report = try run(spaces, [window(5, "com.cmux")], [(5, 3)]).report
        #expect(spaces.whole.isEmpty)
        #expect(report.rows.map(\.status) == [.failed])
    }
}

@Test func aWindowThatDragsIsNeverMovedWithItsApp() throws {
    let spaces = WholeAppSpaces()
    let report = try run(spaces, [window(5, "com.cmux")], [(5, 3)]).report
    #expect(spaces.dragged == [5])
    #expect(spaces.whole.isEmpty)
    #expect(report.rows.map(\.status) == [.placed])
}

@Test func anyOtherMoveFailureReportsNoApp() throws {
    let (apps, _) = try learned(from: DesktopMoveError("its title bar is covered by a banner"))
    #expect(apps.isEmpty)
}

// Not "Placed 12 windows" for 6. Every row about a window
// names it, so the headline can count windows instead of steps.
@Test func everyRowAboutAWindowNamesIt() throws {
    let gone = DesktopMoveError("x")
    let report = try RestoreExecutor(source: FakeScanner(emptyScan()), launcher: RecordingLauncher(),
                                     spaces: FailingMoveSpaces(error: gone), topology: FixedTopology(), tolerance: 2)
        .run(launches: []) { _ in
            [.moveToSpace(windowID: 5, displayUUID: "AAA", ordinal: 1), .unminimize(windowID: 6),
             .setFrame(windowID: 7, displayUUID: "AAA", frameInDisplay: Rect(x: 0, y: 0, width: 9, height: 9)),
             .missingDesktop(message: "gone", windowID: 8), .cannotGrab(message: "cmux", windowIDs: [9, 10]),
             .wrongDesktop(message: "wrong", windowID: 11), .notFound(message: "none")]
        }
    #expect(report.rows.map(\.status) == [.failed, .failed, .failed, .missingDesktop, .cannotGrab, .wrongDesktop, .notFound])
    #expect(report.rows.map(\.windows) == [[5], [6], [7], [8], [9, 10], [11], []])
    #expect(report.rows.last?.detail == "none")
}
