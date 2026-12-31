import Foundation
import PremoveKit
import PremoveSystem

public enum CLIError: Error, CustomStringConvertible {
    case usage(String)
    public var description: String {
        if case .usage(let message) = self { return message }
        return "error"
    }
}

public let usage = """
premove — record and restore window layouts

  premove record <name>              capture the layout of every desktop
  premove list                       list saved profiles
  premove sheet <name> [--csv]       every window in a profile: desktop, position, size
  premove autosave                   save 'before-restart' instantly (no desktop switching)
  premove restore <name> [--dry-run] restore a layout
  premove restore <name> --app|--desktop|--display <x>   restore only part of a layout
  premove tidy [--home <name>] [--dry-run]           send windows back to their home desktops
  premove undo                       revert the last restore
  premove verify <name>              diff the live layout against a profile

`record` and `verify` read every desktop, normally without switching. When a
desktop cannot be read that way, they bring each one to the front in turn (about
0.8s each) and put you back where you started. Pass --current-only to look at
just this desktop.
"""

public struct Environment {
    public let store: SnapshotStore
    /// Injectable alongside `windowSource`, so a command that compares display
    /// fingerprints can be tested without depending on the machine it runs on.
    public let topology: any DisplayTopologyProvider
    /// Reads desktops, and moves windows between them by a synthetic drag
    /// (`DragSpacesProvider`) when this machine allows it. Read-only whenever a
    /// fake window source is injected, so no test can ever drive the real mouse.
    public let spaces: SpacesProvider
    public let launcher = WorkspaceLauncher()
    /// Brings each desktop to the front during a whole-machine scan.
    /// Injectable so the CLI's own tests never move a real screen.
    public let switcher: any DesktopSwitching

    /// Stored, not computed. A computed property would build a fresh
    /// AXWindowSource on every access and discard its handle table with the
    /// object — and that table, mapping CGWindowID to AXUIElement, is the
    /// entire reason the class exists. The executor acts on those
    /// handles, so `record` and `restore` must share one instance.
    public let windowSource: any WindowScanning
    /// False when a test injected the window source: nothing machine-specific
    /// may leak into what a test records or prints.
    private let isLive: Bool

    /// `windowSource` is injectable so the commands can be tested against a
    /// fake. Defaults to the real AX-backed source.
    public init(store: SnapshotStore = SnapshotStore(),
                windowSource: (any WindowScanning)? = nil,
                topology: (any DisplayTopologyProvider)? = nil,
                switcher: (any DesktopSwitching)? = nil,
                spaces: SpacesProvider? = nil,
                windowList: ((DisplayFingerprint) -> [LiveWindow])? = nil,
                titlesReadable: (() -> Bool)? = nil,
                windowsOffScreen: ((Set<String>) -> Set<UInt32>)? = nil,
                ungrabbableFile: URL? = nil,
                appVersion: ((String) -> String?)? = nil,
                loginSession: String? = LoginSession.id) {
        self.store = store
        self.loginSession = loginSession
        // A test that injects its window source never reads or writes the
        // real memory; it passes a file of its own.
        self.ungrabbableFile = ungrabbableFile
            ?? (windowSource == nil ? store.root.appendingPathComponent("ungrabbable.json") : nil)
        self.appVersion = appVersion ?? AppVersion.of(bundleID:)
        self.topology = topology ?? DisplayTopology()
        let reader = ReadOnlySpacesProvider()
        self.windowSource = windowSource ?? AXWindowSource(topology: self.topology, spaces: reader)
        self.isLive = windowSource == nil
        self.switcher = switcher ?? CGSDesktopSwitcher()
        // The walk stops on the user's Esc. The spaces provider that hears Esc
        // is built after the walker (it needs the walker's handles), so the
        // check is filled in below.
        let cancel = CancelCheck()
        let live = windowSource == nil
        // A restore's first look reads the other desktops from the window
        // list; a test injects its own, and reads nothing from this machine.
        let walking = AllDesktopsScanner(source: self.windowSource, switcher: self.switcher,
                                         cancelled: { cancel.check() },
                                         folders: { live ? FinderDirect.folders() : [:] },
                                         windowList: windowList ?? (live ? QuickSnapshot.windowsOnOtherDesktops(fingerprint:)
                                                                         : { _ in [] }),
                                         titlesReadable: titlesReadable ?? (live ? QuickSnapshot.titlesReadable : { true }),
                                         finderListed: { live && QuickSnapshot.finderHasWindows() },
                                         minimizedNow: { live ? QuickSnapshot.minimizedState(of: $0) : [:] })
        self.windowsOffScreen = windowsOffScreen ?? (live ? QuickSnapshot.windowIDsOnOtherDesktops(of:) : { _ in [] })
        self.walking = walking
        if let spaces {
            self.spaces = spaces
        } else if windowSource == nil {
            // The walking scanner's table holds AX handles from every desktop,
            // which is what lets the mover raise a window it is not standing on.
            self.spaces = DragSpacesProvider(reader: reader,
                                             element: { [walking] in walking.element(for: $0) })
        } else {
            self.spaces = reader
        }
        let spaces = self.spaces
        cancel.check = { spaces.cancelRequested }
    }

