import Foundation
import ApplicationServices
import AppKit
import PremoveKit

/// A layout captured from the window list alone: no desktop switching, no
/// Accessibility calls, ~100ms (measured, 93 windows).
///
/// For the moment before a restart, where a normal record — a ~6s walk that
/// flips every desktop and asks each app over Accessibility — is unsafe: apps
/// are quitting, an AX call to one can block for seconds, and stalling the
/// restart can make macOS cancel it ("Premove prevented restart"), which would
/// block the very update this exists for.
public enum QuickSnapshot {
    /// One window as the window list reports it, plus its owner's state.
    public struct Row: Equatable, Sendable {
        public var id: UInt32
        public var pid: Int32
        public var bundleID: String
        public var appName: String
        public var appIsRegular: Bool
        public var appIsHidden: Bool
        public var title: String
        public var frame: Rect          // global, top-left origin
        public var alpha: Double
        public var isOnscreen: Bool
        public var spaces: [UInt64]
        public var layer: Int
    }

    /// Every window of every app, unfiltered. Read-only.
    public static func rows() -> [Row] {
        // RunningApps, not the workspace collection: that one is frozen in a
        // CLI process (the source-scanning test enforces it).
        let apps = Dictionary(RunningApps.current().map { ($0.processIdentifier, $0) },
                              uniquingKeysWith: { a, _ in a })
        let all = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                   as? [[String: Any]]) ?? []
        return all.compactMap { info in
            guard let number = info[kCGWindowNumber as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  let b = info[kCGWindowBounds as String] as? [String: Double] else { return nil }
            let app = apps[pid]
            let id = UInt32(number)
            return Row(id: id, pid: pid,
                       bundleID: app?.bundleIdentifier ?? "",
                       appName: app?.localizedName ?? (info[kCGWindowOwnerName as String] as? String ?? ""),
                       appIsRegular: app?.activationPolicy == .regular,
                       appIsHidden: app?.isHidden ?? false,
                       title: info[kCGWindowName as String] as? String ?? "",
                       frame: Rect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0),
                       alpha: info[kCGWindowAlpha as String] as? Double ?? 1,
                       isOnscreen: info[kCGWindowIsOnscreen as String] as? Bool ?? false,
                       spaces: CGSSPI.spaces(for: [id]),
                       layer: info[kCGWindowLayer as String] as? Int ?? -1)
        }
    }

    /// Which rows are real, placeable windows — over plain values.
    ///
    /// Measured right after an Accessibility walk: of 73
    /// window-sized windows of regular apps, this keeps 47, covering 38 of the
    /// walk's 40 (the two it drops are a 64x64 cmux widget and Wispr Flow's
    /// pill shown on every desktop). The only extras are 8 Finder windows the
    /// walk MISSED and Chess's board overlay. Everything dropped was off
    /// screen with no desktop: helper windows nobody can see.
    ///
    /// "On screen" is only true on the desktop being shown. (Right after a
    /// desktop walk every visited desktop's windows are still marked on
    /// screen; in normal use requiring it kept 4 of 36 windows.) So: on a desktop not showing, off screen is normal and the
    /// window is kept; on the desktop showing, off screen means minimized and
    /// it is left out as before. An untitled off-screen Chrome window is a
    /// bubble (its real windows always have titles) — dropped when titles can
    /// be read at all. Gap: a window minimized on a desktop not showing looks
    /// like any other there and is kept as a normal window.
    public static func select(_ rows: [Row], userSpaces: Set<UInt64>, visibleSpaces: Set<UInt64>) -> [Row] {
        let titlesReadable = rows.contains { !$0.title.isEmpty }
        return rows.filter { row in
            let desktops = row.spaces.filter(userSpaces.contains)
            guard row.layer == 0, row.appIsRegular, !row.appIsHidden, !row.bundleID.isEmpty,
                  row.frame.width >= 200, row.frame.height >= 150, row.alpha > 0,
                  desktops.count == 1, let desktop = desktops.first else { return false }
            if row.isOnscreen { return true }
            if visibleSpaces.contains(desktop) { return false }
            return !(titlesReadable && row.title.isEmpty && row.bundleID == ChromeProfiles.bundleID)
        }
    }

    /// The selected rows as the same `LiveWindow`s an Accessibility scan
    /// produces, so a snapshot saves as an ordinary profile and restores with
    /// no special case. Minimized windows are not in it (they are off screen).
    public static func liveWindows(_ rows: [Row], displays: [DisplayInfo],
                                   spaceMap: [String: [UInt64]]) -> [LiveWindow] {
        var nextIndex: [String: Int] = [:]
        return rows.compactMap { row in
            guard let display = FrameMath.display(containing: row.frame, in: displays) else { return nil }
            let index = nextIndex[row.bundleID, default: 0]
            nextIndex[row.bundleID] = index + 1
            let spaces = spaceMap[display.uuid] ?? []
            let onThis = row.spaces.filter(spaces.contains)
            return LiveWindow(id: row.id, bundleID: row.bundleID, appName: row.appName, title: row.title,
                              indexInApp: index, displayUUID: display.uuid,
                              frameInDisplay: FrameMath.toDisplayRelative(row.frame, display: display),
                              spaceOrdinalOnDisplay: onThis.count == 1 ? ordinal(of: onThis[0], in: spaces) : nil,
                              isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
        }
    }

    /// The rows `select` keeps that sit on a desktop not on screen: the part
    /// of a restore's first look that skips the walk. Windows on
    /// the desktop showing are read over Accessibility instead.
    static func onDesktopsNotShowing(_ rows: [Row], userSpaces: Set<UInt64>, visibleSpaces: Set<UInt64>) -> [Row] {
        select(rows, userSpaces: userSpaces, visibleSpaces: visibleSpaces)
            .filter { !$0.spaces.contains(where: visibleSpaces.contains) }
    }

    /// Every layer-0 window of these apps on a user desktop not on screen,
    /// with none of `select`'s filters: before opening a window for an app, a
    /// window of it the first look left out (a 64x64 cmux widget, say) must
    /// make the restore walk rather than open a duplicate.
    static func anyWindowOnDesktopsNotShowing(_ rows: [Row], of bundleIDs: Set<String>,
                                              userSpaces: Set<UInt64>, visibleSpaces: Set<UInt64>) -> Set<UInt32> {
        let notShowing = userSpaces.subtracting(visibleSpaces)
        return Set(rows.filter { row in
            bundleIDs.contains(row.bundleID) && row.layer == 0 && row.spaces.contains(where: notShowing.contains)
        }.map(\.id))
    }

    /// `onDesktopsNotShowing`, live, as the windows a scan produces.
    public static func windowsOnOtherDesktops(fingerprint: DisplayFingerprint) -> [LiveWindow] {
        let spaceMap = CGSSPI.userSpaceOrdinals()
        let showing = Set(spaceMap.keys.compactMap { CGSSPI.currentSpace(onDisplay: $0) })
        let chosen = onDesktopsNotShowing(rows(), userSpaces: Set(spaceMap.values.joined()), visibleSpaces: showing)
        return liveWindows(chosen, displays: fingerprint.displays, spaceMap: spaceMap)
    }

    /// Which of these windows are minimized, where the window server can say
    /// at all. Measured on a TextEdit window:
    /// asked about it alone, the window server returns no row while it is
    /// minimized (5 of 5 reads, from its own desktop and another) and one row
    /// once it is not (3 of 3, on another desktop); the full list shows both
    /// alike. A hidden app's windows were not measured, so they are left out
    /// (unknown), as is any window whose app cannot be read.
    public static func minimizedState(of ids: [UInt32]) -> [UInt32: Bool] {
        let all = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
        var owner: [UInt32: pid_t] = [:]
        for info in all {
            guard let number = info[kCGWindowNumber as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32 else { continue }
            owner[UInt32(number)] = pid
        }
        var hidden: [pid_t: Bool] = [:]
        func isHidden(_ pid: pid_t) -> Bool? {
            if let known = hidden[pid] { return known }
            var value: AnyObject?
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.5)
            guard AXUIElementCopyAttributeValue(app, kAXHiddenAttribute as CFString, &value) == .success,
                  let flag = value as? Bool else { return nil }
            hidden[pid] = flag
            return flag
        }
        var out: [UInt32: Bool] = [:]
        for id in ids {
            guard let pid = owner[id], isHidden(pid) == false else { continue }
            let alone = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]]) ?? []
            out[id] = alone.isEmpty
        }
        return out
    }

    /// `anyWindowOnDesktopsNotShowing`, live.
    public static func windowIDsOnOtherDesktops(of bundleIDs: Set<String>) -> Set<UInt32> {
        let spaceMap = CGSSPI.userSpaceOrdinals()
        let showing = Set(spaceMap.keys.compactMap { CGSSPI.currentSpace(onDisplay: $0) })
        return anyWindowOnDesktopsNotShowing(rows(), of: bundleIDs, userSpaces: Set(spaceMap.values.joined()),
                                             visibleSpaces: showing)
    }

    /// Whether the window list carries titles: Screen Recording is granted
    /// to this process (Premove.app, or the terminal running the CLI).
    public static func titlesReadable() -> Bool { CGPreflightScreenCaptureAccess() }

    /// Whether the window server lists a layer-0 Finder window, on any
    /// desktop. No Accessibility and no desktop lookups: it only decides
    /// whether the first look reads Finder's folders alongside its other
    /// reads (`AllDesktopsScanner.firstLook`).
    public static func finderHasWindows() -> Bool {
        let finder = Set(RunningApps.matching(bundleID: FinderFolders.bundleID).map(\.processIdentifier))
        guard !finder.isEmpty else { return false }
        let all = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                   as? [[String: Any]]) ?? []
        return all.contains { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32 else { return false }
            return finder.contains(pid) && info[kCGWindowLayer as String] as? Int == 0
        }
    }

    /// Everything above, live: ~100ms, no desktop switching, no AX calls.
    public static func capture(topology: DisplayTopologyProvider) throws -> (fingerprint: DisplayFingerprint, windows: [LiveWindow]) {
        let fingerprint = try topology.currentFingerprint()
        let spaceMap = CGSSPI.userSpaceOrdinals()
        let showing = Set(spaceMap.keys.compactMap { CGSSPI.currentSpace(onDisplay: $0) })
        let chosen = select(rows(), userSpaces: Set(spaceMap.values.joined()), visibleSpaces: showing)
        return (fingerprint, liveWindows(chosen, displays: fingerprint.displays, spaceMap: spaceMap))
    }
}


