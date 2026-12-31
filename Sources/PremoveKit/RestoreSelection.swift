import Foundation

/// Which part of a layout a partial restore puts back.
/// Every criterion that is set must hold; nil means "any".
public struct RestoreSelection: Equatable, Sendable {
    /// Bundle ids.
    public var apps: Set<String>?
    /// Mission Control's number for the desktop.
    public var desktop: Int?
    /// Display UUID.
    public var display: String?

    public init(apps: Set<String>?, desktop: Int?, display: String?) {
        self.apps = apps; self.desktop = desktop; self.display = display
    }

    public static let everything = RestoreSelection(apps: nil, desktop: nil, display: nil)

    /// A record with no known desktop never matches a desktop criterion.
    public func includes(_ record: WindowRecord, numbering: DesktopNumbering?) -> Bool {
        if let apps, !apps.contains(record.bundleID) { return false }
        if let display, record.displayUUID != display { return false }
        if let desktop {
            guard let ordinal = record.spaceOrdinalOnDisplay,
                  numbering.number(display: record.displayUUID, ordinal: ordinal) == desktop else { return false }
        }
        return true
    }
}

/// Narrows a full restore plan to a selection, in undo's gentle mode.
///
/// The plan is made with the WHOLE layout, so matching is exactly a restore's;
/// narrowing the layout first would let a selected record claim a window that
/// belongs to another record. Then only actions on live windows matched to
/// selected records survive. Never launches, hides, adds a desktop or moves
/// leftovers: those touch things outside the selection.
public enum Narrowing {
    /// Capabilities for a partial restore or Tidy: no leftovers moved, no
    /// desktop added. Without the second, the planner would still plan the
    /// move to a desktop it expected to add, and the move would fail after a
    /// cross-screen frame had already moved the window;
    /// with it, the planner says "left where it is".
    public static func capabilities(_ base: PlannerCapabilities) -> PlannerCapabilities {
        var capabilities = base
        capabilities.leftoverCap = 0
        capabilities.canCreateDesktop = false
        return capabilities
    }

    public static func gentle(_ actions: [RestoreAction], profile: Profile, live: [LiveWindow],
                              selection: RestoreSelection, numbering: DesktopNumbering?) -> [RestoreAction] {
        let result = Matcher.match(records: profile.windows, live: live)
        let selected = result.matches.filter { selection.includes($0.record, numbering: numbering) }
        let windowIDs = Set(selected.map(\.window.id))
        let apps = Set(profile.windows.filter { selection.includes($0, numbering: numbering) }.map(\.bundleID))
        // The planner's own sentence about a selected record with no window.
        // It names no window, so it is rebuilt the planner's way: one about a record outside the selection never comes
        // through, and `theUnplacedNoteIsKeptForSelectedRecordsOnly` drives
        // the real planner, so a change to its wording fails that test.
        var unplaced = Set<String>()
        for record in result.unmatchedRecords where selection.includes(record, numbering: numbering) {
            var message = "No window found for \(record.appName) (\(record.bundleID))"
            if let ordinal = record.spaceOrdinalOnDisplay {
                message += ", recorded on desktop \(numbering.number(display: record.displayUUID, ordinal: ordinal))"
            }
            unplaced.insert(message + "; left unplaced.")
        }
        return actions.filter { action in
            switch action {
            case .unminimize(let id), .exitFullScreen(let id), .enterFullScreen(let id),
                 .moveToSpace(let id, _, _), .setFrame(let id, _, _):
                return windowIDs.contains(id)
            case .unhideApp(let bundleID):
                // Unhiding is per app: on a desktop or screen selection it
                // would show the app's windows elsewhere too.
                return selection.desktop == nil && selection.display == nil && apps.contains(bundleID)
            case .limitation:
                return true
            case .notFound(let message):
                return unplaced.contains(message)
            case .wrongDesktop(_, let id), .missingDesktop(_, let id):
                return windowIDs.contains(id)
            case .cannotGrab(_, let ids):
                return !windowIDs.isDisjoint(with: ids)
            case .launch, .awaitWindows, .hideApp, .createDesktop, .note:
                return false
            }
        }
    }
}