    /// Apps remembered as ungrabbable; nil: none, never saved.
    public let ungrabbableFile: URL?
    let appVersion: (String) -> String?
    /// The login they are remembered for; nil: nothing is remembered.
    let loginSession: String?

    private var ungrabbable: UngrabbableApps {
        ungrabbableFile.map(UngrabbableApps.load(from:)) ?? UngrabbableApps()
    }

    /// Whether macOS has refused this app's drags in this login.
    public func isUngrabbable(bundleID: String) -> Bool {
        ungrabbable.entry(bundleID: bundleID, version: appVersion(bundleID), session: loginSession) != nil
    }

    /// The plan of a full restore or an undo. The desktop moves of a
    /// remembered app become one row saying why, and no desktop is added for
    /// them, unless it can be moved as a whole. `live` is what is open after
    /// the launches: an app that is not running has no version to be
    /// remembered by.
    public func planPlacement(profile: Profile, live: [LiveWindow],
                              capabilities: PlannerCapabilities) -> [RestoreAction] {
        ungrabbable.planPlacement(profile: profile, live: live, capabilities: capabilities, version: appVersion,
                                  session: loginSession, movesWhole: spaces.canMoveWholeApp)
    }

    /// The same rows for Restore Only and Tidy, which add no desktops: the last
    /// step of their plans.
    public func skipUngrabbable(_ actions: [RestoreAction], live: [LiveWindow]) -> [RestoreAction] {
        ungrabbable.skipping(actions, live: live, version: appVersion, session: loginSession,
                             movesWhole: spaces.canMoveWholeApp)
    }

    /// Remembers an app whose window could not be grabbed. A failed save is
    /// ignored: it must never fail the restore it happened in.
    public func rememberUngrabbable(bundleID: String) {
        guard let url = ungrabbableFile else { return }
        var apps = UngrabbableApps.load(from: url)
        apps.remember(bundleID: bundleID, version: appVersion(bundleID), session: loginSession, now: Date())
        try? apps.save(to: url)
    }

    /// Built once and shared, so the handle table it accumulates across a walk
    /// survives from one call to the next within a single command.
    let walking: AllDesktopsScanner

    /// The window server's windows of these apps on desktops not on screen —
    /// what a restore checks before opening windows when its first look
    /// skipped the walk. Empty in tests.
    public let windowsOffScreen: (Set<String>) -> Set<UInt32>

    /// The scanner for a read that should cover the whole machine.
    ///
    /// The walking scanner wraps `windowSource` rather than replacing it, so the
    /// one AXWindowSource — and its CGWindowID -> AXUIElement handle table —
    /// stays the single instance the executor acts through.
    ///
    /// The walking scanner accumulates its own handle table across the walk,
    /// because `AXWindowSource` rebuilds its table on every scan and would
    /// otherwise hold handles only for the desktop the walk finished on. That
    /// accumulation is what lets `restore` place a window on a desktop the user
    /// is not standing on.
    public func scanner(allDesktops: Bool) -> any WindowScanning {
        allDesktops ? walking : windowSource
    }

