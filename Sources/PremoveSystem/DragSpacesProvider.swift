import Foundation
import AppKit
import ApplicationServices
import ColorSync
import PremoveKit

/// Reads desktops like `ReadOnlySpacesProvider`, and MOVES windows between
/// them with a synthetic drag: hold the title bar, press control-arrow, let go.
///
/// No SIP change. The private CGS move family does nothing here;
/// this drives the same Dock transition a person does. See `DesktopMover` for
/// the macro and every check it makes.
///
/// `@unchecked Sendable` because the AX handle lookup is not Sendable. Every
/// caller — the CLI and the menu bar app's restore — uses one instance from
/// one thread for the length of one command.
public final class DragSpacesProvider: SpacesProvider, @unchecked Sendable {
    private let reader: ReadOnlySpacesProvider
    private let element: (UInt32) -> AXUIElement?

    /// Live for one batch of moves: between `willBeginMoves` and `didFinishMoves`.
    private var lock: InputLock?
    private let panel = ProgressPanel()
    private var batch: Batch?
    /// Esc ends the batch: every later move is skipped, not attempted.
    private var cancelled = false
    /// A whole restore or undo is running: the lock and the detached mouse
    /// belong to it, and a batch of moves inside it must not end them.
    private var inSession = false
    /// The space showing on each display when the session began — where the
    /// user is put back when it ends. Entering full screen switches to the
    /// window's new space (measured: a restore ended on it), so without this a
    /// restore that puts a window back into full screen leaves the user there.
    private var sessionHome: [String: UInt64] = [:]

    /// Switches each display back to `home` if it shows something else.
    ///
    /// Checked and retried: entering full screen finishes its own switch to
    /// the new space AFTER the AX call returns (measured: a restore switched
    /// home and was then carried onto the full-screen space anyway).
    private func returnTo(_ home: [String: UInt64]) {
        let input = MacroDesktopInput(element: element)
        for attempt in 0..<3 {
            let exists = CGSSPI.allSpaces()
            let away = home.filter { display, space in
                CGSSPI.currentSpace(onDisplay: display) != space && (exists[display] ?? []).contains(space)
            }
            traceLine("return home attempt \(attempt): want \(home), showing \(currentSpaces()), away \(away)")
            if away.isEmpty { return }
            if attempt > 0 { input.wait(1.0) }
            // First try: one REAL transition, as a walk ends. After an app has
            // gone back into full screen, a direct switch home can set desktop
            // 1 as current but leave the full-screen space on screen (seen with
            // Fusion). Later tries switch directly.
            for (display, space) in away {
                if attempt == 0 { Self.arriveHome(space, display: display, input: input) }
                else { input.jump(to: space, display: display) }
            }
            input.wait(0.8)
        }
    }

    private func traceLine(_ text: String) {
        guard ProcessInfo.processInfo.environment["PREMOVE_TRACE_MOVES"] == "1" else { return }
        FileHandle.standardError.write(Data(("[session] " + text + "\n").utf8))
    }

    private func currentSpaces() -> [String: UInt64] {
        var out: [String: UInt64] = [:]
        for display in CGSSPI.allSpaces().keys { out[display] = CGSSPI.currentSpace(onDisplay: display) }
        return out
    }

    private struct Batch {
        /// Where the user stood on each display when the batch began.
        var home: [String: UInt64] = [:]
        var estimates: [UInt32: Double]
        var createSeconds: Double
        var total: Int
        var done = 0
        var stepStarted = Date()
        var stepEstimate = 0.0
        var remaining: Double {
            max(0, estimates.values.reduce(0, +) + createSeconds - Date().timeIntervalSince(stepStarted))
        }
    }

    /// `element` looks up the AX handle for a window id — the walking
    /// scanner's table, which holds handles for every desktop. Used only to
    /// raise the window before it is grabbed.
    public init(reader: ReadOnlySpacesProvider = ReadOnlySpacesProvider(),
                element: @escaping (UInt32) -> AXUIElement?) {
        self.reader = reader
        self.element = element
    }

    /// Moving needs all three, each of which fails quietly if absent: desktops
    /// must be readable (every hop is verified by reading), this process must be
    /// allowed to post input, and the shortcut the macro presses must still be
    /// control-arrow.
    public var isAvailable: Bool { moveUnavailableReason == nil }

    /// Which requirement is missing, so the user is told the cause.
    public var moveUnavailableReason: String? {
        if !reader.canReadSpaces { return "desktop membership cannot be read" }
        if !CGPreflightPostEventAccess() {
            return "this app is not allowed to post mouse and keyboard input — grant it Accessibility "
                 + "in System Settings > Privacy & Security"
        }
        if SpacesSettings.rearrangesByRecentUse() {
            // Measured: with this on, desktops were reordered three
            // times in one session — once during a restore — and a restore
            // then moved 23 windows to "their" desktop numbers. Moving by
            // number is only safe when the numbers hold still.
            return "macOS rearranges desktops by recent use, so desktop numbers are not stable — turn off "
                 + "System Settings > Desktop & Dock > Mission Control > \"Automatically rearrange Spaces "
                 + "based on most recent use\", then record your layouts again"
        }
        if !SpaceSwitchHotkeys.areControlArrow() {
            return "Mission Control's \"Move left/right a space\" shortcuts are off or no longer "
                 + "control-arrow — turn them back on in System Settings > Keyboard > Keyboard Shortcuts"
        }
        return nil
    }