public enum SystemClock {
    /// The main display is asleep (screen off).
    public static func displayAsleep() -> Bool {
        CGDisplayIsAsleep(CGMainDisplayID()) != 0
    }

    /// The login session's screen is locked.
    public static func screenLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? Bool) == true
            || (session["CGSSessionScreenIsLocked"] as? Int) == 1
    }

    /// When this Mac last booted, from `kern.boottime`.
    public static func bootTime() -> Date? {
        var time = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &time, &size, nil, 0) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000)
    }
}

/// Remembers window titles read over Accessibility, so a window-list snapshot
/// taken by an app WITHOUT Screen Recording still has them.
///
/// Without that permission `CGPreflightScreenCaptureAccess()` is false and every
/// window-list title comes back empty. Titles matter: they
/// pair windows of the same app, and they carry the Chrome profile. AX can read
/// them for the desktop on screen; refreshed every 10 minutes, the cache fills
/// as the user moves around. Window ids are stable until the windows close —
/// which covers the moment before a restart. Never read at shutdown: an AX call
/// to an app that is quitting can block.
public final class TitleCache: @unchecked Sendable {
    private var titles: [UInt32: String] = [:]
    /// Window files (`AXDocument`) seen the same way, so an automatic save can
    /// reopen a closed Xcode project too — for windows on desktops the user
    /// has had on screen since launch.
    private var documents: [UInt32: String] = [:]
    private let lock = NSLock()