    /// What record, verify and dry-run read: every desktop with no switching
    /// when that can be complete (`AllDesktopsScanner.scanWithoutWalking`),
    /// otherwise a walk; only the desktop on screen when `allDesktops` is false.
    /// `afterFullScreenExit`: windows just left full screen and may still be
    /// settling on their desktops, so this walks, the proven path for them
    /// (as a restore does).
    public func scanEveryDesktop(fingerprint: DisplayFingerprint, allDesktops: Bool,
                                 afterFullScreenExit: Bool = false) throws -> AXWindowSource.Scan {
        guard allDesktops else { return try windowSource.scan(fingerprint: fingerprint) }
        return afterFullScreenExit ? try walking.scan(fingerprint: fingerprint)
                                   : try walking.scanWithoutWalking(fingerprint: fingerprint)
    }

    /// False when a test injected the window source. Opening new windows
    /// acts on REAL apps through the real launcher, so a test must never
    /// reach it.
    public var opensNewWindows: Bool { isLive }

    /// Mission Control's desktop numbering as it is now; nil in tests.
    public var desktopNumbering: DesktopNumbering? { isLive ? CGSSPI.desktopNumbering() : nil }

    public var capabilities: PlannerCapabilities {
        PlannerCapabilities(spacesAvailable: spaces.isAvailable,
                            spacesUnavailableReason: spaces.moveUnavailableReason,
                            desktopCounts: spaces.userSpaceOrdinals().mapValues(\.count),
                            canCreateDesktop: spaces.canCreateDesktop,
                            // Any display: the "+" is found per display (PlusFinder).
                            desktopCreationDisplays: nil,
                            desktopNumbering: desktopNumbering)
    }
}

/// Prints what a scan could not do. Called by every command that scans.
///
/// `liveWindows()` drops `skipped` and `limitations` on the floor. The windows
/// Accessibility would not hand over have to be reported; if the CLI swallows
/// them, they are lost silently.
public func reportScanGaps(_ scan: AXWindowSource.Scan) {
    for limitation in scan.limitations {
        print("  note: \(limitation)")
    }
    guard !scan.skipped.isEmpty else { return }
    print("  \(scan.skipped.count) window(s) could not be captured:")
    for skip in scan.skipped {
        print("    \(skip.appName) — \(skip.reason.rawValue): \(skip.detail)")
    }
}

public func commandRecord(name: String, env: Environment, allDesktops: Bool = true) throws {
    // One topology read, shared. Reading it twice — once inside the scan to
    // place frames, once here for the fingerprint — means that if the display
    // set changes in between, the frames are relative to one topology while
    // the fingerprint describes another. That profile is internally
    // inconsistent and restores windows to the wrong places.
    // Full-screen windows sit on spaces the walk never visits: bring them out
    // so they are captured, remember which they were, and put them back.
    let fullScreen = allDesktops ? env.spaces.exitFullScreen(onlyApps: nil) : FullScreenOutcome()
    let scan = try env.scanEveryDesktop(fingerprint: try env.topology.currentFingerprint(), allDesktops: allDesktops,
                                        afterFullScreenExit: !fullScreen.exited.isEmpty)
    defer {
        for failure in env.spaces.reenterFullScreen(fullScreen.exited) { print("  note: \(failure)") }
    }
    for line in fullScreen.recordNotes { print("  note: \(line)") }
    // Measured: with the screen locked and the display asleep a scan
    // sees no displays and no windows, and this saved that as a layout and
    // called it a success. Re-recording an existing name that way wiped it.
    guard !scan.fingerprint.displays.isEmpty, !scan.windows.isEmpty else {
        throw RecordError.nothingVisible(displays: scan.fingerprint.displays.count)
    }
    var profile = Profile(name: name,
                          displayFingerprint: scan.fingerprint,
                          windows: scan.windows.map { window in
                              var record = window.asRecord()
                              if fullScreen.exited.contains(window.id) { record.isFullScreen = true }
                              return record
                          })
    profile.desktopNumbering = env.desktopNumbering
    let unread = Set(scan.skipped.filter { $0.reason == .axListedFewerThanCGWindowList }.map(\.bundleID))
    profile.unreadableBundles = unread.isEmpty ? nil : unread.sorted()
    // Recording over a name is how a layout is updated: the windows are new,
    // but the shortcut, id and creation date belong to the layout. Building a
    // fresh Profile would throw the shortcut away. An existing
    // file that cannot be read is left to `save`, which refuses to replace it.
    if let existing = try? env.store.load(name: name) {
        profile.id = existing.id
        profile.createdAt = existing.createdAt
        profile.hotkey = existing.hotkey
    }
    try env.store.save(profile)
    let desktops = Set(profile.windows.compactMap(\.spaceOrdinalOnDisplay)).count
    print("Recorded '\(name)': \(profile.windows.count) window(s) across "
        + "\(profile.displayFingerprint.displays.count) display(s)"
        + (allDesktops ? " and \(desktops) desktop(s)." : ", on this desktop only."))
    reportScanGaps(scan)
}

