import Foundation

/// Looking again after windows were opened, without walking every desktop.
///
/// Measured: the walk after launching four apps took
/// 7.7s of a 39s restore. Launched apps, reopened files and New Window open
/// on the desktop on screen, so reading that one desktop and keeping the rest
/// of the walk from before the launches is the same world — unless an app put
/// a window somewhere else (macOS can restore an app's windows onto their old
/// desktops). The window server lists windows on every desktop, so that case
/// is caught and the full walk runs instead.
public enum QuickRescan {
    /// True when a changed app has a window that neither the earlier walk nor
    /// the desktop on screen saw: it opened somewhere else, so walk.
    public static func needsFullWalk(changedAppWindows: Set<UInt32>, previous: [LiveWindow],
                                     visible: [LiveWindow]) -> Bool {
        let seen = Set(previous.map(\.id)).union(visible.map(\.id))
        return !changedAppWindows.isSubset(of: seen)
    }

    /// The earlier walk with the desktop on screen read again: windows seen
    /// now replace their earlier reading, windows that no longer exist go, and
    /// a file the earlier reading knew (a Finder folder) carries over.
    /// `existing`: every window id the window server lists now.
    public static func merge(previous: [LiveWindow], visible: [LiveWindow],
                             existing: Set<UInt32>) -> [LiveWindow] {
        let before = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let fresh = visible.map { window -> LiveWindow in
            guard window.documentURL == nil, let file = before[window.id]?.documentURL else { return window }
            var copy = window
            copy.documentURL = file
            return copy
        }
        let seenNow = Set(visible.map(\.id))
        let kept = previous.filter { !seenNow.contains($0.id) && existing.contains($0.id) }
        return DesktopScanMerge.merge([kept, fresh])
    }
}
