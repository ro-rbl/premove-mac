/// The complete vocabulary of what a restore may do. Codable so `--dry-run`
/// prints exactly what the executor will perform and golden tests can pin it.
/// There is deliberately no verb that quits or closes anything: a layout tool
/// that can destroy unsaved work is not one people will run.
public enum RestoreAction: Codable, Equatable, Sendable {
    case launch(bundleID: String)
    case awaitWindows(bundleID: String, timeout: Double)
    case unhideApp(bundleID: String)
    case unminimize(windowID: UInt32)
    case exitFullScreen(windowID: UInt32)
    case moveToSpace(windowID: UInt32, displayUUID: String, ordinal: Int)
    /// Add a desktop at the end of this display's list — for windows that were
    /// not open when the layout was recorded.
    case createDesktop(displayUUID: String)
    case setFrame(windowID: UInt32, displayUUID: String, frameInDisplay: Rect)
    case enterFullScreen(windowID: UInt32)
    case hideApp(bundleID: String)
    case note(message: String)
    /// A matched window sitting on a desktop the profile did not record it on,
    /// on a build where it cannot be moved there. Distinct from `.note` because
    /// it is about THIS window and has a remedy the user can carry out, and
    /// distinct from `.limitation` because it is not the same sentence every
    /// run. It was silently dropped before: the move was gated on
    /// `spacesAvailable`, so when the move was impossible nothing was said at
    /// all, and a restore that left five windows on the wrong desktop reported
    /// that every window was already in place.
    case wrongDesktop(message: String, windowID: UInt32)
    /// A layout window with no window open to place. Split from `.note`, like
    /// the two below, so a result can count what was left out instead of
    /// saying that every window was already in place.
    case notFound(message: String)
    /// A window recorded on a desktop that does not exist now and cannot be
    /// added. Not `.wrongDesktop`: there is no desktop to drag it to.
    case missingDesktop(message: String, windowID: UInt32)
    /// Windows of an app macOS is known to refuse to let be dragged in this
    /// login (`UngrabbableApps`). Not `.wrongDesktop`, which is news; this is
    /// the same until the user logs out.
    case cannotGrab(message: String, windowIDs: [UInt32])
    /// A standing statement about what this build cannot do, as opposed to
    /// something about THIS restore. Separated so a result can lead with the
    /// outcome rather than the same three capability lines every time.
    case limitation(message: String)
}

public struct PlannerCapabilities: Equatable, Sendable {
    public var spacesAvailable: Bool
    /// Why desktops cannot be set, when known — carried into the limitation
    /// so the user is told the cause rather than a generic "unavailable".
    public var spacesUnavailableReason: String?
    /// Points of slack before a placed frame counts as wrong.
    public var frameTolerance: Double
    public var launchTimeout: Double
    /// How many user desktops each display has now, by display UUID.
    public var desktopCounts: [String: Int]
    public var canCreateDesktop: Bool
    /// The displays a desktop may be added on, or nil for any. For a provider
    /// that can reach Mission Control's "+" on some displays only: planning a
    /// desktop anywhere else is a certain failure.
    public var desktopCreationDisplays: Set<String>?
    /// How desktops are numbered in messages: Mission Control's numbers.
    public var desktopNumbering: DesktopNumbering?
    /// Windows that were not open when the layout was recorded are moved to a
    /// desktop of their own — up to this many. Above it they are left where
    /// they are. Unlimited by default, although ~40 of them take several
    /// minutes with input blocked: the countdown shows the cost and Esc stops
    /// it. Zero turns
    /// leftover moving off (undo uses that).
    public var leftoverCap: Int

    public init(spacesAvailable: Bool, frameTolerance: Double = 2, launchTimeout: Double = 15,
                spacesUnavailableReason: String? = nil,
                desktopCounts: [String: Int] = [:], canCreateDesktop: Bool = false,
                desktopCreationDisplays: Set<String>? = nil,
                desktopNumbering: DesktopNumbering? = nil,
                leftoverCap: Int = .max) {
        self.desktopCreationDisplays = desktopCreationDisplays
        self.desktopNumbering = desktopNumbering
        self.desktopCounts = desktopCounts
        self.canCreateDesktop = canCreateDesktop
        self.leftoverCap = leftoverCap
        self.spacesAvailable = spacesAvailable
        self.spacesUnavailableReason = spacesUnavailableReason
        self.frameTolerance = frameTolerance
        self.launchTimeout = launchTimeout
    }
}