public func commandList(env: Environment) throws {
    // listDetailed, not list: a profile that cannot be decoded would otherwise
    // just vanish from the listing with no reason given.
    let listing = try env.store.listDetailed()
    if listing.names.isEmpty && listing.unreadable.isEmpty {
        print("No profiles yet. Run: premove record <name>")
        return
    }
    for name in listing.names {
        let profile = try env.store.load(name: name)
        print("\(name)  —  \(profile.windows.count) window(s), \(profile.displayFingerprint.displays.count) display(s), updated \(profile.updatedAt)")
    }
    for bad in listing.unreadable {
        print("\(bad.file)  —  UNREADABLE: \(bad.reason)")
    }
}

public func describe(_ action: RestoreAction) -> String { describe(action, numbering: nil) }

/// `numbering` prints desktops as Mission Control numbers them.
public func describe(_ action: RestoreAction, numbering: DesktopNumbering?) -> String {
    switch action {
    case .launch(let id): return "launch        \(id)"
    case .awaitWindows(let id, let timeout): return "await         \(id) (up to \(Int(timeout))s)"
    case .unhideApp(let id): return "unhide        \(id)"
    case .unminimize(let id): return "unminimize    window \(id)"
    case .exitFullScreen(let id): return "exit-fs       window \(id)"
    case .moveToSpace(let id, let display, let ordinal):
        return "move-space    window \(id) -> desktop \(numbering?.number(display: display, ordinal: ordinal) ?? ordinal) on \(display.prefix(8))"
    case .createDesktop(let display):
        return "add-desktop   on \(display.prefix(8)) (for windows not in the layout)"
    case .setFrame(let id, let display, let frame):
        return "set-frame     window \(id) -> (\(Int(frame.x)),\(Int(frame.y)) \(Int(frame.width))x\(Int(frame.height))) on \(display.prefix(8))"
    case .enterFullScreen(let id): return "enter-fs      window \(id)"
    case .hideApp(let id): return "hide          \(id)"
    case .note(let message): return "note          \(message)"
    case .wrongDesktop(let message, _): return "wrong-desktop \(message)"
    case .notFound(let message): return "not-found     \(message)"
    case .missingDesktop(let message, _): return "no-desktop    \(message)"
    case .cannotGrab(let message, _): return "cannot-grab   \(message)"
    case .limitation(let message): return "limitation    \(message)"
    }
}

/// The display-set guard, shared by every path that acts on a profile.
///
/// Split out so the real restore path can run it WITHOUT paying for a scan.
/// `buildPlan` scans to render a dry run; the executing path does not need that
/// scan at all, and with a walk costing ~0.8s per desktop an unused one is
/// several seconds of the user's screen moving for nothing.
@discardableResult
public func checkDisplays(profile: Profile, env: Environment) throws -> DisplayFingerprint {
    let current = try env.topology.currentFingerprint()
    // The same displays, by UUID — not the same hash. The hash also covers
    // each display's position and resolution, so moving an external display to
    // the Mac's other side would refuse every layout. Frames are stored per
    // display, so a moved display still gets its windows.
    if let why = DisplayFingerprint.mismatchMessage(recorded: profile.displayFingerprint, now: current) {
        throw CLIError.usage(why)
    }
    return current
}

