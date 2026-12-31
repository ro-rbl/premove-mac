import Foundation
import ApplicationServices
import PremoveKit

/// Brings a display's desktops to the front, one at a time, and says which one
/// is showing.
///
/// A protocol rather than direct CGS calls so the walk's decisions — the order,
/// the return, what happens when a switch does not land — can be tested without
/// throwing the machine's screen around.
public protocol DesktopSwitching: Sendable {
    /// The display's user desktops, in on-screen order. Empty when the SPI is
    /// unavailable, which the caller must treat as "cannot walk", never as
    /// "no desktops".
    func userSpaces(onDisplay uuid: String) -> [UInt64]
    func currentSpace(onDisplay uuid: String) -> UInt64?
    /// `false` only when the call could not be attempted. A `true` means the
    /// request was made, NOT that it took effect — the SPI returns void, so the
    /// caller must read back.
    @discardableResult
    func setCurrentSpace(_ space: UInt64, onDisplay uuid: String) -> Bool
    /// Brings the user back to `space` at the end of a walk through the Dock's
    /// real transition, which clears the other desktops' windows a direct
    /// switch can leave drawn (`HomeTransition`). The walk reads back after it
    /// and switches directly if this did not land.
    func returnHome(_ space: UInt64, onDisplay uuid: String)
}

extension DesktopSwitching {
    /// Direct, by default: fakes and anything without real input.
    public func returnHome(_ space: UInt64, onDisplay uuid: String) {
        setCurrentSpace(space, onDisplay: uuid)
    }
}

public struct CGSDesktopSwitcher: DesktopSwitching {
    public init() {}
    public func userSpaces(onDisplay uuid: String) -> [UInt64] {
        CGSSPI.userSpaceOrdinals()[uuid] ?? []
    }
    public func currentSpace(onDisplay uuid: String) -> UInt64? {
        CGSSPI.currentSpace(onDisplay: uuid)
    }
    @discardableResult
    public func setCurrentSpace(_ space: UInt64, onDisplay uuid: String) -> Bool {
        CGSSPI.setCurrentSpace(space, onDisplay: uuid)
    }
    public func returnHome(_ space: UInt64, onDisplay uuid: String) {
        // Posting keys needs the permission; without it, the direct switch.
        guard CGPreflightPostEventAccess() else { CGSSPI.setCurrentSpace(space, onDisplay: uuid); return }
        DragSpacesProvider.arriveHome(space, display: uuid, input: MacroDesktopInput(element: { _ in nil }))
    }
}

/// Scans every desktop, not just the one on screen.
///
/// Accessibility enumerates only the desktop currently showing. Measured:
/// Terminal had five windows on desktop 2 and AX reported it as
/// having none, while the window server listed all five — so `record` captured
/// 6 of 13 windows and called it a layout. The only way to see the rest is to
/// bring each desktop to the front and look, which `CGSManagedDisplaySetCurrentSpace`
/// makes possible at about 0.8s per switch.
///
/// This is a `WindowScanning` itself, so anything that scans can be handed one
/// of these instead and is otherwise unchanged.
///
/// With several displays the walk is planned per display and the rounds are
/// interleaved so one scan covers them all. The interleaving is covered by
/// tests with two fake displays; it has had little use on real ones.
public final class AllDesktopsScanner: WindowScanning {

    private let source: any WindowScanning
    private let switcher: any DesktopSwitching
    private let settle: (TimeInterval) -> Void
    /// How long to let the switch animation finish after the read-back already
    /// agrees. The read-back can report the new space while the transition is
    /// still running, and scanning mid-transition is how you get a desktop's
    /// windows attributed to the one before it.
    private let settleSeconds: TimeInterval
    /// Bounded by attempts rather than by wall-clock, so a test driving `settle`
    /// as a no-op finishes instantly instead of spinning on the clock.
    private let readBackAttempts: Int
    private let readBackInterval: TimeInterval
    /// The user's Esc. Checked between desktops, or Esc would seem to do nothing
    /// for the whole scan.
    private let cancelled: () -> Bool

