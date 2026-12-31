import Foundation

/// Windows to bring back with the app's own New Window item. After a restart an
/// app comes back with one window or none; Finder, Terminal and ChatGPT windows
/// carry no file that `DocumentReopen` could open again.
public enum WindowReopen {
    /// Most new windows one restore opens. Each takes ~0.3–1s (measured), and a
    /// mistaken plan should not flood the screen.
    public static let cap = 20

    /// Recorded windows with no live match, of an app that is running, that
    /// are not being reopened from their file and are not Chrome's (Chrome
    /// windows are opened per profile, `ChromeProfiles`). One entry per window
    /// to open, in record order.
    public static func missing(recorded: [WindowRecord], live: [LiveWindow],
                               running: Set<String>, reopenedFromFile: [WindowRecord]) -> [WindowRecord] {
        var handled = reopenedFromFile
        let unmatched = Matcher.match(records: recorded, live: live).unmatchedRecords.filter { record in
            guard running.contains(record.bundleID), record.bundleID != ChromeProfiles.bundleID else { return false }
            if let index = handled.firstIndex(of: record) { handled.remove(at: index); return false }
            return true
        }
        return Array(unmatched.prefix(cap))
    }
}