public func buildPlan(profileName: String, env: Environment,
                      allDesktops: Bool = true) throws -> (Profile, [RestoreAction], [RestoreAction], AXWindowSource.Scan) {
    let profile = try env.store.load(name: profileName)
    // The same guard as a real restore, so a dry run cannot accept what a
    // restore refuses, or the reverse.
    let current = try checkDisplays(profile: profile, env: env)
    let scan = try env.scanEveryDesktop(fingerprint: current, allDesktops: allDesktops)
    let launches = RestorePlanner.planLaunches(profile: profile,
                                               runningBundleIDs: env.launcher.runningBundleIDs(),
                                               capabilities: env.capabilities)
    let placement = DisplayFingerprint.changeNotes(recorded: profile.displayFingerprint, now: current)
        .map { RestoreAction.note(message: $0) }
        + env.planPlacement(profile: profile, live: scan.windows, capabilities: env.capabilities)
    return (profile, launches, placement, scan)
}


/// Restores a saved layout: launches what is missing, moves and sizes every
/// window, sends leftovers to a desktop of their own. Shared by the CLI and the
/// menu bar app so the two cannot drift apart.
///
/// The whole thing runs inside a provider session: the user's clicks and keys
/// are blocked and the mouse is detached from the first desktop switch of the
/// scans to the last move, with Esc to stop.
public func commandRestore(name: String, env: Environment, allDesktops: Bool = true) throws -> RestoreReport {
    do {
        return try restoreSteps(name: name, env: env, allDesktops: allDesktops)
    } catch let error as DesktopMoveError where error == .cancelled {
        // Esc during a scan. Not a failure: the user asked to stop, and the
        // usual move-failure wording ("drag it across in Mission Control")
        // would be wrong advice for it.
        var report = RestoreReport()
        report.add(.note, RestoreReport.stoppedBeforeAnyMoveNote)
        return report
    }
}

private func restoreSteps(name: String, env: Environment, allDesktops: Bool) throws -> RestoreReport {
    let profile = try env.store.load(name: name)
    let displays = try checkDisplays(profile: profile, env: env)
    env.spaces.beginSession(desktops: env.spaces.userSpaceOrdinals().values.map(\.count).reduce(0, +))
    defer { env.spaces.endSession() }
    // Out of full screen first, so every window can be seen and placed. A
    // window the layout recorded as full screen goes back in at the end.
    let fullScreen = PhaseTrace.measure("exit full screen") {
        env.spaces.exitFullScreen(onlyApps: Set(profile.windows.map(\.bundleID)))
    }
    do {
        return try restoreAfterFullScreen(profile: profile, displays: displays, fullScreen: fullScreen,
                                          env: env, allDesktops: allDesktops)
    } catch let error as DesktopMoveError where error == .cancelled {
        // Esc before any window moved: nothing else was changed, so put back
        // what was taken out of full screen too.
        for failure in env.spaces.reenterFullScreen(fullScreen.exited) { print("  note: \(failure)") }
        throw error
    }
}