    public var canReadSpaces: Bool { reader.canReadSpaces }
    public func userSpaceOrdinals() -> [String: [UInt64]] { reader.userSpaceOrdinals() }
    public func spaceOrdinal(forWindow id: UInt32, displayUUID: String) -> Int? {
        reader.spaceOrdinal(forWindow: id, displayUUID: displayUUID)
    }
    public func windowsOnVisibleSpaces(among ids: [UInt32]) -> Set<UInt32>? {
        reader.windowsOnVisibleSpaces(among: ids)
    }

    // MARK: - A batch of moves: input blocked, countdown shown

    // MARK: - A whole restore: input blocked from the first scan to the last move

    public func beginSession(desktops: Int) {
        guard canDriveUI, !inSession else { return }
        inSession = true
        sessionHome = currentSpaces()
        traceLine("session begins on \(sessionHome)")
        cancelled = false
        let lock = InputLock()
        if lock.start(deadline: 900) { self.lock = lock }
        traceLine("input lock \(self.lock == nil ? "could NOT start (no Accessibility for this process?)" : "on")")
        CGAssociateMouseAndMouseCursorPosition(0)
        // Desktops are read without switching now; a walk, when one is
        // needed, updates this (see `exitFullScreen`).
        sessionDesktops = desktops
        showScanEstimate(walking: false)
    }

    public func endSession() {
        guard inSession else { return }
        inSession = false
        returnTo(sessionHome)
        lock?.stop()
        lock = nil
        CGAssociateMouseAndMouseCursorPosition(1)
        panel.close()
    }

    public var cancelRequested: Bool { escPressed }

    // MARK: - Full screen

    public func exitFullScreen(onlyApps: Set<String>?) -> FullScreenOutcome {
        guard canDriveUI else { return FullScreenOutcome() }
        let outcome = FullScreenExit.exitAll(input: input(), onlyApps: onlyApps,
                                             cancelled: { [weak self] in self?.escPressed ?? false })
        // Windows came out, so the scan that follows walks every desktop.
        if inSession, !outcome.exited.isEmpty { showScanEstimate(walking: true) }
        return outcome
    }

    private var sessionDesktops = 0

    private func showScanEstimate(walking: Bool) {
        let seconds = MoveEstimate.scanSeconds(desktops: sessionDesktops, walking: walking)
        panel.status("Scanning your desktops…", "about \(Int(seconds.rounded(.up)))s · Esc to cancel")
    }

