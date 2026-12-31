import ApplicationServices
import Foundation
import PremoveKit

/// What one app said when asked for its list of windows.
enum WindowListAnswer<Window> {
    case windows([Window])
    /// It let the whole wait pass without answering.
    case silent
}

/// The apps that recently let every wait of a read pass without answering.
///
/// A walk reads every desktop, and an app that does not answer used to cost
/// three 2s waits on each one. Measured with one silent app: 6.7s per
/// desktop on 7 desktops, so one undo was still running after 45s, with the
/// mouse and keyboard locked.
struct SilentApps {
    /// Long enough for one restore. Not longer: an app that answers again, but
    /// slower than `shortPatience`, is only read in full once this has passed.
    static let remembered: TimeInterval = 60
    /// Seconds an app gets to answer.
    static let patience: Float = 2.0
    /// What an app on this list gets. A healthy one answers within 0.03s.
    static let shortPatience: Float = 0.5

    private var since: [pid_t: Date] = [:]

    func contains(_ pid: pid_t, at now: Date) -> Bool {
        guard let start = since[pid] else { return false }
        return now.timeIntervalSince(start) < Self.remembered
    }

    mutating func add(_ pid: pid_t, at now: Date) { since[pid] = now }
    mutating func remove(_ pid: pid_t) { since[pid] = nil }

    /// Whether a failed read means the app is not answering. An app that is
    /// still starting refuses at once with the same error. That costs no time,
    /// and it may answer a moment later, so it is not silent.
    static func isSilence(_ error: AXError, took: TimeInterval, patience: Float) -> Bool {
        error == .cannotComplete && took >= Double(patience) / 2
    }
}

/// Asks every app for its windows, and asks again those that came up short.
enum WindowListRounds {
    struct App {
        var pid: pid_t
        /// Windows the window server shows for it.
        var expected: Int
    }

    /// The best list each app gave, in the order of `apps`.
    ///
    /// An app gets `AXWindowSource.maxReadRounds` rounds. One that is already
    /// in `silent` gets a single short ask, and the full treatment again as
    /// soon as it answers that.
    static func read<Window>(_ apps: [App], silent: inout SilentApps,
                             now: () -> Date = { Date() },
                             pause: () -> Void = { usleep(150_000) },
                             ask: (_ app: Int, _ patience: Float, _ round: Int) -> WindowListAnswer<Window>)
        -> [[Window]] {
        var best = apps.map { _ in [Window]() }
        var answered = apps.map { _ in false }
        let start = now()
        let wasSilent = apps.map { silent.contains($0.pid, at: start) }

        for round in 0..<AXWindowSource.maxReadRounds {
            // Every app that still needs a read is asked at the same time. One
            // after another, apps that each hit the 2s timeout right after a
            // desktop switch made one desktop's scan take 13–50s.
            let toRead = apps.indices.filter {
                if round > 0, wasSilent[$0], !answered[$0] { return false }
                return AXWindowSource.needsAnotherRead(count: best[$0].count, expected: apps[$0].expected)
            }
            guard !toRead.isEmpty else { break }
            if round > 0 { pause() }
            let answers = ParallelMap.map(toRead) { index in
                ask(index, wasSilent[index] && !answered[index] ? SilentApps.shortPatience : SilentApps.patience, round)
            }
            for (index, answer) in zip(toRead, answers) {
                guard case .windows(let windows) = answer else { continue }
                answered[index] = true
                // Keep the best read seen: a later attempt can come back
                // emptier than an earlier one.
                if windows.count > best[index].count { best[index] = windows }
            }
        }

        let end = now()
        for index in apps.indices {
            if answered[index] {
                silent.remove(apps[index].pid)
            } else if !wasSilent[index] {
                // Only from here, never renewed by a short ask: otherwise an
                // app that has become slow would never be read in full again.
                silent.add(apps[index].pid, at: end)
            }
        }
        return best
    }
}