private func restoreAfterFullScreen(profile: Profile, displays: DisplayFingerprint, fullScreen: FullScreenOutcome,
                                    env: Environment, allDesktops: Bool) throws -> RestoreReport {
    let launches = RestorePlanner.planLaunches(profile: profile,
                                               runningBundleIDs: env.launcher.runningBundleIDs(),
                                               capabilities: env.capabilities)
    // Undo first, before anything moves. Its scan doubles as the placement
    // scan when nothing is launched. It reads only the desktop on screen over
    // Accessibility and the rest from the window list; the executor walks
    // later only if that was not enough (the walk here was 8.6s
    // of an 11.4s restore). Not after taking windows out of full screen: they
    // may still be settling on their desktops, and the walk reads them later.
    let skipWalk = fullScreen.exited.isEmpty
    if !skipWalk { PhaseTrace.line("  windows came out of full screen: walking every desktop") }
    let (_, undoScan) = try PhaseTrace.measure("undo scan") {
        try captureUndoScan(for: profile.name, env: env, allDesktops: allDesktops,
                            skipWalkFor: skipWalk ? profile.windows : nil)
    }
    let executor = RestoreExecutor(source: env.scanner(allDesktops: allDesktops),
                                   launcher: env.launcher,
                                   spaces: env.spaces, topology: env.topology,
                                   tolerance: env.capabilities.frameTolerance,
                                   numbering: env.desktopNumbering,
                                   windowsOffScreen: env.windowsOffScreen,
                                   learnedUngrabbable: env.rememberUngrabbable(bundleID:),
                                   cannotDrag: env.isUngrabbable(bundleID:))
    let capabilities = env.capabilities
    var report = try PhaseTrace.measure("launch, place and move") { try executor.run(launches: launches,
                                  initialScan: undoScan,
                                  profilesToOpen: { ChromeProfiles.missing(recorded: profile.windows, live: $0) },
                                  documentsToOpen: { DocumentReopen.missing(recorded: profile.windows, live: $0) },
                                  windowsToOpen: { live, reopened in
                                      guard env.opensNewWindows else { return [] }
                                      return WindowReopen.missing(recorded: profile.windows, live: live,
                                                           running: env.launcher.runningBundleIDs(),
                                                           reopenedFromFile: reopened)
                                  }) { live in
        env.planPlacement(profile: profile, live: live, capabilities: capabilities)
    } }
    report.addFullScreen(fullScreen)
    for note in DisplayFingerprint.changeNotes(recorded: profile.displayFingerprint, now: displays) {
        report.add(.note, note)
    }
    return report
}

/// Captures the pre-restore state into the undo buffer and returns it.
///
/// Called BEFORE any action runs. This snapshot is the user's only way back,
/// so it uses `scan(fingerprint:)` with a single topology read — two reads can
/// straddle a display change, leaving frames relative to one topology and a
/// fingerprint describing another — and it prints whatever the scan could not
/// capture. An undo buffer that is quietly incomplete is worse than none,
/// because the user believes they can get back.
public func captureUndo(for profileName: String, env: Environment,
                        allDesktops: Bool = true) throws -> Profile {
    try captureUndoScan(for: profileName, env: env, allDesktops: allDesktops).profile
}

/// `captureUndo`, also handing back the scan it made.
///
/// `skipWalkFor`: the layout a restore is about to apply, for its first look
/// (`AllDesktopsScanner.quickScan`), which walks anyway when the window list's
/// titles disagree with the layout's. The
/// other desktops come from the window list, which has their frames, titles
/// and desktops — all undo needs to put back what the restore moves — but
/// cannot see minimizing there, so those records say `minimizedUnknown` and
/// undo leaves such a window in the Dock.
public func captureUndoScan(for profileName: String, env: Environment,
                            allDesktops: Bool = true,
                            skipWalkFor layout: [WindowRecord]? = nil) throws -> (profile: Profile, scan: AXWindowSource.Scan) {
    // Every desktop by default. An undo buffer covering only the desktop on
    // screen is an undo that cannot put back what the restore just moved on
    // every other desktop — and the user believes they can get back.
    let fingerprint = try env.topology.currentFingerprint()
    let scan: AXWindowSource.Scan
    if allDesktops, let layout {
        scan = try env.walking.quickScan(fingerprint: fingerprint, layout: layout)
    } else {
        scan = try env.scanner(allDesktops: allDesktops).scan(fingerprint: fingerprint)
    }
    let before = Profile(name: "before-\(profileName)",
                         displayFingerprint: scan.fingerprint,
                         windows: scan.windows.map { $0.asRecord() })
    try env.store.saveUndo(before)
    print("Undo buffer saved: \(before.windows.count) window(s) captured before anything moved.")
    reportScanGaps(scan)
    return (before, scan)
}


