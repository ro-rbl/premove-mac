/// Planning a walk across every desktop, and merging what each desktop's scan
/// saw into one layout.
///
/// Why this exists: Accessibility enumerates only the desktop currently on
/// screen. Measured directly — Terminal had five windows on desktop 2 and
/// `System Events` reported it as having none, while the window server listed
/// all five. So `record` could only ever capture the desktop in front of the
/// user, and a "full layout" was quietly one fifth of one.
///
/// Everything here is pure. The switching itself lives in `PremoveSystem`,
/// because only the order, the return target and the merge have decisions in
/// them worth pinning down with tests.

public struct DesktopWalk: Equatable, Sendable {
    public struct Step: Equatable, Sendable {
        public var spaceID: UInt64
        /// 1-based, in the display's on-screen desktop order.
        public var ordinal: Int
        /// False only for the desktop already on screen when the walk begins.
        public var needsSwitch: Bool

        public init(spaceID: UInt64, ordinal: Int, needsSwitch: Bool) {
            self.spaceID = spaceID; self.ordinal = ordinal; self.needsSwitch = needsSwitch
        }
    }

    public var displayUUID: String
    public var steps: [Step]
    /// The space to put back on screen when the walk ends, whatever happens.
    /// `nil` when the current space could not be read: there is then no
    /// evidence of where the user was, and guessing would strand them
    /// somewhere they never chose.
    public var returnTo: UInt64?

    public init(displayUUID: String, steps: [Step], returnTo: UInt64?) {
        self.displayUUID = displayUUID; self.steps = steps; self.returnTo = returnTo
    }
}

public enum DesktopWalkPlanner {

    /// Orders one display's desktops for a walk.
    ///
    /// The desktop already showing goes first. Walking in plain ordinal order
    /// instead would switch away from it and switch back to it partway through,
    /// paying for a transition that buys nothing — and each one costs ~0.8s.
    ///
    /// `currentSpace` may be a space that is not a desktop at all (a full-screen
    /// app owns its own space). That space is not walked, but it is still the
    /// place the user was, so it is still the place to return them to.
    public static func plan(displayUUID: String,
                            userSpaces: [UInt64],
                            currentSpace: UInt64?) -> DesktopWalk {
        let ordered = userSpaces.enumerated().map { (space: $0.element, ordinal: $0.offset + 1) }
        let startsHere = currentSpace.map { current in ordered.contains { $0.space == current } } ?? false

        var sequence = ordered
        if startsHere, let current = currentSpace, let at = ordered.firstIndex(where: { $0.space == current }) {
            sequence = [ordered[at]] + ordered.enumerated().filter { $0.offset != at }.map(\.element)
        }

        let steps = sequence.enumerated().map { position, entry in
            DesktopWalk.Step(spaceID: entry.space,
                             ordinal: entry.ordinal,
                             needsSwitch: !(position == 0 && startsHere))
        }
        return DesktopWalk(displayUUID: displayUUID, steps: steps, returnTo: currentSpace)
    }
}

public enum DesktopScanMerge {

    /// Folds one scan per desktop into a single layout.
    ///
    /// Two things have to happen here that a plain concatenation gets wrong.
    ///
    /// **Deduplication.** A window pinned to every desktop is seen by every
    /// desktop's scan. Concatenating puts five copies of it in the profile, and
    /// restore then tries to place the same window five times.
    ///
    /// **Renumbering `indexInApp`.** Each scan numbers an app's windows from
    /// zero independently, so the same app's window on desktop 1 and on
    /// desktop 2 both arrive as index 0. `Matcher.score` treats an equal
    /// `indexInApp` as its last usable signal (10 points) for windows whose
    /// titles cannot separate them — untitled Stickies notes are exactly that
    /// case, and people keep several of them open. A collision there
    /// makes the matcher pair a window with the wrong desktop's record. After
    /// merging, the index means "this app's Nth window, counting across
    /// desktops in desktop order", which is unique again.
    ///
    /// The output order is a total order over intrinsic properties, so two
    /// records of an unchanged machine come out identical no matter which
    /// desktop the user happened to be standing on when they ran it. Windows
    /// with no ordinal (pinned everywhere, or on a full-screen space) sort
    /// first, as they belong to no single desktop.
    public static func merge(_ scans: [[LiveWindow]]) -> [LiveWindow] {
        var seen = Set<UInt32>()
        var unique: [LiveWindow] = []
        for scan in scans {
            for window in scan where seen.insert(window.id).inserted {
                unique.append(window)
            }
        }

        func sortKey(_ w: LiveWindow) -> (String, Int, Int, UInt32) {
            (w.bundleID, w.spaceOrdinalOnDisplay ?? Int.min, w.indexInApp, w.id)
        }
        unique.sort { sortKey($0) < sortKey($1) }

        var nextIndex: [String: Int] = [:]
        return unique.map { window in
            var renumbered = window
            let next = nextIndex[window.bundleID, default: 0]
            renumbered.indexInApp = next
            nextIndex[window.bundleID] = next + 1
            return renumbered
        }
    }
}
