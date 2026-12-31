/// One window as it was recorded into a profile.
public struct WindowRecord: Codable, Equatable, Sendable {
    public var bundleID: String
    public var appName: String
    public var title: String
    public var indexInApp: Int
    public var displayUUID: String
    public var frameInDisplay: Rect
    /// Which desktop the window sat on, 1-based within its display. Recorded
    /// even where it cannot be restored: reading a window's space works when
    /// moving it does not, so `premove verify` can report a wrong-desktop
    /// window for the user to fix by hand.
    public var spaceOrdinalOnDisplay: Int?
    public var isMinimized: Bool
    public var isFullScreen: Bool
    public var isHidden: Bool
    public var isOnAllSpaces: Bool
    /// The file the window shows, as Accessibility reports it (`AXDocument`, a
    /// file URL string), when the app reports one — so restore can reopen a
    /// window that is no longer open. Optional and additive: older layouts
    /// lack it, and synthesized decoding reads it with `decodeIfPresent`.
    public var documentURL: String?
    /// True when this record came from the window list for a desktop that was
    /// not on screen, where a minimized window looks like any other: whether
    /// it was minimized is not known. Only the undo buffer of a restore that
    /// skipped the desktop walk has it; nil everywhere else, and
    /// in every file saved before it existed.
    public var minimizedUnknown: Bool?

    public init(bundleID: String, appName: String, title: String, indexInApp: Int,
                displayUUID: String, frameInDisplay: Rect, spaceOrdinalOnDisplay: Int?,
                isMinimized: Bool, isFullScreen: Bool, isHidden: Bool, isOnAllSpaces: Bool) {
        self.bundleID = bundleID; self.appName = appName; self.title = title
        self.indexInApp = indexInApp; self.displayUUID = displayUUID
        self.frameInDisplay = frameInDisplay; self.spaceOrdinalOnDisplay = spaceOrdinalOnDisplay
        self.isMinimized = isMinimized; self.isFullScreen = isFullScreen
        self.isHidden = isHidden; self.isOnAllSpaces = isOnAllSpaces
    }
}