    public func appsInFullScreen() -> Set<String> {
        let fullScreen = Set(CGSSPI.fullScreenSpaces().values.flatMap { $0 })
        guard !fullScreen.isEmpty else { return [] }
        let all = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                   as? [[String: Any]]) ?? []
        var apps: Set<String> = []
        for window in all where (window[kCGWindowLayer as String] as? Int) == 0 {
            guard let number = window[kCGWindowNumber as String] as? Int,
                  let pid = window[kCGWindowOwnerPID as String] as? Int32,
                  CGSSPI.spaces(for: [UInt32(number)]).contains(where: fullScreen.contains),
                  let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { continue }
            apps.insert(bundle)
        }
        return apps
    }

    public func reenterFullScreen(_ windowIDs: [UInt32]) -> [String] {
        let home = currentSpaces()
        defer { if !windowIDs.isEmpty { usleep(500_000); returnTo(home) } }
        return windowIDs.compactMap { id in
            guard let element = element(id) else { return "window \(id): no handle to put it back into full screen" }
            let error = AXUIElementSetAttributeValue(element, "AXFullScreen" as CFString, kCFBooleanTrue)
            usleep(900_000)
            return error == .success ? nil : "window \(id): would not go back into full screen (AX \(error.rawValue))"
        }
    }

    /// Driving the screen at all — scans, full screen, the input lock — needs
    /// desktops readable and input posting allowed. Moving windows between
    /// desktops needs more (see `moveUnavailableReason`).
    private var canDriveUI: Bool { reader.canReadSpaces && CGPreflightPostEventAccess() }

    public func willBeginMoves(_ moves: [PlannedMove], creatingDesktops: Int) {
        guard isAvailable, !moves.isEmpty || creatingDesktops > 0 else { return }
        var estimates: [UInt32: Double] = [:]
        for move in moves {
            let spaces = CGSSPI.userSpaceOrdinals()[move.displayUUID] ?? []
            let standing = CGSSPI.currentSpace(onDisplay: move.displayUUID)
                .flatMap { PremoveKit.ordinal(of: $0, in: spaces) } ?? 1
            let from = reader.spaceOrdinal(forWindow: move.windowID, displayUUID: move.displayUUID) ?? standing
            estimates[move.windowID] = MoveEstimate.seconds(standingOn: standing, windowOn: from, to: move.ordinal,
                                                            byShortcut: MacroDesktopInput.jumpsByShortcut(toOrdinal: move.ordinal))
        }
        var batch = Batch(estimates: estimates,
                          createSeconds: Double(creatingDesktops) * MoveEstimate.createDesktop
                                       + MoveEstimate.settleHome,
                          total: moves.count)
        for display in Set(moves.map(\.displayUUID)) {
            batch.home[display] = CGSSPI.currentSpace(onDisplay: display)
        }
        batch.stepStarted = Date()
        self.batch = batch
        if !inSession {
            cancelled = false
            let lock = InputLock()
            // Generous: the deadline only exists so input can never stay blocked.
            // With no leftover cap a batch can run for minutes, so it scales with
            // the estimate (capped at 40 minutes) rather than stopping mid-batch.
            if lock.start(deadline: min(900, batch.remaining * 2 + 60)) { self.lock = lock }
        }
        panel.show(moves: max(moves.count, 1), secondsLeft: batch.remaining)
    }

    public func didFinishMoves() {
        // Still under the lock: the closing transition is synthetic input too.
        if let home = batch?.home, !escPressed { settleHome(home) }
        batch = nil
        if inSession {
            panel.status("Finishing…", "putting sizes and positions back · Esc to cancel")
        } else {
            lock?.stop()
            lock = nil
            panel.close()
        }
    }

    /// Ends the batch with one REAL transition into the user's desktop: a
    /// direct switch next door, then one control-arrow back. The direct
    /// switches used for the empty-handed legs skip the Dock's transition and
    /// can leave other desktops' windows drawn on screen; a real transition is
    /// what clears that (measured: one swipe clears it). Falls back to a direct
    /// switch home, so the user is never left next door.
    private func settleHome(_ home: [String: UInt64]) {
        let input = MacroDesktopInput(element: element)
        for (display, space) in home { Self.arriveHome(space, display: display, input: input) }
    }

    /// One real transition into `space`, falling back to a direct switch so
    /// the user is never left next door. Shared with the desktop walk.
    static func arriveHome(_ space: UInt64, display: String, input: MacroDesktopInput) {
        guard let plan = HomeTransition.plan(order: CGSSPI.allSpaces()[display] ?? [], home: space) else { return }
        input.jump(to: plan.neighbour, display: display)
        input.pressSwitch(right: plan.pressRight)
        for _ in 0..<25 where CGSSPI.currentSpace(onDisplay: display) != space { input.wait(0.1) }
        if CGSSPI.currentSpace(onDisplay: display) != space { input.jump(to: space, display: display) }
    }

    private func tick() {
        guard let batch else { return }
        panel.update(done: batch.done, of: max(batch.total, 1), secondsLeft: batch.remaining)
    }

    private var escPressed: Bool {
        if lock?.escPressed == true { cancelled = true }
        return cancelled
    }

    private func input() -> MacroDesktopInput {
        MacroDesktopInput(element: element,
                          cancel: { [weak self] in self?.escPressed ?? false },
                          tick: { [weak self] in self?.tick() },
                          keepDetached: inSession)
    }

    /// The drag macro's waits: `MoveTiming.standard`, or `PREMOVE_MOVE_TIMING`
    /// to try others live. An override that does not parse is ignored, and said so.
    static let timing: MoveTiming = {
        guard let text = ProcessInfo.processInfo.environment["PREMOVE_MOVE_TIMING"] else { return .standard }
        guard let parsed = MoveTiming.parse(text) else {
            FileHandle.standardError.write(Data("[move] PREMOVE_MOVE_TIMING not understood: \(text); using the standard waits\n".utf8))
            return .standard
        }
        return parsed
    }()

    public func move(windowID: UInt32, toOrdinal ordinal: Int, onDisplay displayUUID: String) throws {
        if let reason = moveUnavailableReason { throw DesktopMoveError(reason) }
        if escPressed { throw DesktopMoveError.cancelled }
        batch?.stepStarted = Date()
        defer {
            // This move's share comes off the countdown whatever happened.
            batch?.estimates[windowID] = nil
            batch?.stepStarted = Date()
            batch?.done += 1
            tick()
        }
        // Fresh every move: the space list can change between moves.
        // PREMOVE_TRACE_MOVES=1 narrates each step to stderr, for live diagnosis.
        // Each line carries the seconds since this move began, so a slow step shows.
        let started = Date()
        let trace: ((String) -> Void)? = ProcessInfo.processInfo.environment["PREMOVE_TRACE_MOVES"] == "1"
            ? { FileHandle.standardError.write(Data(("[move] " + String(format: "%5.2f ", Date().timeIntervalSince(started))
                                                     + $0 + "\n").utf8)) } : nil
        let timing = Self.timing
        let input = input()
        input.jumpSettle = timing.afterJump
        try DesktopMover(input: input, timing: timing, trace: trace)
            .move(windowID: windowID, toOrdinal: ordinal, onDisplay: displayUUID)
    }

    // MARK: - A whole app at once, for windows a drag cannot move

    public func canMoveWholeApp(_ bundleID: String) -> Bool {
        guard reader.canReadSpaces, CGSSPI.canAssignApps, !DockAssignments.contains(bundleID) else { return false }
        // The call is about one process.
        let running = RunningApps.matching(bundleID: bundleID)
        guard running.count == 1, let pid = running.first?.processIdentifier else { return false }
        return WholeApp.standSingly(MacroDesktopInput.desktops(ofWindowsOf: pid, in: MacroDesktopInput.windowRows()),
                                    desktops: Set(CGSSPI.userSpaceOrdinals().values.joined()))
    }

    public func moveWholeApp(owning windowID: UInt32, planned: Set<UInt32>, toOrdinal ordinal: Int,
                             onDisplay displayUUID: String) throws {
        if escPressed { throw DesktopMoveError.cancelled }
        // Counted here only if no drag of it was tried and counted before.
        if batch?.estimates.removeValue(forKey: windowID) != nil {
            batch?.stepStarted = Date()
            batch?.done += 1
            tick()
        }
        let input = input()
        guard let app = input.owner(of: windowID).flatMap(NSRunningApplication.init(processIdentifier:))?.bundleIdentifier,
              canMoveWholeApp(app) else {
            throw DesktopMoveError("its app cannot be moved as a whole")
        }
        try WholeApp.move(windowID: windowID, planned: planned, toOrdinal: ordinal, onDisplay: displayUUID, input: input)
    }

    // MARK: - Adding a desktop

    public var canCreateDesktop: Bool { isAvailable && MissionControlDesktop.isShortcutControlUp() }

    public func createDesktop(onDisplay displayUUID: String) throws {
        guard canCreateDesktop else {
            throw DesktopMoveError("a desktop cannot be added: Mission Control's shortcut is off or not control-up")
        }
        if escPressed { throw DesktopMoveError.cancelled }
        defer {
            let left = max(0, (batch?.createSeconds ?? 0) - MoveEstimate.createDesktop)
            batch?.createSeconds = left
            batch?.stepStarted = Date()
            tick()
        }
        try MissionControlDesktop.add(onDisplay: displayUUID, input: input())
    }
}

