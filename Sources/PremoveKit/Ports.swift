import Foundation
/// The seams between pure logic and the system.
///
/// Everything above these protocols — matcher, planner, store — is pure and
/// testable without a window server, which is why `PremoveKit` carries no
/// CoreGraphics import. `PremoveSystem` supplies the real implementations.

public protocol WindowSource: Sendable {
    /// Every window of every regular running app, as observed now.
    func liveWindows() throws -> [LiveWindow]
}

public protocol DisplayTopologyProvider: Sendable {
    func currentFingerprint() throws -> DisplayFingerprint
}

public protocol SpacesProvider: Sendable {
    /// Can a window be MOVED between desktops? False when any required SPI
    /// symbol is missing, or — as on macOS 26.5.1 — when the symbols resolve
    /// and execute but leave space membership unchanged. Callers must degrade,
    /// never fail.
    var isAvailable: Bool { get }

    /// Why `isAvailable` is false, in words a user can act on; nil when it is
    /// true or when there is nothing more specific to say.
    var moveUnavailableReason: String? { get }

    /// Can a window's CURRENT desktop be READ?
    ///
    /// Separate from `isAvailable` on purpose. Reading can work where moving
    /// does not, and collapsing the two would silently throw away the half
    /// that works: `spaceOrdinalOnDisplay` would never be recorded, and
    /// `premove verify` could never report a window sitting on the wrong
    /// desktop — the one useful thing left when nothing can be moved.
    var canReadSpaces: Bool { get }
    func userSpaceOrdinals() -> [String: [UInt64]]
    func spaceOrdinal(forWindow id: UInt32, displayUUID: String) -> Int?

    /// Of the given window ids, which are on a desktop that is currently on
    /// screen. `nil` when membership cannot be read at all — which callers must
    /// treat as "do not narrow", never as "none are visible".
    ///
    /// Exists because CGWindowList's on-screen list spans desktops: it keeps
    /// reporting windows from desktops that are not showing, so it cannot serve
    /// as an expectation for what Accessibility — which sees only the desktop on
    /// screen — ought to have found.
    func windowsOnVisibleSpaces(among ids: [UInt32]) -> Set<UInt32>?
    func move(windowID: UInt32, toOrdinal ordinal: Int, onDisplay displayUUID: String) throws
    /// Whether this app can be moved with all its windows at once (`WholeApp`),
    /// as far as the app itself goes. Whether they belong together is the plan's.
    func canMoveWholeApp(_ bundleID: String) -> Bool
    /// Moves the app that owns `windowID`, every window of it, with no drag.
    /// `planned`: the windows the plan sends to that desktop. Throws, and
    /// moves nothing, when the app has another one elsewhere.
    func moveWholeApp(owning windowID: UInt32, planned: Set<UInt32>, toOrdinal ordinal: Int,
                      onDisplay displayUUID: String) throws

    /// Whether a desktop can be added (Mission Control's "+").
    var canCreateDesktop: Bool { get }
    /// Adds one desktop at the end of the display's list, confirmed by reading back.
    func createDesktop(onDisplay displayUUID: String) throws
    /// Called once before a restore's moves start, and once after they end —
    /// whatever happened in between.
    func willBeginMoves(_ moves: [PlannedMove], creatingDesktops: Int)
    func didFinishMoves()
    /// Brackets a whole restore or undo — scans included — so the user's input
    /// is blocked from the first desktop switch to the last, not only while
    /// windows are being carried.
    func beginSession(desktops: Int)
    func endSession()
    /// True once the user pressed Esc: every remaining step is skipped.
    var cancelRequested: Bool { get }
    /// Takes full-screen windows out of full screen, so a scan can see them —
    /// full-screen windows live on spaces the desktop walk never visits.
    /// `onlyApps`: just those apps' windows (a restore: an app the layout does
    /// not hold is not its business); nil: every app (record).
    func exitFullScreen(onlyApps: Set<String>?) -> FullScreenOutcome
    /// Puts these windows back into full screen; returns any failures.
    func reenterFullScreen(_ windowIDs: [UInt32]) -> [String]
    /// Bundle ids of the apps with a window on a full-screen space now.
    /// Read only: switches nothing. `verify` does not take windows out of
    /// full screen, so it cannot read those windows.
    func appsInFullScreen() -> Set<String>
}

