import Foundation
import AppKit
import ApplicationServices
import CoreGraphics
import PremoveKit

public enum PermissionError: Error, CustomStringConvertible {
    case accessibilityDenied
    public var description: String {
        "Premove needs Accessibility permission. Grant it in System Settings > Privacy & Security > Accessibility, then run again."
    }
}

/// Enumerates real windows through Accessibility.
///
/// The handle table is the whole point of this class: `LiveWindow` stays
/// Codable and pure, and this object remembers which `AXUIElement` each id
/// came from so the executor can act on it.
///
/// Measured: `AXUIElementCopyAttributeValue(app,
/// kAXWindowsAttribute)` intermittently returns `.success` with an EMPTY array
/// for an app that demonstrably has an on-screen window, with no error code to
/// branch on. A single call is therefore not trusted: every app's AX window
/// count is reconciled against `CGWindowListCopyWindowInfo`, retried when it
/// comes up short, and any remaining shortfall is REPORTED rather than
/// returned as a quietly lossy snapshot.
public final class AXWindowSource: WindowSource, @unchecked Sendable {

    /// A window that exists but did not make it into the scan, and why.
    public struct SkippedWindow: Hashable, Sendable {
        public enum Reason: String, Sendable, Hashable {
            case axListedFewerThanCGWindowList
            case noWindowID
            case unreadableFrame
            case noMatchingDisplay
            /// On a desktop not on screen, in the window list, and absent
            /// from a complete Accessibility read of its app (an ordered-out
            /// window, or one with no window id). A walk does not list it.
            case notShownToAccessibility
        }
        public var appName: String
        public var bundleID: String
        public var reason: Reason
        public var detail: String
    }

    public struct Scan: Sendable {
        /// The topology the frames in `windows` are relative to. Returned so a
        /// caller can record it alongside the frames instead of asking for the
        /// fingerprint again: two reads can straddle a display change, leaving
        /// frames relative to one topology and a fingerprint describing
        /// another — a profile that is internally inconsistent and restores
        /// windows to the wrong places.
        public var fingerprint: DisplayFingerprint
        public var windows: [LiveWindow]
        /// Never empty silently: anything omitted from `windows` appears here.
        public var skipped: [SkippedWindow]
        /// Things this build cannot observe at all on this machine.
        public var limitations: [String]
        /// Only the desktops on screen were read over Accessibility; the
        /// others came from the window list (`AllDesktopsScanner.quickScan`).
        public var otherDesktopsFromWindowList = false
        /// The windows only the window list saw: no Accessibility handle, and
        /// whether they are minimized is not known.
        public var windowListOnly: Set<UInt32> = []
    }

    enum Reconciliation: Equatable {
        case agrees
        case axShort(missing: Int)
        case nothingToCompare
    }

    private let topology: DisplayTopologyProvider
    private let spaces: SpacesProvider
    /// CGWindowID -> AX handle, rebuilt on every scan.
    private var handles: [UInt32: AXUIElement] = [:]

    public init(topology: DisplayTopologyProvider, spaces: SpacesProvider) {
        self.topology = topology
        self.spaces = spaces
    }

    public static func hasAccessibilityPermission(prompt: Bool) -> Bool {
        // The literal rather than kAXTrustedCheckOptionPrompt, which is an
        // imported `var` and so not concurrency-safe under Swift 6.
        return AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": prompt] as CFDictionary)
    }

    public func element(for windowID: UInt32) -> AXUIElement? { handles[windowID] }