public enum RecordError: Error, CustomStringConvertible {
    case nothingVisible(displays: Int)

    public var description: String {
        switch self {
        case .nothingVisible(let displays):
            return "Nothing was recorded: the scan saw \(displays) display(s) and no windows. Is the screen "
                 + "locked or asleep? Any layout already saved under this name was left as it was."
        }
    }
}

public enum UndoError: Error, CustomStringConvertible {
    case nothingToUndo
    case displaysChanged(then: Int, now: Int)

    public var description: String {
        switch self {
        case .nothingToUndo:
            return "Nothing to undo. The undo buffer is written when a restore runs."
        case .displaysChanged(let then, let now):
            return "Displays changed since the last restore (\(then) then, \(now) now); "
                 + "undo would put windows where they cannot be seen."
        }
    }
}

/// Puts windows back where they were immediately before the last restore.
///
/// One level deep, deliberately: the buffer is not re-written here, so `undo`
/// is not itself undoable. Living in PremoveCLI rather than inline in main.swift
/// so it can be tested: nothing can import an executable.
public func commandUndo(env: Environment, allDesktops: Bool = true) throws -> RestoreReport {
    let before: Profile
    do {
        before = try env.store.loadUndo()
    } catch StoreError.notFound {
        // The raw store error is "No profile named 'undo'", which describes an
        // implementation detail rather than the situation.
        throw UndoError.nothingToUndo
    }

    let current = try env.topology.currentFingerprint()
    guard current.sameDisplays(as: before.displayFingerprint) else {
        throw UndoError.displaysChanged(then: before.displayFingerprint.displays.count,
                                        now: current.displays.count)
    }

    env.spaces.beginSession(desktops: env.spaces.userSpaceOrdinals().values.map(\.count).reduce(0, +))
    defer { env.spaces.endSession() }
    let fullScreen = env.spaces.exitFullScreen(onlyApps: Set(before.windows.map(\.bundleID)))
    // Undo never moves leftovers aside: it only puts back what the restore
    // moved, and adds a desktop only when one of those windows needs it.
    var capabilities = env.capabilities
    capabilities.leftoverCap = 0
    let executor = RestoreExecutor(source: env.scanner(allDesktops: allDesktops), launcher: env.launcher,
                                   spaces: env.spaces, topology: env.topology,
                                   tolerance: capabilities.frameTolerance,
                                   numbering: env.desktopNumbering,
                                   learnedUngrabbable: env.rememberUngrabbable(bundleID:),
                                   cannotDrag: env.isUngrabbable(bundleID:))
    // Read without a walk when that can be complete.
    let firstLook = try env.scanEveryDesktop(fingerprint: try env.topology.currentFingerprint(), allDesktops: allDesktops,
                                             afterFullScreenExit: !fullScreen.exited.isEmpty)
    var report = try executor.run(launches: [], initialScan: firstLook) { live in
        // Undo never launches and never hides: it puts frames back. Hiding
        // during an undo could remove a window the user is looking at.
        undoActions(env.planPlacement(profile: before, live: live, capabilities: capabilities))
    }
    report.addFullScreen(fullScreen)
    return report
}

/// Strips the actions an undo must not perform.
///
/// `hideApp` is dropped. Note the asymmetry this leaves, which is disclosed to
/// the user rather than hidden: if the restore hid a stray app, undo does not
/// unhide it. `planPlacement` only emits `unhideApp` for a window it matched,
/// and a hidden app exposes no windows to Accessibility at all, so the stray is
/// invisible to the planner. Unhiding every app that was hidden would require
/// recording that list during the restore, which is not done.
public func undoActions(_ actions: [RestoreAction]) -> [RestoreAction] {
    actions.filter { action in
        if case .hideApp = action { return false }
        return true
    }
}


