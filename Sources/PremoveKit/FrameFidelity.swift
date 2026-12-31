import Foundation

/// What an app actually does with a frame it was asked for.
///
/// The executor's 2pt tolerance is the line between
/// reporting a false "did not land" and accepting a silently wrong restore, and
/// it would otherwise rest on a guess. This is the pure half of measuring it:
/// samples in, a per-app verdict out, so the arithmetic can be enumerated in
/// tests rather than trusted on a live screen.

public enum SizeRefusal: Equatable, Sendable {
    /// The window came back bigger than asked for in every dimension: the app
    /// has a minimum size and the request was under it.
    case refusedToGoThatSmall
    /// The window came back smaller in every dimension: a maximum size, or a
    /// display that cannot hold what was asked for.
    case refusedToGoThatBig
}

/// One window, asked for one frame, read back once. `actual` is nil when the
/// read-back failed — which is unmeasured, never "exact".
public struct FidelitySample: Equatable, Sendable, Codable {
    public var bundleID: String
    public var appName: String
    public var windowTitle: String
    public var target: Rect
    public var actual: Rect?

    public init(bundleID: String, appName: String, windowTitle: String,
                target: Rect, actual: Rect?) {
        self.bundleID = bundleID; self.appName = appName; self.windowTitle = windowTitle
        self.target = target; self.actual = actual
    }

    /// Position and size are kept apart deliberately. A size quantised to a
    /// character cell is cosmetic; an origin 8pt from where it was asked for is
    /// the feature failing. One combined number lets the first excuse the second.
    public var worstPosition: Double? {
        guard let actual else { return nil }
        return max(abs(actual.x - target.x), abs(actual.y - target.y))
    }

    public var worstSize: Double? {
        guard let actual else { return nil }
        return max(abs(actual.width - target.width), abs(actual.height - target.height))
    }

    /// An app declining a size outright, as opposed to missing one.
    ///
    /// A clamp is uniform: every dimension lands on the same side of what was
    /// asked for. Chrome answers 400x300 with 500x375 and Finder with 454x308 —
    /// no tolerance fixes that, and re-asking never will, so it is a different
    /// report from a window that drifted. A window that came back wider but
    /// shorter is NOT a clamp and is deliberately left unclassified, because
    /// calling it one would excuse a genuine placement failure.
    public var sizeRefusal: SizeRefusal? {
        guard let actual else { return nil }
        if actual.width >= target.width && actual.height >= target.height
            && (actual.width > target.width || actual.height > target.height) {
            return .refusedToGoThatSmall
        }
        if actual.width <= target.width && actual.height <= target.height
            && (actual.width < target.width || actual.height < target.height) {
            return .refusedToGoThatBig
        }
        return nil
    }

    /// The single number a tolerance has to admit.
    public var worst: Double? {
        guard let position = worstPosition, let size = worstSize else { return nil }
        return max(position, size)
    }
}

public struct AppFidelity: Equatable, Sendable {
    public var bundleID: String
    public var appName: String
    /// Every sample taken, readable or not.
    public var samples: Int
    /// Samples whose read-back failed. Reported rather than folded into the
    /// deltas, so an app that cannot be measured never looks like an app that
    /// placed perfectly.
    public var unreadable: Int
    public var worstPosition: Double?
    public var worstSize: Double?

    public var worst: Double? {
        guard let position = worstPosition, let size = worstSize else { return nil }
        return max(position, size)
    }
}

public enum FrameFidelity {

    /// One row per app, each scored by its WORST sample — a mean or a last-wins
    /// would hide the single placement that missed, which is the only one that
    /// matters. Ranked worst first; an app with nothing readable sorts to the
    /// top rather than to the bottom, because unmeasured is not a good result.
    public static func summarize(_ samples: [FidelitySample]) -> [AppFidelity] {
        var byApp: [String: AppFidelity] = [:]
        for sample in samples {
            var row = byApp[sample.bundleID]
                ?? AppFidelity(bundleID: sample.bundleID, appName: sample.appName,
                               samples: 0, unreadable: 0, worstPosition: nil, worstSize: nil)
            row.samples += 1
            if let position = sample.worstPosition, let size = sample.worstSize {
                row.worstPosition = max(row.worstPosition ?? 0, position)
                row.worstSize = max(row.worstSize ?? 0, size)
            } else {
                row.unreadable += 1
            }
            byApp[sample.bundleID] = row
        }
        return byApp.values.sorted {
            let left = $0.worst ?? .infinity, right = $1.worst ?? .infinity
            if left != right { return left > right }
            return $0.bundleID < $1.bundleID
        }
    }

    /// How a miss should be worded in a restore report.
    ///
    /// Measured across six apps: position is exact every time, and every app
    /// honours its OWN size exactly. Every residual came from asking for a size
    /// the app does not offer — Chrome and Finder will not go below a minimum,
    /// Calculator will not grow, Terminal rounds to a character cell. The first
    /// three are permanent, so "asked X, got Y" invites a re-run that cannot
    /// ever help; the last is a genuine miss and is left sounding like one.
    public static func explainMiss(target: Rect, actual: Rect) -> String {
        let sample = FidelitySample(bundleID: "", appName: "", windowTitle: "",
                                    target: target, actual: actual)
        let numbers = "asked \(describe(target)), got \(describe(actual))"
        switch sample.sizeRefusal {
        case .refusedToGoThatSmall:
            return numbers + " — the app will not go that small, so this is as close as it can get"
        case .refusedToGoThatBig:
            return numbers + " — the app will not go that big, so this is as close as it can get"
        case nil:
            return numbers
        }
    }

    static func describe(_ rect: Rect) -> String {
        String(format: "%.0f,%.0f %.0fx%.0f", rect.x, rect.y, rect.width, rect.height)
    }

    /// The smallest tolerance under which every readable sample counts as
    /// placed — i.e. exactly the largest observed miss.
    ///
    /// nil when nothing was readable: zero would read as "every app is exact",
    /// derived from no measurement at all. Unreadable samples are excluded
    /// rather than treated as infinite; `AppFidelity.unreadable` carries them,
    /// because no tolerance can fix a window that cannot be read back.
    public static func smallestToleranceAdmittingEverySample(_ samples: [FidelitySample]) -> Double? {
        samples.compactMap(\.worst).max()
    }
}