    /// Does this app expose at least one standard window right now?
    ///
    /// A targeted single-app read. Waiting for a launched app by polling a full
    /// `scan()` would re-read every running application — with up to three read
    /// rounds each — several times a second for up to 15 seconds. This asks
    /// only about the app being waited on.
    public static func hasStandardWindow(bundleID: String) -> Bool {
        // Fresh, not the workspace collection: measured across six apps, five
        // of them never appeared in that collection at all, so this loop ran
        // zero times and reported "no window" about apps that had a real
        // AXStandardWindow within 0.33-2.79s.
        for app in RunningApps.matching(bundleID: bundleID) {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 1.0)
            if !standardWindowsOnce(of: element).isEmpty { return true }
        }
        return false
    }

    // MARK: - Reconciliation (pure)

    /// Layer-0 on-screen window count per pid. `kCGWindowOwnerPID` and
    /// `kCGWindowBounds` need no Screen Recording permission — only
    /// `kCGWindowName` and images do — so this cross-check does not cost the
    /// permission the design deliberately avoids.
    ///
    /// `onVisibleSpaces` narrows the count to windows the desktop currently on
    /// screen could actually show. That narrowing is load-bearing, not a
    /// refinement: MEASURED, CGWindowList's on-screen list does
    /// not track a desktop switch at all — standing on a desktop with nothing on
    /// it, it still reported 12 layer-0 windows, unchanged 4 seconds later.
    /// Accessibility, by contrast, reports only the desktop on screen. Comparing
    /// the two unnarrowed makes every window on every other desktop look like a
    /// window AX failed to read: a `record` walking five desktops produced 27
    /// such reports, all false, drowning the mechanism that exists to surface
    /// real loss.
    ///
    /// Pass `nil` when membership cannot be read, which counts everything as
    /// before. Failing open is deliberate here: an over-count produces a noisy
    /// false report, while an under-count turns a genuine AX shortfall into
    /// apparent agreement and loses the window silently.
    static func layerZeroWindowCounts(from info: [[String: Any]],
                                      onVisibleSpaces visible: Set<CGWindowID>? = nil) -> [pid_t: Int] {
        var counts: [pid_t: Int] = [:]
        for entry in info {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = entry[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            if let visible, let id = Self.windowID(from: entry), !visible.contains(id) { continue }
            guard Self.hasArea(entry) else { continue }
            counts[pid, default: 0] += 1
        }
        return counts
    }

    /// AX seeing MORE than CGWindowList is fine — CG lists only on-screen
    /// windows, so an offscreen or other-desktop window legitimately appears
    /// in one and not the other. AX seeing FEWER is the loss we care about.
    /// A CGWindowList entry's window id.
    ///
    /// Reads through `NSNumber` rather than casting straight to `CGWindowID`:
    /// CoreGraphics hands back a CFNumber, and a direct `as? UInt32` on a plain
    /// Swift `Int` fails silently — which would leave every window unidentified
    /// and the narrowing below a no-op that still looked like it was working.
    static func windowID(from entry: [String: Any]) -> CGWindowID? {
        if let number = entry[kCGWindowNumber as String] as? NSNumber { return number.uint32Value }
        if let value = entry[kCGWindowNumber as String] as? Int, value >= 0 { return CGWindowID(value) }
        return nil
    }

    /// Does this CGWindowList entry describe something with any area?
    ///
    /// MEASURED: Gemini owns a 0x0 layer-0 window that CGWindowList reports as
    /// on-screen, and which Accessibility exposes as role=AXGroup
    /// subrole=AXHostingView — correctly not a window. Counting it made the
    /// cross-check report "1 could not be read" on every restore, for a window
    /// that does not exist to lose. A skipped list that cries wolf is worse than
    /// none: it teaches the user to skim past the real entries.
    ///
    /// Bounds that cannot be read count as having area. Missing bounds is not
    /// evidence of zero size, and guessing downwards is the direction that hides
    /// a genuine loss.
    static func hasArea(_ entry: [String: Any]) -> Bool {
        guard let bounds = entry[kCGWindowBounds as String] as? [String: Any] else { return true }
        let width = (bounds["Width"] as? NSNumber)?.doubleValue ?? (bounds["Width"] as? Double)
        let height = (bounds["Height"] as? NSNumber)?.doubleValue ?? (bounds["Height"] as? Double)
        guard let width, let height else { return true }
        return width > 0 && height > 0
    }

    /// A frame with no width or no height: a menu-bar status item listed as
    /// a window, never a window. Pure. An unreadable frame (nil) is not this;
    /// it stays a reported gap.
    static func hasNoArea(_ frame: Rect?) -> Bool {
        guard let frame else { return false }
        return frame.width <= 0 || frame.height <= 0
    }

    static func reconcile(axCount: Int, cgCount: Int) -> Reconciliation {
        guard cgCount > 0 else { return .nothingToCompare }
        return axCount >= cgCount ? .agrees : .axShort(missing: cgCount - axCount)
    }

    // MARK: - Attribute helpers

    /// Reads a window's frame with every failure checked.
    ///
    /// An unguarded `as! AXValue` traps on a non-AXValue payload, and ignoring
    /// what `AXValueGetValue` returns leaves zero values in place after a failed
    /// read, fabricating a frame at the origin. Neither is acceptable in the code that decides what gets
    /// written into the user's saved layout.
    public static func frame(of window: AXUIElement) -> Rect? {
        var positionRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let positionRef, let sizeRef,
              CFGetTypeID(positionRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionRef as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) else { return nil }
        return Rect(x: Double(point.x), y: Double(point.y),
                    width: Double(size.width), height: Double(size.height))
    }

    static func stringAttribute(_ element: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }

    static func boolAttribute(_ element: AXUIElement, _ name: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? Bool
    }

    /// Subroles that are definitely not user windows. A DENY-list, not an
    /// allow-list, and that direction is the whole point.
    ///
    /// The original filter required `AXSubrole == kAXStandardWindowSubrole`.
    /// Measured against real apps, that is wrong in both directions on this OS:
    ///
    ///   Chess's board window ......... AXUnknown        (was EXCLUDED — a
    ///                                                    main window silently
    ///                                                    missing from the
    ///                                                    recorded layout)
    ///   TextEdit's Open panel ........ AXStandardWindow (was INCLUDED — the
    ///                                                    very thing the filter
    ///                                                    was added to exclude)
    ///
    /// So subrole cannot distinguish a document window from a file dialog here.
    /// Given that, the bias must favour inclusion: recording a transient panel
    /// is a visible wart the matcher already tolerates — an extra live window of
    /// a known app is simply left unplaced — while dropping a real window is
    /// silent, permanent loss the user cannot detect or recover from.
    static let excludedSubroles: Set<String> = [
        "AXSheet",                  // attached to a parent window, not placeable
        "AXSystemDialog",
        "AXSystemFloatingWindow",
    ]

    /// A window worth recording: something the window server calls a window and
    /// whose subrole is not on the deny-list above.
    static func isRecordableWindow(_ window: AXUIElement) -> Bool {
        isRecordable(role: stringAttribute(window, kAXRoleAttribute as String),
                     subrole: stringAttribute(window, kAXSubroleAttribute as String))
    }

    /// The decision itself, over plain values so a test can exercise it.
    /// Asserting on the contents of `excludedSubroles` tested a Set literal and
    /// would have stayed green through a reversal of this logic.
    static func isRecordable(role: String?, subrole: String?) -> Bool {
        guard role == (kAXWindowRole as String) else { return false }
        if let subrole, excludedSubroles.contains(subrole) { return false }
        return true
    }

    /// Rounds of re-reading before believing an app's window list.
    static let maxReadRounds = 3

    /// ONE read of an app's standard windows. Retrying is handled across apps
    /// in `scan()` rather than inline here: the empty-list condition is
    /// transient, so stalling 300ms on each app in turn costs seconds on a
    /// machine with a dozen apps, while a second pass over only the apps that
    /// came up short costs one sleep total and gives the AX server just as
    /// long to catch up.
    static func standardWindowsOnce(of appElement: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return [] }
        return windows.filter(isRecordableWindow)
    }

    /// True while an app's read is not yet trustworthy.
    ///
    /// An EMPTY result is never trusted on a single read, whatever `expected`
    /// says. CGWindowList's on-screen list does not include minimized windows,
    /// so `expected` is legitimately 0 for an app whose windows are all
    /// minimized — and `count >= expected` is then `0 >= 0`, satisfied by the
    /// first read. That is exactly where the known empty-list flake would drop
    /// every window of that app, with `reconcile(0, 0)` reporting nothing.
    static func needsAnotherRead(count: Int, expected: Int) -> Bool {
        count == 0 || count < expected
    }

    // MARK: - Scanning

    public func liveWindows() throws -> [LiveWindow] { try scan().windows }

    public func scan() throws -> Scan {
        try scan(fingerprint: try topology.currentFingerprint())
    }

    /// Scans against a topology the caller already holds, so a single reading
    /// of the display set covers both the frames and the fingerprint recorded
    /// with them.
    public func scan(fingerprint: DisplayFingerprint) throws -> Scan {
        guard Self.hasAccessibilityPermission(prompt: false) else { throw PermissionError.accessibilityDenied }

        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                              kCGNullWindowID) as? [[String: Any]] ?? []
        let candidateIDs = info.compactMap { Self.windowID(from: $0) }
        let cgCounts = Self.layerZeroWindowCounts(from: info,
                                                  onVisibleSpaces: spaces.windowsOnVisibleSpaces(among: candidateIDs))

        struct Read {
            var app: NSRunningApplication
            var element: AXUIElement
            var expected: Int
            var windows: [AXUIElement]
        }
        var pending: [Read] = []

        var result: [LiveWindow] = []
        var skipped: [SkippedWindow] = []
        var limitations: [String] = []
        handles.removeAll()

        // Only what this scan could READ. Whether windows can be MOVED is the
        // restore's business, not the scan's: the scan is handed a read-only
        // provider even when the drag mover is active, so a move statement here
        // was wrong whenever moving worked. The planner emits its own limitation
        // when it cannot move, and `verify` its own note.
        if !spaces.canReadSpaces {
            limitations.append("Desktop membership could not be read, so spaceOrdinalOnDisplay is nil "
                             + "for every window.")
        } else if SpacesSettings.rearrangesByRecentUse() {
            limitations.append(SpacesSettings.rearrangeWarning)
        }
        limitations.append("isOnAllSpaces is not observable and is recorded as false for every window.")

        // Fresh: an app launched by this very restore is absent from the
        // workspace collection, so its windows were invisible to the scan that
        // is supposed to place them.
        for app in RunningApps.regular() where app.bundleIdentifier != nil {
            // bundleID and appName are resolved in the second pass, where the
            // rows are actually built; computing them here left `appName` unused
            // once the retry loop moved out of this loop.
            let appElement = AXUIElementCreateApplication(app.processIdentifier)
            // An unresponsive app must not stall the whole snapshot.
            AXUIElementSetMessagingTimeout(appElement, 2.0)

            let expected = cgCounts[app.processIdentifier] ?? 0
            pending.append(Read(app: app, element: appElement, expected: expected, windows: []))
        }

        // Pass 1 reads every app; later rounds re-read only what came up
        // short, so the total cost is bounded by rounds, not by app count.
        for round in 0..<Self.maxReadRounds {
            // Every app that still needs a read is asked at the same time. One
            // after another, apps that each hit the 2s timeout right after a
            // desktop switch made one desktop's scan take 13–50s.
            let toRead = pending.indices.filter {
                Self.needsAnotherRead(count: pending[$0].windows.count, expected: pending[$0].expected)
            }
            let reads = ParallelMap.map(toRead) { index -> [AXUIElement] in
                let readStart = Date()
                let again = Self.standardWindowsOnce(of: pending[index].element)
                let took = Date().timeIntervalSince(readStart)
                if took > 0.3 {
                    PhaseTrace.line("    slow window list: \(pending[index].app.localizedName ?? "?") \(String(format: "%.2f", took))s (round \(round + 1))")
                }
                return again
            }
            var anyPending = false
            for (index, again) in zip(toRead, reads) {
                // Keep the best read seen: a later attempt can come back
                // emptier than an earlier one.
                if again.count > pending[index].windows.count { pending[index].windows = again }
                if Self.needsAnotherRead(count: pending[index].windows.count, expected: pending[index].expected) {
                    anyPending = true
                }
            }
            guard anyPending, round < Self.maxReadRounds - 1 else { break }
            usleep(150_000)
        }

        // Numbered per app over the windows actually CAPTURED. Numbering by the
        // raw AX position let skipped non-windows (cmux's hosting views, which
        // have no CGWindowID) leave gaps, and an app running as two processes
        // started again from 0 in each — measured: [1, 0] for three windows,
        // [2, 3] for two.
        var nextIndex: [String: Int] = [:]
        // Every Accessibility read of the window details, for all apps at once
        // (see the window lists above). The rows are then built in order, one
        // app after another, exactly as before, so numbering does not change.
        let details = ParallelMap.map(pending) { read -> [RawWindow] in
            let appStart = Date()
            let raw = read.windows.map(RawWindow.init)
            let took = Date().timeIntervalSince(appStart)
            if took > 0.3 {
                PhaseTrace.line("    slow window details: \(read.app.localizedName ?? "?") \(String(format: "%.2f", took))s for \(read.windows.count) window(s)")
            }
            return raw
        }
        for (read, raws) in zip(pending, details) {
            let app = read.app
            let bundleID = app.bundleIdentifier!
            let appName = app.localizedName ?? bundleID
            let expected = read.expected
            let windows = read.windows

            if case .axShort(let missing) = Self.reconcile(axCount: windows.count, cgCount: expected) {
                skipped.append(SkippedWindow(appName: appName, bundleID: bundleID,
                                             reason: .axListedFewerThanCGWindowList,
                                             detail: "Accessibility listed \(windows.count) window(s) but "
                                                   + "\(expected) are on screen; \(missing) could not be read."))
            }

            // Index over the FILTERED list, so a transient panel cannot shift
            // indexInApp and silently degrade matching.
            for (index, raw) in raws.enumerated() {
                let window = raw.element
                // Not a window at all: skipped silently, before any gap is
                // reported. cmux lists its two menu-bar status
                // items ("Item-0", "Item-1", 34x0 and 32x0) as Accessibility
                // windows with no window id, and every record, restore and
                // verify would report "2 window(s) could not be captured".
                if Self.hasNoArea(raw.frame) { continue }
                guard let id = raw.id else {
                    skipped.append(SkippedWindow(appName: appName, bundleID: bundleID, reason: .noWindowID,
                                                 detail: "window \(index) has no CGWindowID"))
                    continue
                }
                guard let frame = raw.frame else {
                    skipped.append(SkippedWindow(appName: appName, bundleID: bundleID, reason: .unreadableFrame,
                                                 detail: "window \(index) (id \(id)) frame could not be read"))
                    continue
                }
                guard let display = FrameMath.display(containing: frame, in: fingerprint.displays) else {
                    skipped.append(SkippedWindow(appName: appName, bundleID: bundleID, reason: .noMatchingDisplay,
                                                 detail: "window \(index) (id \(id)) at \(frame) overlaps no display"))
                    continue
                }

                handles[id] = window
                let indexInApp = nextIndex[bundleID, default: 0]
                nextIndex[bundleID] = indexInApp + 1
                result.append(liveWindow(raw, id: id, frame: frame, display: display, app: app,
                                         bundleID: bundleID, appName: appName, indexInApp: indexInApp))
            }
        }
        return Scan(fingerprint: fingerprint, windows: result, skipped: skipped, limitations: limitations)
    }

    /// One window as a scan reports it. Shared by `scan` and
    /// `readOtherDesktops`, so a window read through a remote token comes out
    /// exactly like one a walk read.
    private func liveWindow(_ raw: RawWindow, id: UInt32, frame: Rect, display: DisplayInfo,
                            app: NSRunningApplication, bundleID: String, appName: String,
                            indexInApp: Int) -> LiveWindow {
        var live = LiveWindow(
            id: id,
            bundleID: bundleID,
            appName: appName,
            title: raw.title ?? "",
            indexInApp: indexInApp,
            displayUUID: display.uuid,
            frameInDisplay: FrameMath.toDisplayRelative(frame, display: display),
            // Gated on canReadSpaces, NOT isAvailable. isAvailable is
            // about MOVING, which can be off while reading works, and
            // gating recording on the move capability would silently drop
            // the ordinal from every profile.
            spaceOrdinalOnDisplay: spaces.canReadSpaces
                ? spaces.spaceOrdinal(forWindow: id, displayUUID: display.uuid)
                : nil,
            isMinimized: raw.isMinimized ?? false,
            isFullScreen: raw.isFullScreen ?? false,
            isHidden: app.isHidden,
            // Not observable without the Spaces SPI, which is inert
            // here. Recorded in `limitations` above rather than passed
            // off as an observation.
            isOnAllSpaces: false)
        // The window's file, for apps that report one (Xcode, TextEdit,
        // Preview…), so restore can reopen it if it is closed later.
        live.documentURL = raw.document
        return live
    }

    /// The windows on desktops not on screen, read through remote tokens
    /// (`RemoteTokenAX`) with no desktop switching, every app at once. Their
    /// handles come back in the reading, and this source's table is left
    /// alone, so the desktop on screen can be read (`scan`) at the same time
    /// (`AllDesktopsScanner.firstLook`). Nil when the route is not available
    /// here. A window the tokens did not reach is simply absent; the caller
    /// takes it from the window list.
    public func readOtherDesktops(fingerprint: DisplayFingerprint) throws -> OtherDesktopsReading? {
        guard Self.hasAccessibilityPermission(prompt: false), RemoteTokenAX.isAvailable,
              spaces.canReadSpaces else { return nil }
        let spaceMap = CGSSPI.userSpaceOrdinals()
        let showing = Set(spaceMap.keys.compactMap { CGSSPI.currentSpace(onDisplay: $0) })
        let wanted = RemoteTokenAX.wanted(QuickSnapshot.rows(), userSpaces: Set(spaceMap.values.joined()),
                                          visibleSpaces: showing)
        let apps = RunningApps.regular().filter { $0.bundleIdentifier != nil && wanted[$0.processIdentifier] != nil }
        // Every app at once, as `scan` reads them: one slow app must not
        // hold up the rest. Attributes are read where the element was found.
        let reads = ParallelMap.map(apps) { app -> (raws: [RawWindow], hidden: Set<UInt32>) in
            let want = wanted[app.processIdentifier] ?? []
            let sweep = RemoteTokenAX.find(pid: app.processIdentifier, wanted: want, seconds: 1.5)
            return (sweep.found.sorted { $0.key < $1.key }.map { RawWindow($0.value) },
                    RemoteTokenAX.notShownToAccessibility(wanted: want, sweep: sweep))
        }
        var result: [LiveWindow] = []
        var found: [UInt32: AXUIElement] = [:]
        for (app, (raws, _)) in zip(apps, reads) {
            let bundleID = app.bundleIdentifier!
            let appName = app.localizedName ?? bundleID
            for (index, raw) in raws.enumerated() {
                guard let id = raw.id, let frame = raw.frame,
                      let display = FrameMath.display(containing: frame, in: fingerprint.displays) else { continue }
                found[id] = raw.element
                result.append(liveWindow(raw, id: id, frame: frame, display: display, app: app,
                                         bundleID: bundleID, appName: appName, indexInApp: index))
            }
        }
        return OtherDesktopsReading(windows: result,
                                    notShownToAccessibility: reads.reduce(into: Set<UInt32>()) { $0.formUnion($1.hidden) },
                                    handles: found)
    }

    /// One window's Accessibility attributes, read together so that a slow app
    /// can be read alongside the others (see `ParallelMap`).
    struct RawWindow {
        let element: AXUIElement
        let id: CGWindowID?
        let frame: Rect?
        let title: String?
        let isMinimized: Bool?
        let isFullScreen: Bool?
        let document: String?

        init(_ window: AXUIElement) {
            element = window
            id = CGSSPI.windowID(for: window)
            // The frame is read even without an id, so a zero-size "window"
            // (a menu-bar status item) can be told from a real window with no
            // id (`hasNoArea`). Nothing else is read past a missing id or frame.
            frame = AXWindowSource.frame(of: window)
            let readable = id != nil && frame != nil
            title = readable ? AXWindowSource.stringAttribute(window, kAXTitleAttribute as String) : nil
            isMinimized = readable ? AXWindowSource.boolAttribute(window, kAXMinimizedAttribute as String) : nil
            isFullScreen = readable ? AXWindowSource.boolAttribute(window, "AXFullScreen") : nil
            document = readable ? AXWindowSource.stringAttribute(window, kAXDocumentAttribute as String) : nil
        }
    }
}