    /// Finder window id → folder, read once per walk (it covers every
    /// desktop). Empty in tests, so no test sends Finder an Apple Event.
    private let folders: () -> [UInt32: String]
    /// The window server's ids for these apps' windows that are NOT on
    /// screen — on another desktop. A window on screen that Accessibility
    /// cannot read yet is not a reason to walk: walking will not read it
    /// either (measured: right after launching, Chess and Terminal
    /// each listed 0 windows over AX, and both quick looks fell back to 20s
    /// and 45s walks for nothing).
    private let appWindows: (Set<String>) -> Set<UInt32>
    /// Every window id the window server lists now.
    private let existingWindows: () -> Set<UInt32>
    /// The windows on desktops not on screen, as the window list shows them
    /// (`QuickSnapshot.windowsOnOtherDesktops`). Empty by default and in tests.
    private let windowList: (DisplayFingerprint) -> [LiveWindow]
    /// Whether the window list carries titles (Screen Recording). False by
    /// default, which keeps `quickScan` walking.
    private let titlesReadable: () -> Bool
    /// Whether the window server lists a Finder window. True starts Finder's
    /// folders alongside the first look's Accessibility reads (`firstLook`).
    /// False by default and in tests: the folders are then read afterwards,
    /// and only if a Finder window was read.
    private let finderListed: () -> Bool
    /// For window-list windows: which are minimized, where the window server
    /// can say (`QuickSnapshot.minimizedState`). Ids it leaves out stay
    /// `minimizedUnknown`. Says nothing by default and in tests.
    private let minimizedNow: ([UInt32]) -> [UInt32: Bool]

    public init(source: any WindowScanning,
                switcher: any DesktopSwitching,
                settle: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
                settleSeconds: TimeInterval = 0.45,
                readBackAttempts: Int = 20,
                readBackInterval: TimeInterval = 0.1,
                cancelled: @escaping () -> Bool = { false },
                folders: @escaping () -> [UInt32: String] = { [:] },
                appWindows: @escaping (Set<String>) -> Set<UInt32> = AllDesktopsScanner.offScreenWindowServerIDs(of:),
                existingWindows: @escaping () -> Set<UInt32> = AllDesktopsScanner.allWindowServerIDs,
                windowList: @escaping (DisplayFingerprint) -> [LiveWindow] = { _ in [] },
                titlesReadable: @escaping () -> Bool = { false },
                finderListed: @escaping () -> Bool = { false },
                minimizedNow: @escaping ([UInt32]) -> [UInt32: Bool] = { _ in [:] }) {
        self.finderListed = finderListed
        self.minimizedNow = minimizedNow
        self.windowList = windowList
        self.titlesReadable = titlesReadable
        self.cancelled = cancelled
        self.folders = folders
        self.appWindows = appWindows
        self.existingWindows = existingWindows
        self.source = source
        self.switcher = switcher
        self.settle = settle
        self.settleSeconds = settleSeconds
        self.readBackAttempts = readBackAttempts
        self.readBackInterval = readBackInterval
    }

    /// CGWindowID -> AX handle, accumulated ACROSS the whole walk.
    ///
    /// `AXWindowSource` rebuilds its own table on every scan, so after a walk it
    /// holds handles for the desktop the walk finished on and nothing else. That
    /// is fine for reading, and fatal for placing: every earlier desktop's
    /// windows would be unplaceable, which is exactly the layout restore exists
    /// to fix. Keeping them here is what makes a walk-once-then-place restore
    /// possible — measured: a window can be read AND written through a handle
    /// captured on another desktop.
    private var handles: [UInt32: AXUIElement] = [:]

    /// Falls back to the source so a caller that never walked still works.
    /// Never invents a handle for a window no scan saw — that write would land
    /// on whatever owns that id now.
    public func element(for windowID: UInt32) -> AXUIElement? {
        handles[windowID] ?? source.element(for: windowID)
    }