/// Apps the user gave a desktop in the Dock (Options > Assign To). Ending a
/// whole-app move would end that too until the app is opened again, so they
/// are not moved that way.
enum DockAssignments {
    static func contains(_ bundleID: String) -> Bool {
        contains(bundleID, in: CFPreferencesCopyAppValue("app-bindings" as CFString, "com.apple.spaces" as CFString)
                               as? [String: Any] ?? [:])
    }

    /// The Dock writes the bundle ID in lower case ("com.apple.textedit").
    static func contains(_ bundleID: String, in bindings: [String: Any]) -> Bool {
        bindings.keys.contains { $0.lowercased() == bundleID.lowercased() }
    }
}

/// Whether Mission Control's "Move left/right a space" shortcuts (symbolic
/// hotkeys 79 and 81) are on and still bound to control-arrow. An absent entry
/// means the macOS default, which is.
public enum SpaceSwitchHotkeys {
    /// Control + Fn, the modifier mask macOS stores for an arrow-key chord.
    static let controlArrowModifiers = 0x840000

    public static func areControlArrow() -> Bool {
        let all = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString,
                                            "com.apple.symbolichotkeys" as CFString) as? [String: Any]
        return areControlArrow(all ?? [:])
    }

    /// The decision, over plain values so it can be tested without defaults.
    static func areControlArrow(_ all: [String: Any]) -> Bool {
        [("79", 123), ("81", 124)].allSatisfy { id, arrow in
            guard let entry = all[id] as? [String: Any] else { return true }
            if let enabled = entry["enabled"] as? Bool, !enabled { return false }
            guard let value = entry["value"] as? [String: Any],
                  let parameters = value["parameters"] as? [Int] else { return true }
            return parameters.count >= 3 && parameters[1] == arrow
                && parameters[2] == controlArrowModifiers
        }
    }
}

/// The real input for `DesktopMover`: CGS reads, CGWindowList frames,
/// Accessibility hit-tests, and posted CGEvents.
final class MacroDesktopInput: DesktopMoveInput {
    private let element: (UInt32) -> AXUIElement?
    private let cancel: () -> Bool
    private let tick: () -> Void
    private let source = CGEventSource(stateID: .hidSystemState)

    /// While a session holds the mouse detached, a move must not re-attach it
    /// on its way out — the user's mouse would be live again between moves.
    private let keepDetached: Bool

    init(element: @escaping (UInt32) -> AXUIElement?,
         cancel: @escaping () -> Bool = { false }, tick: @escaping () -> Void = {},
         keepDetached: Bool = false) {
        self.element = element
        self.cancel = cancel
        self.tick = tick
        self.keepDetached = keepDetached
    }

    func cancelRequested() -> Bool { cancel() }

    /// Every event goes out stamped, so `InputLock` lets it through while it
    /// swallows the user's own input.
    private func send(_ event: CGEvent?) {
        guard let event else { return }
        event.setIntegerValueField(.eventSourceUserData, value: InputLock.marker)
        event.post(tap: .cghidEventTap)
    }

    func userSpaces(display: String) -> [UInt64] { CGSSPI.userSpaceOrdinals()[display] ?? [] }
    func allSpaces(display: String) -> [UInt64] { CGSSPI.allSpaces()[display] ?? [] }
    /// Seconds to let a direct switch settle. 0.8 everywhere but a move's own
    /// jumps (`MoveTiming.afterJump`): adding a desktop and the closing trip
    /// home failed at 0.25 ("+ was clicked but no desktop was added").
    var jumpSettle = 0.8
    func jump(to space: UInt64, display: String) {
        CGSSPI.setCurrentSpace(space, onDisplay: display)
        wait(jumpSettle)
    }
    func currentSpace(display: String) -> UInt64? { CGSSPI.currentSpace(onDisplay: display) }
    func spaces(ofWindow id: UInt32) -> [UInt64] { CGSSPI.spaces(for: [id]) }

