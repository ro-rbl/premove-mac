import Foundation
import AppKit
import ApplicationServices
import PremoveKit

/// Performs a plan and reports what actually happened.
///
/// Every branch ends in a report row. An action that was issued but cannot be
/// confirmed is never recorded as success: the whole point of this class is
/// that the user can tell a restore that worked from one that half-worked.
/// What the executor needs from a window source.
///
/// A protocol so `RestoreExecutor`'s wiring — launches, skipped windows, notes,
/// the no-handle path — can be driven by a fake.
public protocol WindowScanning: AnyObject {
    func scan(fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan
    func element(for windowID: UInt32) -> AXUIElement?
    /// Looks again after `changedApps` opened windows. A walking scanner reads
    /// only the desktop on screen when that is enough (`QuickRescan`);
    /// anything else simply scans.
    func rescan(after previous: AXWindowSource.Scan, changedApps: Set<String>,
                fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan
    /// The windows on desktops not on screen, read over Accessibility without
    /// switching (`AXWindowSource.readOtherDesktops`), with their handles in
    /// the reading. It must not touch the table `element(for:)` reads: it
    /// runs at the same time as `scan`. Nil when not possible.
    func readOtherDesktops(fingerprint: DisplayFingerprint) throws -> OtherDesktopsReading?
}

/// The windows on desktops not on screen that Accessibility read without
/// switching, their handles, and the ones it does not show at all
/// (`RemoteTokenAX.notShownToAccessibility`).
public struct OtherDesktopsReading {
    public var windows: [LiveWindow]
    public var notShownToAccessibility: Set<UInt32>
    /// Window id -> the handle it was read through. Returned rather than kept
    /// in the source, whose table the read of the desktop on screen rebuilds
    /// while this read runs.
    public var handles: [UInt32: AXUIElement]
    public init(windows: [LiveWindow], notShownToAccessibility: Set<UInt32> = [],
                handles: [UInt32: AXUIElement] = [:]) {
        self.windows = windows
        self.notShownToAccessibility = notShownToAccessibility
        self.handles = handles
    }
}

extension WindowScanning {
    public func readOtherDesktops(fingerprint: DisplayFingerprint) throws -> OtherDesktopsReading? { nil }

    public func rescan(after previous: AXWindowSource.Scan, changedApps: Set<String>,
                       fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan {
        try scan(fingerprint: fingerprint)
    }
}

extension AXWindowSource: WindowScanning {}

public final class RestoreExecutor {
    private let source: any WindowScanning
    private let launcher: AppLauncher
    private let spaces: SpacesProvider
    private let topology: DisplayTopologyProvider
    private let tolerance: Double

    /// Desktop numbers in report rows, as Mission Control shows them.
    private let numbering: DesktopNumbering?

    /// Does the app show a window Accessibility can see? Is it running at all?
    /// Injected so the launch pass's timing can be tested without real apps.
    private let windowReady: @Sendable (String) -> Bool
    private let isRunning: @Sendable (String) -> Bool
    private let pollInterval: useconds_t
    /// The window server's windows of these apps on desktops not on screen,
    /// any size. Asked only when the first look skipped the walk.
    private let windowsOffScreen: (Set<String>) -> Set<UInt32>
    /// Told the bundle ID of an app whose window could not be grabbed at all
    /// (`DesktopMoveError.everyPressMissed`), so it can be remembered.
    private let learnedUngrabbable: (String) -> Void
    /// Whether macOS is known to refuse this app's drags in this login.
    private let cannotDrag: (String) -> Bool
    /// The app of each window the placement pass planned against.
    private var appOfWindow: [UInt32: String] = [:]
    /// The apps to move that `cannotDrag` said so of before this run.
    private var knownRefused: Set<String> = []
    /// Those, and any found out during this run: not pressed (again).
    private var refused: Set<String> = []
    /// The apps whose windows all end on one desktop, with the windows that
    /// are to be moved there. They can go as a whole when a drag cannot.
    private var wholeApps: [String: (to: WholeApp.Destination, windows: Set<UInt32>)] = [:]

    public init(source: any WindowScanning, launcher: AppLauncher, spaces: SpacesProvider,
                topology: DisplayTopologyProvider, tolerance: Double = 2,
                numbering: DesktopNumbering? = nil,
                windowReady: @escaping @Sendable (String) -> Bool = { AXWindowSource.hasStandardWindow(bundleID: $0) },
                isRunning: @escaping @Sendable (String) -> Bool = { !RunningApps.matching(bundleID: $0).isEmpty },
                pollInterval: useconds_t = 250_000,
                windowsOffScreen: @escaping (Set<String>) -> Set<UInt32> = QuickSnapshot.windowIDsOnOtherDesktops(of:),
                learnedUngrabbable: @escaping (String) -> Void = { _ in },
                cannotDrag: @escaping (String) -> Bool = { _ in false }) {
        self.windowsOffScreen = windowsOffScreen
        self.learnedUngrabbable = learnedUngrabbable
        self.cannotDrag = cannotDrag
        self.source = source; self.launcher = launcher; self.spaces = spaces
        self.topology = topology; self.tolerance = tolerance; self.numbering = numbering
        self.windowReady = windowReady; self.isRunning = isRunning; self.pollInterval = pollInterval
    }

    /// Runs the launch pass, re-observes the world, then runs the placement pass
    /// that the caller plans against that fresh observation.
    /// `profilesToOpen` names Chrome profiles the layout needs that have no
    /// window open after the launch pass; each is opened from Chrome's
    /// Profiles menu and the world re-scanned before placement.
    /// `initialScan` is a scan the caller already made (the undo snapshot's).
    /// When nothing is launched it IS the world to plan against, so the second
    /// walk is skipped — ~5s on a five-desktop Mac.
    public func run(launches: [RestoreAction],
                    initialScan: AXWindowSource.Scan? = nil,
                    profilesToOpen: ([LiveWindow]) -> [String] = { _ in [] },
                    documentsToOpen: ([LiveWindow]) -> [WindowRecord] = { _ in [] },
                    windowsToOpen: ([LiveWindow], [WindowRecord]) -> [WindowRecord] = { _, _ in [] },
                    replanPlacement: ([LiveWindow]) -> [RestoreAction]) throws -> RestoreReport {
        var report = RestoreReport()

        runLaunchPass(launches, report: &report)

        // The world changed; plan placement against what actually exists now.
        let fingerprint = try topology.currentFingerprint()
        var scan: AXWindowSource.Scan
        let launched = Set(launches.compactMap { action -> String? in
            if case .launch(let id) = action { return id } else { return nil }
        })
        if let initialScan, initialScan.fingerprint.id == fingerprint.id {
            // Nothing launched: the undo snapshot's walk IS the world. Apps
            // launched: they opened on the desktop on screen, so look there.
            scan = launches.isEmpty ? initialScan : try PhaseTrace.measure("  rescan after launches") {
                try source.rescan(after: initialScan, changedApps: launched, fingerprint: fingerprint)
            }
        } else {
            scan = try PhaseTrace.measure("  rescan after launches") { try source.scan(fingerprint: fingerprint) }
        }

        // A first look that read the other desktops from the window list
        // (`AllDesktopsScanner.quickScan`) is checked before anything is
        // opened: a window of the app there that the window list left out (a
        // 64x64 cmux widget) would look missing, and opening it again makes a
        // duplicate. The window server lists every window; if it shows one the
        // first look does not hold, walk.
        if scan.otherDesktopsFromWindowList {
            var apps = Set(documentsToOpen(scan.windows).map(\.bundleID))
                .union(windowsToOpen(scan.windows, []).map(\.bundleID))
            if !profilesToOpen(scan.windows).isEmpty { apps.insert(ChromeProfiles.bundleID) }
            // An app that did not show all its windows gets nothing opened
            // below (`readable`), so it is no reason to walk.
            apps.subtract(Self.unreadableApps(scan))
            if !apps.isEmpty, QuickRescan.needsFullWalk(changedAppWindows: windowsOffScreen(apps),
                                                        previous: scan.windows, visible: []) {
                PhaseTrace.line("    walked: \(apps.sorted().joined(separator: ", ")) may have a window on "
                              + "another desktop the window list left out")
                scan = try PhaseTrace.measure("  walk before opening windows") { try source.scan(fingerprint: fingerprint) }
            }
        }

        // Chrome profiles the layout needs but nothing has open — a work and
        // a personal account are separate profiles, and launching Chrome opens
        // only one. Open each from Chrome's own menu, then look again.
        // An app that listed fewer windows than it has on screen makes every
        // window of it look missing. Reopening for it would open duplicates
        // (Terminal listed 0 of 6 windows in one scan), so it is
        // skipped, and said so once.
        let unreadable = Self.unreadableApps(scan)
        var skippedForUnreadable = Set<String>()
        func readable(_ bundleID: String, _ appName: String) -> Bool {
            guard unreadable.contains(bundleID) else { return true }
            if skippedForUnreadable.insert(bundleID).inserted {
                report.add(.note, "\(appName) did not show all its windows to Accessibility just now, so none of its "
                                + "missing windows were reopened (that could have opened duplicates).")
            }
            return false
        }
        var profiles = profilesToOpen(scan.windows)
        if !profiles.isEmpty, !readable(ChromeProfiles.bundleID, "Google Chrome") { profiles = [] }
        if !profiles.isEmpty && !spaces.cancelRequested {
            for name in profiles {
                do {
                    try launcher.openChromeProfile(name)
                    report.add(.launched, "Chrome profile “\(name)”")
                } catch {
                    report.add(.failed, "open Chrome profile “\(name)” — \(error)")
                }
            }
            let previous = scan
            scan = try PhaseTrace.measure("  rescan after profiles") {
                try source.rescan(after: previous, changedApps: [ChromeProfiles.bundleID], fingerprint: fingerprint)
            }
        }

        // Windows that were open when the layout was recorded and are not now,
        // whose app reported a file: open the file again, then look again so
        // placement sees the new window (it matches its record by file).
        let reopen = documentsToOpen(scan.windows).filter { readable($0.bundleID, $0.appName) }
        var opened = false
        var touched = Set<String>()
        var reopenedFromFile: [WindowRecord] = []
        if !reopen.isEmpty && !spaces.cancelRequested {
            for record in reopen {
                guard let raw = record.documentURL, let file = URL(string: raw) else { continue }
                let target = DocumentReopen.target(for: file, bundleID: record.bundleID) {
                    try? FileManager.default.contentsOfDirectory(atPath: $0.path)
                }
                do {
                    try launcher.openDocument(target, bundleID: record.bundleID)
                    report.add(.launched, "reopened \(target.lastPathComponent) in \(record.appName)")
                    opened = true
                    touched.insert(record.bundleID)
                    reopenedFromFile.append(record)
                } catch {
                    report.add(.failed, "reopen \(target.lastPathComponent) in \(record.appName) — \(error)")
                }
            }
        }

        // Windows still missing in an app that is running — a second Finder or
        // Terminal window, which has no file to reopen: press the app's own
        // New Window item once per window. Placement pairs each new window
        // with a missing record (the matcher's same-app floor).
        let extra = windowsToOpen(scan.windows, reopenedFromFile).filter { readable($0.bundleID, $0.appName) }
        if !extra.isEmpty && !spaces.cancelRequested {
            var unavailable = Set<String>()
            PhaseTrace.measure("  open \(extra.count) new window(s)") {
                for record in extra where !unavailable.contains(record.bundleID) {
                    if spaces.cancelRequested { break }
                    let label = record.title.isEmpty ? "" : " for “\(record.title)”"
                    do {
                        try launcher.openNewWindow(bundleID: record.bundleID, folder: record.documentURL, title: record.title)
                        report.add(.launched, "opened a new \(record.appName) window\(label)")
                        opened = true
                        touched.insert(record.bundleID)
                    } catch let error as NewWindowUnavailable {
                        // Already reported per window as "left unplaced";
                        // one line says why, and the app is not asked again.
                        unavailable.insert(record.bundleID)
                        report.add(.note, "\(record.appName): \(error.description), so its missing "
                                         + "window(s) cannot be opened again.")
                    } catch {
                        report.add(.failed, "open a new \(record.appName) window\(label) — \(error)")
                    }
                }
            }
        }
        // One rescan for every window opened above, not one per kind.
        if opened {
            let previous = scan
            scan = try PhaseTrace.measure("  rescan after reopening windows") {
                try source.rescan(after: previous, changedApps: touched, fingerprint: fingerprint)
            }
        }

        var placement = replanPlacement(scan.windows)
        // The walk the first look skipped, now only if an action needs a
        // handle for a window the window list alone saw (`SkippedWalk`).
        if scan.otherDesktopsFromWindowList {
            let unreachable = SkippedWalk.windowsNeedingAHandle(placement, readFromWindowListOnly: scan.windowListOnly)
            if let first = unreachable.first {
                let more = unreachable.count > 1 ? " and \(unreachable.count - 1) more" : ""
                PhaseTrace.line("    walked: window \(first)\(more) on another desktop needs an Accessibility handle")
                scan = try PhaseTrace.measure("  walk for handles") { try source.scan(fingerprint: fingerprint) }
                placement = replanPlacement(scan.windows)
            } else {
                PhaseTrace.line("    no walk: every window to act on has an Accessibility handle")
            }
        }

        // Carry the scan's gaps into the report. Using liveWindows() here would
        // drop them, and the user would never hear of a window that was missed.
        for limitation in scan.limitations { report.add(.limitation, limitation) }
        for skip in scan.skipped {
            // `.unreadable`, not `.failed`: this is a window the scan could not
            // read, possibly belonging to an app the profile never mentioned.
            // Counting it as a restore failure made `exit(2)` fire for a restore
            // that placed everything it was asked to.
            report.add(.unreadable, "\(skip.appName) — \(skip.reason.rawValue): \(skip.detail)")
        }

        // Hand the whole batch of desktop moves over before the first one, so
        // the provider can block input once and show one countdown for all of
        // them — and always end it, however the actions go.
        let moves = placement.compactMap { action -> PlannedMove? in
            guard case .moveToSpace(let id, let display, let ordinal) = action else { return nil }
            return PlannedMove(windowID: id, displayUUID: display, ordinal: ordinal)
        }
        let creates = placement.filter { if case .createDesktop = $0 { return true } else { return false } }.count
        let batch = !moves.isEmpty || creates > 0
        if batch { spaces.willBeginMoves(moves, creatingDesktops: creates) }
        defer { if batch { spaces.didFinishMoves() } }

        appOfWindow = Dictionary(scan.windows.map { ($0.id, $0.bundleID) }, uniquingKeysWith: { first, _ in first })
        let going = WholeApp.moves(placement)
        let moving = Set(going.keys.compactMap { appOfWindow[$0] })
        knownRefused = moving.filter(cannotDrag)
        refused = knownRefused
        wholeApps = [:]
        for app in moving {
            guard let to = WholeApp.destination(of: app, live: scan.windows, after: placement) else { continue }
            wholeApps[app] = (to, Set(going.keys.filter { appOfWindow[$0] == app }))
        }
        for (index, action) in placement.enumerated() {
            if spaces.cancelRequested {
                let left = placement.count - index
                report.add(.note, "Stopped: you pressed Esc. \(left) remaining step(s) were not done; "
                                + "`premove undo` puts back what was already changed.")
                break
            }
            perform(action, fingerprint: fingerprint, report: &report)
        }
        return report
    }

    /// Apps that listed fewer windows over Accessibility than the window
    /// server shows on screen.
    static func unreadableApps(_ scan: AXWindowSource.Scan) -> Set<String> {
        Set(scan.skipped.filter { $0.reason == .axListedFewerThanCGWindowList }.map(\.bundleID))
    }

    /// Launches every app at once, then waits for all of their windows in one
    /// loop. Rows come out in plan order whatever order the apps finish in.
    ///
    /// One launch and one wait after another, up to 15s each, would make a
    /// restore after a restart pay the SUM of every app's start-up. This way it
    /// pays the slowest one.
    private func runLaunchPass(_ launches: [RestoreAction], report: inout RestoreReport) {
        var toLaunch: [String] = []
        var toAwait: [(bundleID: String, timeout: Double)] = []
        for action in launches {
            switch action {
            case .launch(let bundleID): toLaunch.append(bundleID)
            case .awaitWindows(let bundleID, let timeout): toAwait.append((bundleID, timeout))
            default: break
            }
        }

        let launcher = self.launcher
        let outcomes = PhaseTrace.measure("  launch \(toLaunch.count) app(s) at once") {
            ParallelMap.map(toLaunch) { bundleID -> Error? in
                do { try launcher.launch(bundleID: bundleID); return nil } catch { return error }
            }
        }
        // Rows are kept per app and written after the wait, so each app's
        // launch and its wait outcome stand together, in plan order.
        var rows: [String: [(RowStatus, String)]] = [:]
        var failedLaunches = Set<String>()
        for (bundleID, error) in zip(toLaunch, outcomes) {
            if let error {
                rows[bundleID, default: []].append((.failed, "\(bundleID) — \(error)"))
                failedLaunches.insert(bundleID)
            } else {
                rows[bundleID, default: []].append((.launched, bundleID))
            }
        }

        // One that never started: waiting for its windows only delays
        // everything else, and the failure is already reported.
        let waiting = toAwait.filter { !failedLaunches.contains($0.bundleID) }
        let ready = PhaseTrace.measure("  await \(waiting.count) app(s) together") { waitForWindows(waiting) }
        for (bundleID, timeout) in waiting where !ready.contains(bundleID) {
            // Distinguish "it never started" from "it started and has not shown
            // a window Accessibility can see". Reporting the second as the
            // first sends the user looking for a launch failure that did not
            // happen — and the second does occur: Preview and Font Book have
            // each launched and exposed no AX window within 15s.
            if !isRunning(bundleID) {
                rows[bundleID, default: []].append((.failed, "\(bundleID) — did not start within \(Int(timeout))s"))
            } else {
                rows[bundleID, default: []].append((.failed, "\(bundleID) — started, but showed no window Accessibility "
                                  + "could see within \(Int(timeout))s, so its windows cannot be placed"))
            }
        }
        var order = toLaunch
        for (bundleID, _) in toAwait where !order.contains(bundleID) { order.append(bundleID) }
        for bundleID in order {
            for (status, detail) in rows[bundleID] ?? [] { report.add(status, detail) }
        }
    }

    /// Polls every app still pending in one loop, each against its own
    /// deadline, reading them in parallel: one slow app's 1s Accessibility
    /// timeout must not hold up the others. Returns the apps that showed a window.
    private func waitForWindows(_ apps: [(bundleID: String, timeout: Double)]) -> Set<String> {
        let start = Date()
        var pending = apps
        var ready = Set<String>()
        let check = windowReady
        while !pending.isEmpty {
            let elapsed = Date().timeIntervalSince(start)
            pending.removeAll { elapsed >= $0.timeout }
            guard !pending.isEmpty else { break }
            let answers = ParallelMap.map(pending.map(\.bundleID), check)
            for (app, isReady) in zip(pending, answers) where isReady {
                ready.insert(app.bundleID)
                PhaseTrace.line("    \(app.bundleID) window after \(String(format: "%.2f", Date().timeIntervalSince(start)))s")
            }
            pending.removeAll { ready.contains($0.bundleID) }
            if !pending.isEmpty { usleep(pollInterval) }
        }
        return ready
    }

    private func perform(_ action: RestoreAction,
                         fingerprint: DisplayFingerprint,
                         report: inout RestoreReport) {
        switch action {
        case .note(let message):
            report.add(.note, message)

        case .wrongDesktop(let message, let windowID):
            report.add(.wrongDesktop, message, windows: [windowID])

        case .notFound(let message):
            report.add(.notFound, message)

        case .missingDesktop(let message, let windowID):
            report.add(.missingDesktop, message, windows: [windowID])

        case .cannotGrab(let message, let windowIDs):
            report.add(.cannotGrab, message, windows: windowIDs)

        case .limitation(let message):
            report.add(.limitation, message)

        case .hideApp(let bundleID):
            do { try launcher.hide(bundleID: bundleID); report.add(.hidden, bundleID) }
            catch { report.add(.failed, "hide \(bundleID) — \(error)") }

        case .unhideApp(let bundleID):
            // Reports either way, and the launcher decides which by reading the
            // app's state back: the Bool `unhide()` returns is false even when
            // the app unhides.
            do {
                try launcher.unhide(bundleID: bundleID)
                report.add(.placed, "unhid \(bundleID)")
            } catch {
                report.add(.failed, "unhide \(bundleID) — \(error)")
            }

        case .unminimize(let windowID):
            setBool(windowID, kAXMinimizedAttribute as String, false,
                    label: "unminimize", settle: 0.15, report: &report)

        case .exitFullScreen(let windowID):
            // The settle has to happen BEFORE the read-back that decides this
            // row, or a full-screen exit that simply has not finished animating
            // is recorded as `.failed — still true`. The wait also has to outlast
            // the animation for the following setFrame to stick.
            setBool(windowID, "AXFullScreen", false,
                    label: "exit full screen", settle: 0.9, report: &report)

        case .enterFullScreen(let windowID):
            setBool(windowID, "AXFullScreen", true,
                    label: "enter full screen", settle: 0.9, report: &report)
            // AXFullScreen reads true before the window has moved to its
            // full-screen space, and macOS switches the display there a moment
            // LATER — measured: after the restore had finished and returned the
            // user home. Wait for it to land, so returning home comes after.
            for _ in 0..<30 {
                let fullScreen = Set(CGSSPI.fullScreenSpaces().values.joined())
                if CGSSPI.spaces(for: [windowID]).contains(where: fullScreen.contains) { break }
                usleep(100_000)
            }
            usleep(700_000)

        case .moveToSpace(let windowID, let displayUUID, let rawOrdinal):
            let ordinal = numbering?.number(display: displayUUID, ordinal: rawOrdinal) ?? rawOrdinal
            guard spaces.isAvailable else {
                // Unreachable while the planner emits no space work, but a
                // silent return here would be a lost instruction if it ever is.
                report.add(.failed, windowID, " -> desktop \(ordinal): Spaces support is unavailable")
                return
            }
            let app = appOfWindow[windowID]
            do {
                if let app, refused.contains(app) { throw DesktopMoveError.refused }
                try spaces.move(windowID: windowID, toOrdinal: rawOrdinal, onDisplay: displayUUID)
                report.add(.placed, windowID, " -> desktop \(ordinal)")
            } catch {
                let drag = error as? DesktopMoveError
                if drag?.everyPressMissed == true, let app {
                    refused.insert(app)
                    learnedUngrabbable(app)
                }
                if drag?.cannotBeDragged == true, let app, moveWithItsApp(windowID, app) {
                    report.add(.placed, windowID, " -> desktop \(ordinal)")
                } else {
                    // News the first time. After that it is the same after
                    // every Tidy until the user logs out, and a note that
                    // stays until it is closed would be one to close each time.
                    let known = app.map(knownRefused.contains) ?? false
                    report.add(known ? .cannotGrab : .failed, windowID, " -> desktop \(ordinal): \(error)")
                }
            }

        case .createDesktop(let displayUUID):
            do {
                try spaces.createDesktop(onDisplay: displayUUID)
                report.add(.placed, "added a desktop for windows that were not in the layout")
            } catch {
                report.add(.failed, "add a desktop — \(error)")
            }

        case .setFrame(let windowID, let displayUUID, let frameInDisplay):
            applyFrame(windowID: windowID, displayUUID: displayUUID,
                       frameInDisplay: frameInDisplay, fingerprint: fingerprint, report: &report)

        case .launch, .awaitWindows:
            break   // handled in the launch pass
        }
    }

    /// Takes a window that cannot be dragged to its desktop together with its
    /// app, when all the app's windows belong there. False when that is not so,
    /// or did not work: then the drag's own error is what the user is told.
    private func moveWithItsApp(_ windowID: UInt32, _ app: String) -> Bool {
        guard let whole = wholeApps[app] else { return false }
        do {
            try spaces.moveWholeApp(owning: windowID, planned: whole.windows, toOrdinal: whole.to.ordinal,
                                    onDisplay: whole.to.displayUUID)
            PhaseTrace.line("    window \(windowID) moved with its whole app")
            return true
        } catch {
            PhaseTrace.line("    window \(windowID) not moved with its whole app: \(error)")
            return false
        }
    }

    /// Sets a boolean attribute and CONFIRMS it. Issuing the set is not
    /// evidence it took: `AXUIElementSetAttributeValue` returns an error, and
    /// discarding it would report a refused unminimize as a success.
    private func setBool(_ windowID: UInt32, _ attribute: String, _ value: Bool,
                         label: String, settle: TimeInterval, report: inout RestoreReport) {
        guard let element = source.element(for: windowID) else {
            report.add(.failed, windowID, " — no live handle")
            return
        }
        let error = AXUIElementSetAttributeValue(element, attribute as CFString, value as CFTypeRef)
        guard error == .success else {
            report.add(.failed, windowID, " \(label) — AX refused (\(error.rawValue))")
            return
        }
        // Poll until the attribute reflects the new value or the settle budget
        // runs out, rather than reading once after a fixed sleep.
        let deadline = Date().addingTimeInterval(settle)
        var observed: Bool?
        repeat {
            usleep(100_000)
            observed = AXWindowSource.boolAttribute(element, attribute)
            if observed == value { break }
        } while Date() < deadline

        guard let actual = observed else {
            report.add(.failed, windowID, " \(label) — could not be read back to confirm")
            return
        }
        if actual == value {
            report.add(.placed, windowID, " \(label)")
        } else {
            report.add(.failed, windowID, " \(label) — still \(actual)")
        }
    }

    private func applyFrame(windowID: UInt32, displayUUID: String, frameInDisplay: Rect,
                            fingerprint: DisplayFingerprint, report: inout RestoreReport) {
        guard let element = source.element(for: windowID) else {
            report.add(.failed, windowID, " — no live handle")
            return
        }
        guard let display = fingerprint.display(withUUID: displayUUID) else {
            report.add(.failed, windowID, " — display \(displayUUID.prefix(8)) is gone")
            return
        }
        let target = FrameMath.toGlobal(frameInDisplay, display: display)

        // Write, poll until it lands, write again on a miss — then let
        // FrameCheck decide, so that every combination of reads ends in a row.
        let start = Date()
        let reads = Self.settleFrame(target, on: element, tolerance: tolerance)
        PhaseTrace.line("    frame of window \(windowID): \(String(format: "%.2f", Date().timeIntervalSince(start)))s, "
                      + "\(reads.count) write(s)")

        switch FrameCheck.outcome(target: target, reads: reads, tolerance: tolerance) {
        case .placed:
            report.add(.placed, windowID, "")
        case .approximate(let actual):
            // Measured across six apps: position is always exact and every app
            // honours its own recorded size exactly, so a miss here is nearly
            // always a size the app does not offer at all. Saying so keeps the
            // user from re-running a restore that can never come out different.
            report.add(.approximate, windowID,
                       " — " + FrameFidelity.explainMiss(target: target, actual: actual))
        case .unverifiable:
            report.add(.failed, windowID, " — frame was set but could not be read back, "
                              + "so it is unknown whether it moved")
        }
    }

    /// Writes `target` and polls until it lands (`FrameSettle`); the last
    /// read of each write.
    public static func settleFrame(_ target: Rect, on element: AXUIElement, tolerance: Double) -> [Rect?] {
        FrameSettle.run(target: target, tolerance: tolerance,
                        write: { writeFrame(target, to: element) },
                        read: { AXWindowSource.frame(of: element) },
                        sleep: { Thread.sleep(forTimeInterval: $0) }, now: { Date() })
    }

    /// One write of a whole frame. The order below matters.
    public static func writeFrame(_ frame: Rect, to element: AXUIElement) {
        var point = CGPoint(x: frame.x, y: frame.y)
        var size = CGSize(width: frame.width, height: frame.height)
        // Size, position, size again: resizing can shift the origin, and
        // moving can re-clamp the size on a display with a different scale.
        if let sizeValue = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sizeValue)
        }
        if let pointValue = AXValueCreate(.cgPoint, &point) {
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, pointValue)
        }
        if let sizeValue = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sizeValue)
        }
    }
}
