import Foundation
import AppKit
import CoreGraphics

/// Which applications are running, answered freshly.
///
/// `NSWorkspace.shared.runningApplications` is refreshed by notifications
/// delivered on the MAIN thread's run loop. A CLI never pumps one, so in that
/// process the collection is frozen at whatever existed when it started — and
/// every app launched since is missing from it. That has cost this project four
/// separate defects, in launching, unhiding, launch detection, and the window
/// scan itself; `RunningAppsTests` lists them and guards the source against a
/// fifth.
///
/// The fix is not to replace the collection but to add to it. AppKit has no
/// "enumerate everything, freshly" call, so the missing apps are recovered from
/// the window server, which is never stale: every pid that owns an on-screen
/// window is turned back into an `NSRunningApplication` by pid.
///
/// The union matters in both directions. Window-owning pids alone would drop an
/// app whose only windows are minimized, since those are not in the on-screen
/// list — which is exactly the kind of window this tool exists to restore.
public enum RunningApps {

    /// Every running application this process can see, freshest first.
    public static func current() -> [NSRunningApplication] {
        merge(workspace: NSWorkspace.shared.runningApplications,
              fromWindows: windowOwningApps())
    }

    /// `current()`, narrowed to apps that put windows on screen — the ones a
    /// layout can contain.
    public static func regular() -> [NSRunningApplication] {
        current().filter { $0.activationPolicy == .regular }
    }

    /// Fresh objects for every app the bundle id names. Unlike the collection,
    /// this query is answered at call time.
    public static func matching(bundleID: String) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    }

    /// Deduplicated by pid, with the window-derived side first: it is the one
    /// that is current, and two entries for one process would make a caller
    /// enumerate its windows twice.
    static func merge(workspace: [NSRunningApplication],
                      fromWindows: [NSRunningApplication]) -> [NSRunningApplication] {
        var seen = Set<pid_t>()
        var result: [NSRunningApplication] = []
        for app in fromWindows + workspace where seen.insert(app.processIdentifier).inserted {
            result.append(app)
        }
        return result
    }

    private static func windowOwningApps() -> [NSRunningApplication] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return [] }
        var pids = Set<pid_t>()
        for window in list {
            if let pid = window[kCGWindowOwnerPID as String] as? pid_t { pids.insert(pid) }
        }
        return pids.compactMap { NSRunningApplication(processIdentifier: $0) }
    }
}