public struct FullScreenOutcome: Equatable, Sendable {
    /// Windows taken out of full screen, by window id.
    public var exited: [UInt32] = []
    /// One line per window that would not come out, saying why.
    public var failures: [String] = []
    public init(exited: [UInt32] = [], failures: [String] = []) {
        self.exited = exited; self.failures = failures
    }

    /// The lines `record` prints: a window that stayed in full screen was
    /// not recorded.
    public var recordNotes: [String] {
        failures.map { "\($0) — it was not recorded" }
    }
}

extension AppLauncher {
    public func openChromeProfile(_ name: String) throws {
        throw DesktopMoveError("Chrome profiles cannot be opened here")
    }
    public func openDocument(_ url: URL, bundleID: String) throws {
        throw DesktopMoveError("files cannot be reopened here")
    }
    public func openNewWindow(bundleID: String, folder: String?, title: String?) throws {
        throw NewWindowUnavailable(appName: bundleID)
    }
}

/// The app has no New Window menu item (Notes, Reminders, Messages, Xcode…).
/// Not a restore failure: the
/// missing window is already reported as "left unplaced".
public struct NewWindowUnavailable: Error, CustomStringConvertible {
    public let appName: String
    public init(appName: String) { self.appName = appName }
    public var description: String { "\(appName) has no New Window menu item" }
}

extension SpacesProvider {
    public var moveUnavailableReason: String? { nil }
    public func canMoveWholeApp(_ bundleID: String) -> Bool { false }
    public func moveWholeApp(owning windowID: UInt32, planned: Set<UInt32>, toOrdinal ordinal: Int,
                             onDisplay displayUUID: String) throws {
        throw DesktopMoveError("an app cannot be moved as a whole here")
    }
    public var canCreateDesktop: Bool { false }
    public func createDesktop(onDisplay displayUUID: String) throws {
        throw DesktopMoveError("a new desktop cannot be created here")
    }
    public func willBeginMoves(_ moves: [PlannedMove], creatingDesktops: Int) {}
    public func didFinishMoves() {}
    public func exitFullScreen(onlyApps: Set<String>?) -> FullScreenOutcome { FullScreenOutcome() }
    public func reenterFullScreen(_ windowIDs: [UInt32]) -> [String] { [] }
    public func appsInFullScreen() -> Set<String> { [] }
    public func beginSession(desktops: Int) {}
    public func endSession() {}
    public var cancelRequested: Bool { false }
}

/// One window move as planned, handed over before any move starts so the
/// provider can block input and show how long the whole batch will take.
public struct PlannedMove: Equatable, Sendable {
    public let windowID: UInt32
    public let displayUUID: String
    public let ordinal: Int
    public init(windowID: UInt32, displayUUID: String, ordinal: Int) {
        self.windowID = windowID; self.displayUUID = displayUUID; self.ordinal = ordinal
    }
}

public protocol AppLauncher: Sendable {
    func runningBundleIDs() -> Set<String>
    func launch(bundleID: String) throws
    /// Opens a window in the named Chrome profile, starting Chrome if needed.
    func openChromeProfile(_ name: String) throws
    /// Opens `url` in the app `bundleID`, starting it if needed, and returns
    /// once a new window has appeared.
    func openDocument(_ url: URL, bundleID: String) throws
    /// Opens one more ordinary window of a running app from its own New Window
    /// menu item, and returns once it has appeared. Throws
    /// `NewWindowUnavailable` when the app has no such item.
    /// `folder`: for Finder, the recorded window's folder (a file URL string).
    /// `title`: the recorded window's title, for an app with no New Window
    /// item, which reopens from File → Open Recent by it (`OpenRecentMenu`).
    func openNewWindow(bundleID: String, folder: String?, title: String?) throws
    func hide(bundleID: String) throws
    func unhide(bundleID: String) throws
}

/// Stand-in for a world with no Spaces support at all: desktops can be neither
/// read nor changed. The tests drive the planner and the executor with it.
public struct UnavailableSpacesProvider: SpacesProvider {
    public init() {}
    public var isAvailable: Bool { false }
    public var canReadSpaces: Bool { false }
    public func userSpaceOrdinals() -> [String: [UInt64]] { [:] }
    public func spaceOrdinal(forWindow id: UInt32, displayUUID: String) -> Int? { nil }
    public func windowsOnVisibleSpaces(among ids: [UInt32]) -> Set<UInt32>? { nil }
    public func move(windowID: UInt32, toOrdinal ordinal: Int, onDisplay displayUUID: String) throws {}
}