    private func info(_ id: UInt32) -> [String: Any]? {
        (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]])?.first
    }

    func frame(ofWindow id: UInt32) -> Rect? {
        guard let bounds = info(id)?[kCGWindowBounds as String] as? [String: Double],
              let x = bounds["X"], let y = bounds["Y"],
              let w = bounds["Width"], let h = bounds["Height"] else { return nil }
        return Rect(x: x, y: y, width: w, height: h)
    }

    /// Window-sized windows of the same process, on every desktop.
    ///
    /// Only real windows count. Measured: dragging over Chrome's tab
    /// strip makes it open a 365x89 tab hover card, a layer-0 window of its own,
    /// which counted as "a new window appeared" and failed a move that had
    /// worked. A torn-off tab becomes a full window, so size separates them.
    func windowCount(sameAppAs id: UInt32) -> Int? {
        guard let pid = info(id)?[kCGWindowOwnerPID as String] as? Int32,
              let all = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements],
                                                   kCGNullWindowID) as? [[String: Any]] else { return nil }
        return all.filter { window in
            guard (window[kCGWindowOwnerPID as String] as? Int32) == pid,
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Double] else { return false }
            return TearOff.isWindowSized(width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
        }.count
    }

    func setPosition(window id: UInt32, to point: Point) {
        guard let element = element(id) else { return }
        var origin = CGPoint(x: point.x, y: point.y)
        if let value = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
        }
    }

    func raise(window id: UInt32) {
        if let pid = info(id)?[kCGWindowOwnerPID as String] as? Int32,
           !CGSSPI.bringToFront(pid: pid, windowID: id) {
            NSRunningApplication(processIdentifier: pid)?.activate()
        }
        if let element = element(id) {
            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        }
    }

    /// Where a Chrome window can be pressed (`TabStrip`); nil for any other
    /// app. An exact match: the web apps Chrome installs have no tabs, and
    /// bundle IDs of their own.
    private func besideTheTabs(window id: UInt32, frame: Rect) -> [Point]? {
        let pid = info(id)?[kCGWindowOwnerPID as String] as? Int32
        guard pid.flatMap({ NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }) == ChromeProfiles.bundleID
        else { return nil }
        return element(id).map { TabStrip.freePoints(TabStrip.items(of: $0, frame: frame), window: frame) } ?? []
    }

    /// The app on top of the middle of the window's title strip, when it is
    /// not the window's own — so a refusal can say what is in the way. Chrome
    /// is looked at where it can be pressed: with many tabs that is in the top
    /// right corner, right under a notification banner.
    func whatCovers(window id: UInt32, frame: Rect) -> String? {
        let middle = Point(x: frame.x + frame.width / 2, y: frame.y + 10)
        guard let look = besideTheTabs(window: id, frame: frame).map(\.first) ?? middle else { return nil }
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(look.x), Float(look.y),
                                               &hit) == .success, let hit else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(hit, &pid) == .success,
              pid != (info(id)?[kCGWindowOwnerPID as String] as? Int32), pid != getpid() else { return nil }
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "another app"
        return name == "Notification Center" ? "a notification banner — dismiss it" : name
    }

    func grabCandidates(window id: UInt32, frame: Rect) -> [Point] {
        let systemWide = AXUIElementCreateSystemWide()
        let me = getpid()
        let targetPID = info(id)?[kCGWindowOwnerPID as String] as? Int32
        let targetApp = targetPID.map(AXUIElementCreateApplication)
        var samples: [GrabPoints.Sample] = []
        for point in besideTheTabs(window: id, frame: frame) ?? GrabPoints.probePoints(in: frame) {
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit) == .success,
                  var hit else { continue }
            // Premove's own countdown panel sits top-right and lets clicks
            // through, so a point under it is still pressable: look at what the
            // target app has there instead. Anything else on top (a
            // notification banner, measured over a Stickies note) is NOT
            // click-through, and the point stays refused.
            var pid: pid_t = 0
            if AXUIElementGetPid(hit, &pid) == .success, pid == me, let targetApp {
                var under: AXUIElement?
                guard AXUIElementCopyElementAtPosition(targetApp, Float(point.x), Float(point.y), &under) == .success,
                      let under else { continue }
                hit = under
            }
            let role = AXWindowSource.stringAttribute(hit, kAXRoleAttribute as String) ?? ""
            samples.append(.init(point: point, role: role, ownedByWindow: owner(of: hit, role: role) == id,
                                 insideWebArea: Self.insideWebArea(hit),
                                 width: AXWindowSource.frame(of: hit)?.width))
        }
        return GrabPoints.rank(samples)
    }

    /// Whether a WebArea is among the element's ancestors (`GrabPoints`).
    /// Measured: Claude's top strip is a toolbar 12 groups inside
    /// its web area; cmux's a group straight under its window.
    static func insideWebArea(_ element: AXUIElement) -> Bool {
        var current = element
        for _ in 0..<40 {
            if AXWindowSource.stringAttribute(current, kAXRoleAttribute as String) == "AXWebArea" { return true }
            var parent: AnyObject?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parent) == .success,
                  let parent, CFGetTypeID(parent) == AXUIElementGetTypeID() else { return false }
            current = parent as! AXUIElement
        }
        return false
    }

    /// The window an element belongs to. Doubles as the occlusion check: a
    /// point covered by another window hit-tests to that window instead.
    private func owner(of hit: AXUIElement, role: String) -> UInt32? {
        var window: AXUIElement? = role == kAXWindowRole as String ? hit : nil
        if window == nil {
            var value: AnyObject?
            if AXUIElementCopyAttributeValue(hit, kAXWindowAttribute as CFString, &value) == .success,
               let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
                window = (value as! AXUIElement)
            }
        }
        return window.flatMap { CGSSPI.windowID(for: $0) }
    }

    func pressSwitch(right: Bool) { pressControlArrow(right ? 124 : 123) }

    /// Set once a control+digit switched nothing (the shortcuts are off):
    /// the rest of this process steps with control-arrow.
    nonisolated(unsafe) private static var shortcutJumpsFailed = false
    /// Key codes of the digits 1–9 on the main keyboard.
    private static let digitKeys: [CGKeyCode] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    /// One display only: how "Desktop N" counts across two displays is not
    /// measured. Desktops 1–9 only: the shortcuts stop there.
    func canJumpByShortcut(toOrdinal ordinal: Int, display: String) -> Bool {
        Self.jumpsByShortcut(toOrdinal: ordinal)
    }

    /// The mover's rule, also asked by the countdown (`willBeginMoves`).
    static func jumpsByShortcut(toOrdinal ordinal: Int) -> Bool {
        !shortcutJumpsFailed && (1...9).contains(ordinal) && CGSSPI.userSpaceOrdinals().count == 1
    }

    /// Control down, the digit, control up — the control release matters:
    /// measured, leaving it out leaves control "held",
    /// and the next drag was refused (`modifierKeysHeld`).
    func pressJump(toOrdinal ordinal: Int, display: String) {
        guard (1...9).contains(ordinal) else { return }
        let control = CGEvent(keyboardEventSource: source, virtualKey: 59, keyDown: true)
        control?.type = .flagsChanged
        control?.flags = .maskControl
        send(control)
        usleep(50_000)
        for down in [true, false] {
            let key = CGEvent(keyboardEventSource: source, virtualKey: Self.digitKeys[ordinal - 1], keyDown: down)
            key?.flags = .maskControl
            send(key)
            usleep(50_000)
        }
        let release = CGEvent(keyboardEventSource: source, virtualKey: 59, keyDown: false)
        release?.type = .flagsChanged
        release?.flags = []
        send(release)
    }

    func jumpByShortcutFailed() { Self.shortcutJumpsFailed = true }

    /// Control + an arrow key, as a keyboard sends it. A hardware arrow key
    /// carries Fn and numeric-pad, and the Mission Control shortcuts match on
    /// them: with .maskControl alone nothing happens.
    func pressControlArrow(_ arrow: CGKeyCode) {
        let control = CGEvent(keyboardEventSource: source, virtualKey: 59, keyDown: true)
        control?.type = .flagsChanged
        control?.flags = .maskControl
        send(control)
        usleep(50_000)
        for down in [true, false] {
            let key = CGEvent(keyboardEventSource: source, virtualKey: arrow, keyDown: down)
            key?.flags = [.maskControl, .maskSecondaryFn, .maskNumericPad]
            send(key)
            usleep(50_000)
        }
        let release = CGEvent(keyboardEventSource: source, virtualKey: 59, keyDown: false)
        release?.type = .flagsChanged
        release?.flags = []
        send(release)
    }

    func pressKey(_ code: CGKeyCode, flags: CGEventFlags = []) {
        for down in [true, false] {
            let key = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            if !flags.isEmpty { key?.flags = flags }
            send(key)
            usleep(50_000)
        }
    }

    func click(_ point: Point) {
        post(.leftMouseDown, point)
        usleep(80_000)
        post(.leftMouseUp, point)
    }

    func hover(_ point: Point) {
        warpCursor(point)
        post(.mouseMoved, point)
    }

    private func post(_ type: CGEventType, _ point: Point) {
        send(CGEvent(mouseEventSource: source, mouseType: type,
                     mouseCursorPosition: CGPoint(x: point.x, y: point.y), mouseButton: .left))
    }
    func mouseDown(_ point: Point) { post(.leftMouseDown, point); usleep(80_000) }
    func mouseDrag(_ point: Point) { post(.leftMouseDragged, point); usleep(20_000) }
    func mouseUp(_ point: Point) { post(.leftMouseUp, point); usleep(50_000) }

    func cursor() -> Point {
        let location = CGEvent(source: nil)?.location ?? .zero
        return Point(x: location.x, y: location.y)
    }
    func warpCursor(_ point: Point) {
        CGWarpMouseCursorPosition(CGPoint(x: point.x, y: point.y))
        usleep(50_000)
    }
    func setPhysicalMouseDetached(_ detached: Bool) {
        if !detached && keepDetached { return }
        // After the user's Esc the mouse is theirs: never take it again.
        if detached && cancel() { return }
        CGAssociateMouseAndMouseCursorPosition(detached ? 0 : 1)
    }
    func modifierKeysHeld() -> Bool {
        !CGEventSource.flagsState(.hidSystemState)
            .intersection([.maskCommand, .maskAlternate, .maskShift, .maskControl]).isEmpty
    }
    /// On the main thread (the CLI), the run loop is pumped rather than slept,
    /// so the countdown panel can redraw; elsewhere (the menu bar app runs
    /// restores on a background queue) it sleeps and the panel draws itself.
    func wait(_ seconds: Double) {
        tick()
        if Thread.isMainThread {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        } else {
            usleep(useconds_t(seconds * 1_000_000))
        }
    }
}

