/// Saving the layout automatically before a restart (an OS update, a shutdown,
/// a logout), so the user never has to remember to record first.
public enum AutoSave {
    public static let name = "before-restart"
    public static let previousName = "before-restart-previous"
    public static let partialName = "before-restart-partial"
    /// Every name the auto-save writes, newest-meaning first.
    public static let allNames = [name, previousName, partialName]

    /// How many low counts in a row are believed: one low snapshot may be apps
    /// already quitting, several in a row means windows really were closed.
    public static let lowRunToTrust = 3

    public enum Decision: Equatable, Sendable {
        /// Save as `before-restart`, moving the old one to `before-restart-previous`.
        case save
        /// Too few windows compared with the snapshot it would replace: save as
        /// `before-restart-partial` and leave the good one alone.
        case partial
    }

    /// `lowRunBefore` counts the snapshots just before this one that were
    /// themselves judged partial.
    public static func decide(windows: Int, existing: Int?, lowRunBefore: Int) -> Decision {
        guard let existing, existing > 0 else { return .save }
        if Double(windows) >= 0.7 * Double(existing) { return .save }
        return lowRunBefore + 1 >= lowRunToTrust ? .save : .partial
    }
}

import Foundation

extension AutoSave {
    /// How long after boot the pre-restart snapshot stays untouchable by the timer.
    public static let protectionAfterBoot: TimeInterval = 24 * 3600

    /// True when the periodic snapshot must skip: the saved `before-restart` is
    /// from before this boot — the layout the user will want back after an
    /// update — and the boot is recent. A restart or shutdown (and
    /// `premove autosave`) still replace it, with the old one kept as
    /// `before-restart-previous`.
    public static func timerMustNotOverwrite(savedAt: Date?, bootedAt: Date?, now: Date) -> Bool {
        guard let savedAt, let bootedAt else { return false }
        return savedAt < bootedAt && now.timeIntervalSince(bootedAt) < protectionAfterBoot
    }
}

extension AutoSave {
    /// Why the 10-minute timer should not save now, or nil to go ahead.
    ///
    /// With the display asleep or the screen locked a scan sees no displays
    /// and no windows ("the scan saw 0 display(s)"), so there is nothing to
    /// save. The power-off save is unaffected.
    public static func timerSkipReason(displayAsleep: Bool, screenLocked: Bool) -> String? {
        if displayAsleep { return "display asleep" }
        if screenLocked { return "screen locked" }
        return nil
    }
}

extension AutoSave {
    /// Sent by macOS (loginwindow) when a restart, shutdown or logout has been
    /// confirmed, just before it starts quitting apps. Undocumented; seen in
    /// the system log about 1ms before the quitting began and 7s
    /// before `willPowerOff` reached Premove. Not `restartInitiated`, which
    /// comes before the "are you sure" box: a cancelled restart would then
    /// replace the save from before the last one.
    public static let logoutBeginsNotice = "com.apple.logoutContinued"

    /// True when `willPowerOff` need not save: the save made as the quitting
    /// began is the good one, and by now the windows are gone. Ten minutes, so
    /// a logout that an app cancelled does not count for a later one.
    public static func lateSaveIsRedundant(earlySavedAt: Date?, now: Date) -> Bool {
        guard let earlySavedAt else { return false }
        return now.timeIntervalSince(earlySavedAt) < 600
    }

    /// What one tick of the timer does. `skip` says why nothing is saved.
    public struct TimerStep: Equatable, Sendable {
        /// Read titles, files and Finder folders into the cache first.
        public var refresh: Bool
        public var skip: String?
        public init(refresh: Bool, skip: String?) { self.refresh = refresh; self.skip = skip }
    }

    /// On the protected day after a boot nothing is saved, but the cache is
    /// still filled: the save as a logout begins has no time to read it.
    public static func timerStep(asleepOrLocked: String?, protected: Bool) -> TimerStep {
        if let asleepOrLocked { return TimerStep(refresh: false, skip: asleepOrLocked) }
        return TimerStep(refresh: true, skip: protected ? "pre-restart save protected for 24h after boot" : nil)
    }

    public enum Trigger: String, Sendable { case timer, powerOff = "power-off", logoutBegins = "logout-begins", manual }
    public enum LogResult: Equatable, Sendable {
        case saved(windows: Int, as: String)
        case skipped(String)
        case failed(String)
    }

    /// One line of `autosave.log`, so a save that did not happen can be
    /// explained afterwards.
    public static func logLine(at date: Date, trigger: Trigger, result: LogResult) -> String {
        let stamp = ISO8601DateFormatter().string(from: date)
        switch result {
        case .saved(let windows, let name): return "\(stamp) \(trigger.rawValue) saved \(windows) window(s) as \(name)"
        case .skipped(let why): return "\(stamp) \(trigger.rawValue) skipped: \(why)"
        case .failed(let why): return "\(stamp) \(trigger.rawValue) failed: \(why)"
        }
    }
}
