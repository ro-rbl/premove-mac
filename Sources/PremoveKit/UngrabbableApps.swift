import Foundation

/// An app macOS would not let Premove drag: every press on one of its windows
/// moved it 0pt (`DesktopMoveError.everyPressMissed`).
///
/// It holds for one login. Since macOS 27.2 the window server can stop
/// starting the drags that apps with a title bar of their own ask for (Chrome,
/// cmux), and it then refuses them all until the user logs out or restarts.
/// Kept by version alone, a fault of one login would be a skip for good: right
/// after a restart the same press moves both apps again.
public struct UngrabbableApp: Codable, Equatable, Sendable {
    public var bundleID: String
    public var version: String
    /// The login it was seen in (`LoginSession.id`). Nil in a file saved by an
    /// early version, which holds for no login.
    public var session: String?
    public var since: Date

    public init(bundleID: String, version: String, session: String?, since: Date) {
        self.bundleID = bundleID; self.version = version; self.session = session; self.since = since
    }
}

/// Apps whose windows are not dragged between desktops for now, so a Tidy or
/// restore stops spending ~3.7s a window (measured with cmux) on presses that
/// cannot work.
public struct UngrabbableApps: Codable, Equatable, Sendable {
    public var apps: [UngrabbableApp]

    public init(apps: [UngrabbableApp] = []) { self.apps = apps }

    /// A missing or unreadable file is nothing remembered, never an error.
    public static func load(from url: URL) -> UngrabbableApps {
        guard let data = try? Data(contentsOf: url),
              let apps = try? Self.decoder.decode(UngrabbableApps.self, from: data) else { return UngrabbableApps() }
        return apps
    }

    public func save(to url: URL) throws {
        try Self.encoder.encode(self).write(to: url, options: .atomic)
    }

    /// No version or no login, nothing remembered: an entry must be able to expire.
    public mutating func remember(bundleID: String, version: String?, session: String?, now: Date) {
        guard let version, let session else { return }
        if entry(bundleID: bundleID, version: version, session: session) != nil { return }
        apps.removeAll { $0.bundleID == bundleID }
        apps.append(UngrabbableApp(bundleID: bundleID, version: version, session: session, since: now))
    }

    public func entry(bundleID: String, version: String?, session: String?) -> UngrabbableApp? {
        guard let version, let session else { return nil }
        return apps.first { $0.bundleID == bundleID && $0.version == version && $0.session == session }
    }

    /// The plan of a full restore or an undo, the two that add desktops.
    ///
    /// The planner has to know which apps' windows stay before it plans. Their
    /// moves can be taken out of a finished plan, as `skipping` does, but the
    /// desktops added for them cannot: a list of actions does not say whom a
    /// desktop is for, and the leftovers were numbered after it.
    ///
    /// `movesWhole`: whether an app can be moved with all its windows at once.
    /// Which of them that would do for shows only in a plan, so one is made
    /// first as if everything could be dragged.
    public func planPlacement(profile: Profile, live: [LiveWindow], capabilities: PlannerCapabilities,
                              version: (String) -> String?, session: String?,
                              movesWhole: (String) -> Bool = { _ in false }) -> [RestoreAction] {
        func plan(leaving stay: Set<String>) -> [RestoreAction] {
            RestorePlanner.planPlacement(profile: profile, live: live, capabilities: capabilities, ungrabbable: stay)
        }
        let refused = whyTheyStay(live, version: version, session: session, timeZone: .current)
        let free = plan(leaving: [])
        guard !refused.isEmpty else { return free }
        let why = Self.exceptWhole(refused, live: live, actions: free, movesWhole: movesWhole)
        return Self.skipping(plan(leaving: Set(why.keys)), live: live, why: why)
    }

    /// The desktop moves of each remembered app become one `cannotGrab` row,
    /// where its first move was, unless it can go as a whole. Everything else,
    /// frame writes included, stays. For a plan that adds no desktop; one that
    /// may is made by `planPlacement`.
    public func skipping(_ actions: [RestoreAction], live: [LiveWindow], version: (String) -> String?, session: String?,
                         movesWhole: (String) -> Bool = { _ in false },
                         timeZone: TimeZone = .current) -> [RestoreAction] {
        let refused = whyTheyStay(live, version: version, session: session, timeZone: timeZone)
        return Self.skipping(actions, live: live,
                             why: Self.exceptWhole(refused, live: live, actions: actions, movesWhole: movesWhole))
    }

    /// Without the apps whose windows all go to one desktop: those are moved
    /// with no drag at all (`WholeApp`).
    private static func exceptWhole(_ why: [String: String], live: [LiveWindow], actions: [RestoreAction],
                                    movesWhole: (String) -> Bool) -> [String: String] {
        why.filter { app, _ in WholeApp.destination(of: app, live: live, after: actions) == nil || !movesWhole(app) }
    }

    /// The apps macOS will not let be dragged now, by bundle ID, and why.
    private func whyTheyStay(_ live: [LiveWindow], version: (String) -> String?, session: String?,
                             timeZone: TimeZone) -> [String: String] {
        var why: [String: String] = [:]
        for bundleID in Set(live.map(\.bundleID))
        where apps.contains(where: { $0.bundleID == bundleID && $0.session == session }) {   // a version is read from disk
            guard let entry = entry(bundleID: bundleID, version: version(bundleID), session: session) else { continue }
            why[bundleID] = "macOS has not let its windows be dragged since \(Self.day(entry.since, timeZone)), "
                          + "which logging out or restarting usually clears"
        }
        return why
    }

    private static func skipping(_ actions: [RestoreAction], live: [LiveWindow], why: [String: String]) -> [RestoreAction] {
        let byID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        /// The window and why it stays; nil when it can be dragged.
        func left(_ id: UInt32) -> (window: LiveWindow, why: String)? {
            guard let window = byID[id], let why = why[window.bundleID] else { return nil }
            return (window, why)
        }
        var skipped: [String: [UInt32]] = [:]
        for action in actions {
            if case .moveToSpace(let id, _, _) = action, let window = left(id)?.window {
                skipped[window.bundleID, default: []].append(id)
            }
        }
        var written: Set<String> = []
        return actions.flatMap { action -> [RestoreAction] in
            guard case .moveToSpace(let id, _, _) = action, let (window, why) = left(id) else { return [action] }
            guard written.insert(window.bundleID).inserted else { return [] }
            let ids = skipped[window.bundleID] ?? [id]
            let name = ids.count > 1 ? "\(window.appName) (\(ids.count) windows)" : window.appName
            return [.cannotGrab(message: "\(name): not moved between desktops — \(why); until then, drag "
                                       + "\(ids.count > 1 ? "them" : "it") across in Mission Control",
                                windowIDs: ids)]
        }
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    static func day(_ date: Date, _ timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