extension MacroDesktopInput: WholeAppInput {
    /// Read from the whole list: a minimized window is not in it when asked
    /// about alone.
    static func windowRows() -> [[String: Any]] {
        (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    }

    func owner(of id: UInt32) -> pid_t? { Self.owner(of: id, in: Self.windowRows()) }

    private static func owner(of id: UInt32, in rows: [[String: Any]]) -> pid_t? {
        rows.first { ($0[kCGWindowNumber as String] as? UInt32) == id }?[kCGWindowOwnerPID as String] as? Int32
    }

    func desktopsOfAppWindows(owning id: UInt32) -> [UInt32: [UInt64]]? {
        let rows = Self.windowRows()
        return Self.owner(of: id, in: rows).map { Self.desktops(ofWindowsOf: $0, in: rows) }
    }

    /// The window-sized windows of a process that are on any space, with the
    /// spaces of each.
    static func desktops(ofWindowsOf pid: pid_t, in rows: [[String: Any]]) -> [UInt32: [UInt64]] {
        var out: [UInt32: [UInt64]] = [:]
        for row in rows {
            guard (row[kCGWindowOwnerPID as String] as? Int32) == pid, (row[kCGWindowLayer as String] as? Int) == 0,
                  let window = row[kCGWindowNumber as String] as? UInt32,
                  let bounds = row[kCGWindowBounds as String] as? [String: Double],
                  TearOff.isWindowSized(width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0) else { continue }
            let on = CGSSPI.spaces(for: [window])
            if !on.isEmpty { out[window] = on }
        }
        return out
    }

    func assignApp(owning id: UInt32, to space: UInt64) {
        if let pid = owner(of: id) { CGSSPI.assignApp(pid: pid, to: space) }
    }
}

/// Adds a desktop the way a person does: open Mission Control, hover its top
/// bar until it expands, click "+".
///
/// Measured on macOS 27.0, one 1710x1112 display: the Dock exposes
/// NOTHING of Mission Control to Accessibility, so the button cannot be found
/// or pressed by AX. The "+" only appears once the bar expands, and then sits
/// 26pt in from the right edge and 126pt down. Clicking where it sits before
/// the bar expands (38pt down) does nothing. The geometry is measured, not
/// derived, so every add is confirmed by the desktop count going up by one.
enum MissionControlDesktop {
    /// Symbolic hotkey 32 is "Mission Control"; default control-up.
    static func isShortcutControlUp() -> Bool {
        let all = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString,
                                            "com.apple.symbolichotkeys" as CFString) as? [String: Any]
        return isShortcutControlUp(all ?? [:])
    }