/// Diffs the live layout against a saved profile.
///
/// Returns the rows so the caller can decide an exit code. Tolerance comes from
/// capabilities rather than a hardcoded 2, so verify and the executor cannot
/// disagree about what "in place" means.
public func commandVerify(name: String, env: Environment, allDesktops: Bool = true) throws -> [DiffRow] {
    let profile = try env.store.load(name: name)
    // Walks by default to match `record`. Comparing an all-desktops profile
    // against only the desktop on screen would report every window on every
    // other desktop as missing — a table that is wrong about most of itself.
    let scan = try env.scanEveryDesktop(fingerprint: try env.topology.currentFingerprint(), allDesktops: allDesktops)
    let rows = LayoutDiff.compare(profile: profile, live: scan.windows,
                                  tolerance: env.capabilities.frameTolerance, numbering: env.desktopNumbering,
                                  appsInFullScreen: env.spaces.appsInFullScreen())
    print(LayoutDiff.render(rows))

    let current = try env.topology.currentFingerprint()
    if !current.sameDisplays(as: profile.displayFingerprint) {
        print("\nwarning: the display set has changed since this profile was recorded "
            + "(\(profile.displayFingerprint.displays.count) display(s) then, \(current.displays.count) now), "
            + "so these frames are not comparable in the way the table implies.")
    }

    // Whatever the scan could not read is part of the answer to "does the
    // layout match" — a window AX would not hand over is not a matching window.
    reportScanGaps(scan)

    // Desktop reporting has two independent halves, and conflating them is
    // easy: reading a window's desktop can work where moving one does not. Say
    // which case applies rather than
    // letting an empty or unfixable column read as agreement.
    if !env.spaces.canReadSpaces {
        print("note: the Desktop column is empty because desktop membership could not be read.")
    } else if !env.spaces.isAvailable {
        let why = env.spaces.moveUnavailableReason.map { " (\($0))" } ?? ""
        print("note: a wrongDesktop row cannot be fixed by `premove restore` right now — moving windows "
            + "between desktops is unavailable\(why). Drag it across in Mission Control.")
    }
    return rows
}

// MARK: - Auto-save before restart

public struct AutoSaveOutcome: Equatable, Sendable {
    public var savedAs: String
    public var windows: Int
    public var decision: AutoSave.Decision
}

/// Saves the layout as `before-restart` from a window-list snapshot — no
/// desktop switching, no Accessibility, ~100ms — so it is safe at the moment
/// of a restart. Rotates the old one to `before-restart-previous`, and never
/// replaces a good snapshot with a much smaller one (that goes to
/// `before-restart-partial`) unless the small count has held `lowRunToTrust`
/// times running. Keeps the old one's shortcut.
public func commandAutoSave(env: Environment, windows: [LiveWindow], fingerprint: DisplayFingerprint,
                            lowRunBefore: Int) throws -> AutoSaveOutcome {
    guard !fingerprint.displays.isEmpty, !windows.isEmpty else {
        throw RecordError.nothingVisible(displays: fingerprint.displays.count)
    }
    let existing = try? env.store.load(name: AutoSave.name)
    let decision = AutoSave.decide(windows: windows.count, existing: existing?.windows.count,
                                   lowRunBefore: lowRunBefore)
    var profile = Profile(name: AutoSave.name, displayFingerprint: fingerprint, windows: windows.map { $0.asRecord() })
    profile.hotkey = existing?.hotkey
    profile.desktopNumbering = env.desktopNumbering
    switch decision {
    case .save:
        if var old = existing {
            old.name = AutoSave.previousName
            old.hotkey = nil
            try env.store.save(old)
        }
        try env.store.save(profile)
        return AutoSaveOutcome(savedAs: AutoSave.name, windows: windows.count, decision: .save)
    case .partial:
        profile.name = AutoSave.partialName
        profile.hotkey = nil
        try env.store.save(profile)
        return AutoSaveOutcome(savedAs: AutoSave.partialName, windows: windows.count, decision: .partial)
    }
}

/// Lets the walking scanner ask about Esc before the provider that hears it exists.
private final class CancelCheck: @unchecked Sendable {
    var check: () -> Bool = { false }
}