    public init() {}

    /// Reads titles of the windows on the desktop showing now. Each app gets a
    /// quarter of a second at most, so a hung app cannot stall the refresh.
    public func refreshFromVisibleDesktop() {
        var found: [UInt32: String] = [:]
        var files: [UInt32: String] = [:]
        for app in RunningApps.regular() {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.25)
            var value: AnyObject?
            guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success,
                  let windows = value as? [AXUIElement] else { continue }
            for window in windows {
                guard let id = CGSSPI.windowID(for: window) else { continue }
                if let file = AXWindowSource.stringAttribute(window, kAXDocumentAttribute as String) { files[id] = file }
                guard let title = AXWindowSource.stringAttribute(window, kAXTitleAttribute as String),
                      !title.isEmpty else { continue }
                found[id] = title
            }
        }
        lock.withLock {
            titles.merge(found) { _, new in new }
            documents.merge(files) { _, new in new }
        }
        // Finder windows on EVERY desktop, in a few Apple Events: Accessibility
        // gives no folder for them, and a before-restart save without folders
        // brought every Finder window back on Recents. Asked directly: this
        // runs every 10 minutes and must start no program (`FinderDirect`).
        absorbFinderFolders(FinderDirect.folders())
    }

    /// Finder window id → folder, kept like an AXDocument file.
    func absorbFinderFolders(_ folders: [UInt32: String]) {
        lock.withLock { documents.merge(folders) { ax, _ in ax } }
    }

    public func fill(_ windows: [LiveWindow]) -> [LiveWindow] {
        let (known, files) = lock.withLock { (titles, documents) }
        return Self.fill(windows, from: known).map { window in
            guard window.documentURL == nil, let file = files[window.id] else { return window }
            var copy = window
            copy.documentURL = file
            return copy
        }
    }

    /// Only empty titles are filled: a title the window list did give is current.
    static func fill(_ windows: [LiveWindow], from known: [UInt32: String]) -> [LiveWindow] {
        windows.map { window in
            guard window.title.isEmpty, let title = known[window.id] else { return window }
            var copy = window
            copy.title = title
            return copy
        }
    }
}