    static func isShortcutControlUp(_ all: [String: Any]) -> Bool {
        guard let entry = all["32"] as? [String: Any] else { return true }
        if let enabled = entry["enabled"] as? Bool, !enabled { return false }
        guard let value = entry["value"] as? [String: Any],
              let parameters = value["parameters"] as? [Int] else { return true }
        return parameters.count >= 3 && parameters[1] == 126
            && parameters[2] == SpaceSwitchHotkeys.controlArrowModifiers
    }

    /// Adds a desktop on `displayUUID` — any display, not only the main one.
    /// The "+" is found in a screenshot of the display's corner rather than at
    /// a fixed spot (see `PlusFinder`), looked for again once the pointer rests
    /// on it, and clicked only if both looks agree. Confirmed by that
    /// display's desktop count, never by the click.
    static func add(onDisplay displayUUID: String, input: MacroDesktopInput) throws {
        guard let display = displayID(forUUID: displayUUID) else {
            throw DesktopMoveError("that display is not connected")
        }
        let before = CGSSPI.userSpaceOrdinals()[displayUUID]?.count ?? 0
        let screen = CGDisplayBounds(display)
        let cursorStart = input.cursor()
        input.setPhysicalMouseDetached(true)
        defer {
            input.warpCursor(cursorStart)
            input.setPhysicalMouseDetached(false)
        }

        input.pressControlArrow(126)                       // open Mission Control
        input.wait(2.0)
        input.hover(Point(x: screen.maxX - 30, y: screen.minY + 10))   // expand this display's strip
        input.wait(2.0)
        let plus: Point
        if let seen = PlusFinder.locate(onDisplayBounds: screen) {
            let first = Point(x: Double(seen.x), y: Double(seen.y))
            input.hover(first)
            input.wait(0.5)
            guard let again = PlusFinder.locate(onDisplayBounds: screen),
                  abs(Double(again.x) - first.x) <= 4, abs(Double(again.y) - first.y) <= 4 else {
                input.pressKey(53)
                throw DesktopMoveError("Mission Control's + moved while the pointer went to it; nothing was clicked")
            }
            plus = Point(x: Double(again.x), y: Double(again.y))
        } else if displayUUID == mainDisplayUUID() {
            // No screenshot (Screen Recording off): the spot measured with a
            // MacBook's own screen as the main display.
            plus = Point(x: screen.maxX - 26, y: screen.minY + 126)
            input.hover(plus)
            input.wait(0.5)
        } else {
            input.pressKey(53)
            throw DesktopMoveError("Mission Control's + could not be found on that display "
                                 + "(Premove needs Screen Recording to look for it)")
        }
        if input.cancelRequested() {
            input.pressKey(53)
            throw DesktopMoveError.cancelled
        }
        input.click(plus)

        var added = false
        for _ in 0..<20 {
            input.wait(0.1)
            if (CGSSPI.userSpaceOrdinals()[displayUUID]?.count ?? 0) == before + 1 { added = true; break }
        }
        input.pressKey(53)                                 // close Mission Control
        input.wait(0.8)
        guard added else {
            throw DesktopMoveError("Mission Control's + was clicked but no desktop was added")
        }
    }

