/// A window as observed right now. Codable and free of any AX handle, so the
/// planner stays pure and plans can be written to golden fixtures.
/// `PremoveSystem` keeps the id -> AXUIElement side table.
public struct LiveWindow: Codable, Equatable, Sendable {
    public var id: UInt32          // CGWindowID
    public var bundleID: String
    public var appName: String
    public var title: String
    public var indexInApp: Int
    public var displayUUID: String
    public var frameInDisplay: Rect
    public var spaceOrdinalOnDisplay: Int?
    public var isMinimized: Bool
    public var isFullScreen: Bool
    public var isHidden: Bool
    /// Required rather than defaulted: a hardcoded `false` here silently
    /// misrecorded every window the user had pinned to all desktops, with no
    /// log and no way for a caller to tell the value was never observed.
    public var isOnAllSpaces: Bool
    /// The file the window shows (`AXDocument`), when the app reports one.
    public var documentURL: String?
    /// Read from the window list on a desktop not on screen, so `isMinimized`
    /// is a guess (always false there). Carried into the record; see
    /// `WindowRecord.minimizedUnknown`.
    public var minimizedUnknown: Bool?

    public init(id: UInt32, bundleID: String, appName: String, title: String, indexInApp: Int,
                displayUUID: String, frameInDisplay: Rect, spaceOrdinalOnDisplay: Int?,
                isMinimized: Bool, isFullScreen: Bool, isHidden: Bool, isOnAllSpaces: Bool) {
        self.id = id; self.bundleID = bundleID; self.appName = appName; self.title = title
        self.indexInApp = indexInApp; self.displayUUID = displayUUID
        self.frameInDisplay = frameInDisplay; self.spaceOrdinalOnDisplay = spaceOrdinalOnDisplay
        self.isMinimized = isMinimized; self.isFullScreen = isFullScreen
        self.isHidden = isHidden; self.isOnAllSpaces = isOnAllSpaces
    }

    public func asRecord() -> WindowRecord {
        var record = WindowRecord(bundleID: bundleID, appName: appName, title: title, indexInApp: indexInApp,
                                  displayUUID: displayUUID, frameInDisplay: frameInDisplay,
                                  spaceOrdinalOnDisplay: spaceOrdinalOnDisplay, isMinimized: isMinimized,
                                  isFullScreen: isFullScreen, isHidden: isHidden,
                                  isOnAllSpaces: isOnAllSpaces)
            .with(documentURL: documentURL)
        record.minimizedUnknown = minimizedUnknown
        return record
    }
}