    /// Reads only the desktop on screen and folds it into `previous`, unless a
    /// changed app has a window neither reading saw — then walks everything.
    public func rescan(after previous: AXWindowSource.Scan, changedApps: Set<String>,
                       fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan {
        guard previous.fingerprint.id == fingerprint.id else { return try scan(fingerprint: fingerprint) }
        let visible = try source.scan(fingerprint: fingerprint)
        if QuickRescan.needsFullWalk(changedAppWindows: appWindows(changedApps),
                                     previous: previous.windows, visible: visible.windows) {
            PhaseTrace.line("    a launched app opened a window on another desktop: walking them all")
            return try scan(fingerprint: fingerprint)
        }
        // Added to, not replaced: the earlier walk's handles still reach the
        // windows on the other desktops.
        for window in visible.windows {
            if let element = source.element(for: window.id) { handles[window.id] = element }
        }
        var windows = QuickRescan.merge(previous: previous.windows, visible: visible.windows,
                                        existing: existingWindows())
        if changedApps.contains(FinderFolders.bundleID) {
            windows = FinderFolders.fill(windows, folders: folders())
        }
        var skipped = previous.skipped
        for skip in visible.skipped where !skipped.contains(skip) { skipped.append(skip) }
        var limitations = previous.limitations
        for note in visible.limitations where !limitations.contains(note) { limitations.append(note) }
        var result = AXWindowSource.Scan(fingerprint: fingerprint, windows: windows,
                                         skipped: skipped, limitations: limitations)
        // Still the first look's other desktops, minus any window read now.
        result.otherDesktopsFromWindowList = previous.otherDesktopsFromWindowList
        result.windowListOnly = previous.windowListOnly
            .subtracting(visible.windows.map(\.id)).intersection(windows.map(\.id))
        return result
    }

    /// The first look of a restore: the desktops on screen over Accessibility,
    /// every other desktop from the window list. No desktop is switched.
    ///
    /// Traced: the walk of every desktop before a restore took
    /// 7.6–8.7s of an 11.4s restore, and a window already where the layout
    /// has it needs no handle. The executor walks later only if an action
    /// needs a handle for a window this did not read (`SkippedWalk`), or if
    /// it is about to open windows for an app the window list may not have
    /// shown in full.
    ///
    /// Every desktop's windows with no desktop switching, as complete as a
    /// walk's, for record, verify and dry-run: the desktop on
    /// screen read as usual, the others over Accessibility through remote
    /// tokens. Walks (`scan`) when that cannot be complete: tokens not
    /// available, or a window the window list selects on another desktop that
    /// was neither read nor found hidden from Accessibility. Unlike
    /// `quickScan` it never takes a window from the window list.
    ///
    /// A window not shown to Accessibility is reported as such, not as an app
    /// that hid windows: a walk never flags those (Wispr Flow's ordered-out
    /// main window), and a layout that marks an app unreadable leaves all its
    /// windows alone. Windows under the window list's 200x150 on another
    /// desktop are not read; a walk records a few (a 34x31 Xcode helper, say),
    /// and restores never read them either.
    public func scanWithoutWalking(fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan {
        let hasOtherDesktops = fingerprint.displays.contains { switcher.userSpaces(onDisplay: $0.uuid).count > 1 }
        guard hasOtherDesktops else { return try scan(fingerprint: fingerprint) }
        let look = try firstLook(fingerprint)
        guard let tokenRead = look.tokens else {
            PhaseTrace.line("    Accessibility tokens are not available here: walking every desktop")
            return try scan(fingerprint: fingerprint)
        }
        let tokenHandles = tokenRead.handles
        let fromTokens = tokenRead.windows.filter { tokenHandles[$0.id] != nil }
        let reached = Set(fromTokens.map(\.id))
        let hidden = tokenRead.notShownToAccessibility
        let listed = windowList(fingerprint)
        let missed = listed.filter { !reached.contains($0.id) && !hidden.contains($0.id) }
        guard missed.isEmpty else {
            let apps = Set(missed.map(\.appName)).sorted().joined(separator: ", ")
            PhaseTrace.line("    walking: \(missed.count) window(s) on other desktops not read through Accessibility (\(apps))")
            return try scan(fingerprint: fingerprint)
        }
        let notShown = listed.filter { hidden.contains($0.id) }.map { window in
            AXWindowSource.SkippedWindow(appName: window.appName, bundleID: window.bundleID,
                                         reason: .notShownToAccessibility,
                                         detail: "a window on desktop \(window.spaceOrdinalOnDisplay.map(String.init) ?? "?")")
        }
        PhaseTrace.line("    \(fromTokens.count) window(s) read there, \(notShown.count) not shown to Accessibility")
        handles = tokenHandles
        let visible = look.visible
        for window in visible.windows {
            if let element = source.element(for: window.id) { handles[window.id] = element }
        }
        let read = Set(visible.windows.map(\.id))
        let merged = DesktopScanMerge.merge([visible.windows, fromTokens.filter { !read.contains($0.id) }])
        let finder = finderFolders(for: merged, early: look.folders)
        return AXWindowSource.Scan(fingerprint: fingerprint, windows: FinderFolders.fill(merged, folders: finder),
                                   skipped: visible.skipped + notShown, limitations: visible.limitations)
    }

    /// The other desktops are read over Accessibility through remote tokens
    /// (`readOtherDesktops`, measured: every window a walk saw,
    /// same titles and frames, 0.67–2.85s). A window the tokens did not reach
    /// comes from the window list instead, and for those this walks as before
    /// when titles cannot be read, or when one of an app in `layout` has a
    /// title the layout does not know (`SkippedWalk.titlesTheLayoutDoesNotKnow`:
    /// Chrome's never match). The matcher pairs windows by title; without
    /// matching titles two swapped windows of one app look in place. The
    /// desktop on screen is read alongside the tokens (`firstLook`), so a
    /// restore that walks has read it once for nothing (~0.35s, next to a
    /// walk's seconds).
    public func quickScan(fingerprint: DisplayFingerprint, layout: [WindowRecord]) throws -> AXWindowSource.Scan {
        let hasOtherDesktops = fingerprint.displays.contains { switcher.userSpaces(onDisplay: $0.uuid).count > 1 }
        guard hasOtherDesktops else { return try scan(fingerprint: fingerprint) }
        let look = try firstLook(fingerprint)
        let tokenRead = look.tokens
        // Only windows it can act through count as read.
        let tokenHandles = tokenRead?.handles ?? [:]
        let fromTokens = (tokenRead?.windows ?? []).filter { tokenHandles[$0.id] != nil }
        let reached = Set(fromTokens.map(\.id))
        // Not shown to Accessibility at all: a walk would not list them either.
        let invisible = tokenRead?.notShownToAccessibility ?? []
        let allListed = windowList(fingerprint)
        let listed = allListed.filter { !reached.contains($0.id) && !invisible.contains($0.id) }
        // Its app counts as one that did not show all its windows, as a walk
        // reports it: a window it still has looks missing, and opening it
        // again could make a duplicate (Fusion's main window had
        // no window id, and a walk finds nothing more).
        let notShown = allListed.filter { invisible.contains($0.id) }.map { window in
            AXWindowSource.SkippedWindow(appName: window.appName, bundleID: window.bundleID,
                                         reason: .axListedFewerThanCGWindowList,
                                         detail: "a window on desktop \(window.spaceOrdinalOnDisplay.map(String.init) ?? "?") "
                                               + "is not shown to Accessibility")
        }
        if tokenRead != nil {
            PhaseTrace.line("    \(fromTokens.count) window(s) read there, \(invisible.count) not shown to Accessibility; "
                          + "\(listed.count) left to the window list")
        }
        if !listed.isEmpty {
            guard titlesReadable() else {
                PhaseTrace.line("    window titles cannot be read (no Screen Recording): walking every desktop")
                return try scan(fingerprint: fingerprint)
            }
            let unknown = SkippedWalk.titlesTheLayoutDoesNotKnow(listed, layout: layout)
            guard unknown.isEmpty else {
                let apps = Set(unknown.map(\.appName)).sorted().joined(separator: ", ")
                PhaseTrace.line("    walking: \(unknown.count) window-list title(s) the layout does not know (\(apps))")
                return try scan(fingerprint: fingerprint)
            }
        }
        handles = tokenHandles
        let visible = look.visible
        for window in visible.windows {
            if let element = source.element(for: window.id) { handles[window.id] = element }
        }
        let read = Set(visible.windows.map(\.id))
        let fromList = listed.filter { !read.contains($0.id) }
        let minimized = fromList.isEmpty ? [:] : minimizedNow(fromList.map(\.id))
        let others = fromList.map { window -> LiveWindow in
            var copy = window
            if let known = minimized[window.id] {
                copy.isMinimized = known
            } else {
                copy.minimizedUnknown = true
            }
            return copy
        }
        PhaseTrace.line("    \(others.count) window(s) on other desktops from the window list")
        let merged = DesktopScanMerge.merge([visible.windows, fromTokens.filter { !read.contains($0.id) }, others])
        let finder = finderFolders(for: merged, early: look.folders)
        var result = AXWindowSource.Scan(fingerprint: fingerprint,
                                         windows: FinderFolders.fill(merged, folders: finder),
                                         skipped: visible.skipped + notShown, limitations: visible.limitations)
        result.otherDesktopsFromWindowList = true
        result.windowListOnly = Set(others.map(\.id))
        return result
    }

    /// The first look's three reads, all at once: the other desktops through
    /// tokens, the desktop on screen, and Finder's folders if the window
    /// server lists a Finder window. One after another they took 0.30 +
    /// 0.35 + 0.22s (48 windows on 9 desktops).
    ///
    /// Nothing is decided until all three are done: a walk started while the
    /// desktop on screen is still being read would switch desktops under it.
    /// The token reading carries its own handles, because the read of the
    /// desktop on screen rebuilds the source's table meanwhile; that table is
    /// read only after both are done.
    private func firstLook(_ fingerprint: DisplayFingerprint) throws
        -> (tokens: OtherDesktopsReading?, visible: AXWindowSource.Scan, folders: [UInt32: String]?) {
        let (tokens, (visible, folders)) = try PhaseTrace.measure("  first look (three reads at once)") {
            try ParallelMap.both({
                try PhaseTrace.measure("  read other desktops through Accessibility") {
                    try source.readOtherDesktops(fingerprint: fingerprint)
                }
            }, {
                try ParallelMap.both({
                    try PhaseTrace.measure("  read the desktop on screen") { try source.scan(fingerprint: fingerprint) }
                }, {
                    finderListed() ? PhaseTrace.measure("  Finder folders") { self.folders() } : nil
                })
            })
        }
        return (tokens, visible, folders)
    }

    /// Finder's folders for `windows`: the first look's early read, or one
    /// now if it did not start one and a Finder window was read.
    private func finderFolders(for windows: [LiveWindow], early: [UInt32: String]?) -> [UInt32: String] {
        guard windows.contains(where: { $0.bundleID == FinderFolders.bundleID }) else { return [:] }
        return early ?? PhaseTrace.measure("  Finder folders") { folders() }
    }

    public static func offScreenWindowServerIDs(of bundleIDs: Set<String>) -> Set<UInt32> {
        let pids = Set(bundleIDs.flatMap { RunningApps.matching(bundleID: $0).map(\.processIdentifier) })
        guard !pids.isEmpty else { return [] }
        let all = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                   as? [[String: Any]]) ?? []
        return Set(all.compactMap { window -> UInt32? in
            guard let pid = window[kCGWindowOwnerPID as String] as? Int32, pids.contains(pid),
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  (window[kCGWindowIsOnscreen as String] as? Bool) != true,
                  let b = window[kCGWindowBounds as String] as? [String: Double],
                  TearOff.isWindowSized(width: b["Width"] ?? 0, height: b["Height"] ?? 0) else { return nil }
            guard let id = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  // On a desktop at all: an app's hidden helper window (Font
                  // Book keeps a window-sized one, measured) is off
                  // screen on no desktop, and walking will not find it either.
                  !CGSSPI.spaces(for: [id]).isEmpty else { return nil }
            return id
        })
    }

    public static func allWindowServerIDs() -> Set<UInt32> {
        let all = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                   as? [[String: Any]]) ?? []
        return Set(all.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
    }

    public func scan(fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan {
        let walks = fingerprint.displays.map { display in
            DesktopWalkPlanner.plan(displayUUID: display.uuid,
                                    userSpaces: switcher.userSpaces(onDisplay: display.uuid),
                                    currentSpace: switcher.currentSpace(onDisplay: display.uuid))
        }

        // Which displays we actually moved. Returning a display we never left
        // would issue a pointless switch — and on a one-desktop machine, the
        // common case, that is a visible flicker bought for nothing.
        var moved = Set<String>()
        defer {
            for walk in walks where moved.contains(walk.displayUUID) {
                guard let home = walk.returnTo else { continue }
                // Through the real transition, so the screen is left clean;
                // directly if that did not land.
                PhaseTrace.measure("  return home") { switcher.returnHome(home, onDisplay: walk.displayUUID) }
                if switcher.currentSpace(onDisplay: walk.displayUUID) != home {
                    PhaseTrace.line("    the real transition did not land: switching home directly")
                    _ = bringToFront(home, onDisplay: walk.displayUUID)
                } else {
                    PhaseTrace.line("    home through the real transition")
                }
            }
        }

        handles.removeAll()
        var perDesktop: [[LiveWindow]] = []
        var skipped: [AXWindowSource.SkippedWindow] = []
        var seenSkips = Set<AXWindowSource.SkippedWindow>()
        var limitations: [String] = []
        var seenLimitations = Set<String>()

        // One scan sees every display at once, so the displays' walks are
        // interleaved: in each round every display is moved to its next desktop,
        // and then a single scan covers all of them.
        let rounds = max(1, walks.map(\.steps.count).max() ?? 1)

        for round in 0..<rounds {
            if round > 0, cancelled() { throw DesktopMoveError.cancelled }
            var anyDisplayPositioned = walks.isEmpty
            for walk in walks {
                guard round < walk.steps.count else { continue }
                let step = walk.steps[round]
                if !step.needsSwitch {
                    anyDisplayPositioned = true
                    continue
                }
                if PhaseTrace.measure("  switch to desktop \(step.ordinal)", { bringToFront(step.spaceID, onDisplay: walk.displayUUID) }) {
                    moved.insert(walk.displayUUID)
                    anyDisplayPositioned = true
                } else {
                    // Reported, never swallowed. A desktop missing from a
                    // profile because we could not reach it must not look the
                    // same as a desktop that was genuinely empty.
                    let note = "Desktop \(step.ordinal) could not be brought to the front; "
                        + "its windows are not in this recording."
                    if seenLimitations.insert(note).inserted { limitations.append(note) }
                }
            }
            guard anyDisplayPositioned else { continue }

            let scan = try PhaseTrace.measure("  scan of round \(round + 1) of \(rounds)") {
                try source.scan(fingerprint: fingerprint)
            }
            // Captured NOW, while this desktop's scan is still the source's most
            // recent one. A moment later the next desktop's scan replaces them.
            for window in scan.windows {
                if let element = source.element(for: window.id) { handles[window.id] = element }
            }
            perDesktop.append(scan.windows)
            // Some windows (cmux's id-less hosting views) are listed by
            // Accessibility from every desktop, so each desktop's scan reports
            // them again: six desktops turned 3 skipped windows into "18
            // unreadable". An identical entry is the same report; keep one.
            // Residual: two different id-less windows with the same index on
            // two desktops read identically and collapse to one line — the
            // app is still named, only the count is low by one.
            for skip in scan.skipped where seenSkips.insert(skip).inserted { skipped.append(skip) }
            for note in scan.limitations where seenLimitations.insert(note).inserted {
                limitations.append(note)
            }
        }

        let merged = DesktopScanMerge.merge(perDesktop)
        let finder = merged.contains { $0.bundleID == FinderFolders.bundleID }
            ? PhaseTrace.measure("  Finder folders") { folders() } : [:]
        return AXWindowSource.Scan(fingerprint: fingerprint,
                                   windows: FinderFolders.fill(merged, folders: finder),
                                   skipped: skipped,
                                   limitations: limitations)
    }

    /// Asks for a desktop and confirms it actually arrived.
    ///
    /// The SPI returns void, so trusting the call is trusting nothing. Nor can
    /// a desktop change be inferred from the set of on-screen window ids, which
    /// shifts on its own: that reports a change on one run and none on the next
    /// for the identical operation. The current space is read directly instead.
    private func bringToFront(_ space: UInt64, onDisplay uuid: String) -> Bool {
        guard switcher.setCurrentSpace(space, onDisplay: uuid) else { return false }
        for _ in 0..<readBackAttempts {
            if switcher.currentSpace(onDisplay: uuid) == space {
                settle(settleSeconds)
                return true
            }
            settle(readBackInterval)
        }
        return false
    }
}