    static func displayID(forUUID uuid: String) -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first { id in
            guard let ref = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return false }
            return (CFUUIDCreateString(nil, ref) as String) == uuid
        }
    }

    static func mainDisplayUUID() -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(CGMainDisplayID())?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

/// What counts as a window when looking for a torn-off tab.
enum TearOff {
    static func isWindowSized(width: Double, height: Double) -> Bool { width >= 200 && height >= 150 }
}

/// Where to try grabbing a window, decided over plain values.
enum GrabPoints {
    struct Sample: Equatable {
        let point: Point
        let role: String
        let ownedByWindow: Bool
        /// Has a WebArea among its Accessibility ancestors: page content in
        /// Chrome or an Electron app, where a press is a click.
        var insideWebArea = false
        /// How wide the element there is; nil when it could not be read.
        var width: Double?
    }

    /// A narrower image is an icon, not a background. cmux has its folder's in
    /// the title (18pt): pulling it drags the folder. That drag is still going
    /// when the window is grabbed, and the window stays behind when the
    /// desktop changes.
    static let widestIcon = 100.0

    /// Safe to press and hold, safest first. "AXImage": 1Password 7's whole
    /// title strip is a background image (measured). "AXGroup" late: Chrome
    /// and Electron report their whole strip as one, tabs included.
    static let safeRoles = ["AXWindow", "AXStaticText", "AXToolbar", "AXImage", "AXGroup", "AXSplitGroup"]

    /// Never pressed, whatever else fails: pressing these does something.
    static let controlRoles: Set<String> = [
        "AXButton", "AXRadioButton", "AXCheckBox", "AXPopUpButton", "AXMenuButton", "AXMenuItem",
        "AXMenuBar", "AXMenuBarItem", "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox",
        "AXSecureTextField", "AXLink", "AXWebArea", "AXSlider", "AXIncrementor", "AXColorWell",
        "AXDisclosureTriangle", "AXTab", "AXTabGroup", "AXScrollArea", "AXScrollBar", "AXSegmentedControl",
        "AXSwitch", "AXStepper", "AXDateField", "AXTable", "AXOutline", "AXList", "AXCell", "AXRow",
    ]

    /// The title strip, centre outwards, clear of the traffic lights (~70pt).
    /// Denser than it was: a window can be draggable in only a few places,
    /// and trying more of them costs well under a second each.
    static func probePoints(in frame: Rect) -> [Point] {
        let fractions = [0.5, 0.4, 0.6, 0.3, 0.7, 0.2, 0.8, 0.15, 0.85, 0.1, 0.9]
        var points: [Point] = []
        for dy in [5.0, 10.0, 16.0, 22.0] {
            for f in fractions {
                let x = frame.x + frame.width * f
                guard x > frame.x + 70, x < frame.maxX - 30 else { continue }
                points.append(Point(x: x, y: frame.y + dy))
            }
        }
        return points
    }

    /// Safe roles first (in safety order), then anything that is not a
    /// control — tried last, because the follow check and the pull-back make a
    /// press that does not drag harmless, but a control would act on it.
    static func rank(_ samples: [Sample]) -> [Point] {
        samples.enumerated()
            .compactMap { index, sample -> (Int, Int, Point)? in
                guard sample.ownedByWindow, !sample.insideWebArea, !controlRoles.contains(sample.role) else { return nil }
                if sample.role == "AXImage", (sample.width ?? 0) <= widestIcon { return nil }
                let tier = safeRoles.firstIndex(of: sample.role) ?? safeRoles.count
                return (tier, index, sample.point)
            }
            .sorted { ($0.0, $0.1) < ($1.0, $1.1) }
            .map(\.2)
    }
}

enum AXLookup {
    /// The AX element for a window id, looked up in its owner's window list.
    static func axWindow(_ id: UInt32) -> AXUIElement? {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]])?.first,
              let pid = info[kCGWindowOwnerPID as String] as? Int32 else { return nil }
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        return windows.first { CGSSPI.windowID(for: $0) == id }
    }
}
