import Foundation

/// What the corner note says after an action, and whether it goes away by
/// itself. It replaced a results box after every action:
/// good news fades, anything left undone stays until it is closed.
public struct ResultNote: Equatable, Sendable {
    public var headline: String
    /// One short sentence under the headline.
    public var line: String?
    /// The full report, shown only when asked for.
    public var details: String?
    public var staysUntilClosed: Bool

    public init(headline: String, line: String? = nil, details: String? = nil, staysUntilClosed: Bool = false) {
        self.headline = headline; self.line = line; self.details = details; self.staysUntilClosed = staysUntilClosed
    }

    /// Nil: until closed. Longer when there are details to reach for.
    public var secondsShown: Double? { staysUntilClosed ? nil : (details == nil ? 5 : 8) }

    /// After a restore, Tidy or undo. What was left out is said on the note
    /// itself: behind Details it would fade unseen. `about` opens the line,
    /// so a restore started by a shortcut says which layout it was.
    ///
    /// It stays when something went wrong. Two things are no news: an app
    /// already known to need the hand (cmux away from home would leave a note
    /// to close after every Tidy), and what Esc cut short.
    public static func outcome(_ report: RestoreReport, about: String? = nil) -> ResultNote {
        let line = ([about].compactMap { $0 } + report.remarks).joined(separator: " ")
        let wrong: Set<RowStatus> = [.failed, .wrongDesktop, .missingDesktop]
        return ResultNote(headline: report.headline, line: line.isEmpty ? nil : line, details: report.details,
                          staysUntilClosed: !report.stopped && report.rows.contains { wrong.contains($0.status) })
    }

    public static func recorded(name: String, replaced: Bool, windows: Int, desktops: Int) -> ResultNote {
        ResultNote(headline: replaced ? "Updated “\(name)”." : "Saved “\(name)”.",
                   line: "\(count(windows, "window")) on \(count(desktops, "desktop")).")
    }

    /// A window in full screen was not checked, which is not a difference.
    public static func check(name: String, rows: [DiffRow]) -> ResultNote {
        let different = rows.filter { $0.verdict != .ok && $0.verdict != .fullScreen }
        let unchecked = rows.filter { $0.verdict == .fullScreen }.count
        let skipped = unchecked > 0 ? " \(unchecked) in full screen \(unchecked == 1 ? "was" : "were") not checked." : ""
        guard different.isEmpty else {
            return ResultNote(headline: "\(different.count) of \(count(rows.count, "window")) "
                                      + "\(different.count == 1 ? "differs" : "differ") from “\(name)”.",
                              line: skipped.isEmpty ? nil : String(skipped.dropFirst()),
                              details: different.map { "• \($0.app) — \($0.verdict.rawValue)" }.joined(separator: "\n"),
                              staysUntilClosed: true)
        }
        let matching = rows.count - unchecked
        if matching == 0 && unchecked > 0 {
            return ResultNote(headline: "“\(name)” was not checked.", line: String(skipped.dropFirst()))
        }
        let all = matching == 1 ? "Its 1 window is" : "All \(matching) windows are"
        return ResultNote(headline: "“\(name)” matches.",
                          line: unchecked == 0 ? "\(all) where the layout says."
                                               : "\(count(matching, "window")) \(matching == 1 ? "matches" : "match")." + skipped)
    }

    /// `doing` is the running label, "Restoring “desk”…". The error is on the
    /// note whole when it fits, as the one about screens does: with a reason
    /// and what to do there is no box to open. A longer one gives its first
    /// line, and the rest in Details.
    public static func failure(doing: String, error: String) -> ResultNote {
        let lines = error.split(separator: "\n")
        let fits = error.count <= 300 && lines.count <= 5
        let first = lines.first.map(String.init) ?? error
        let line = fits ? error : first.count <= 160 ? first : first.prefix(159) + "…"
        return ResultNote(headline: doing.replacingOccurrences(of: "…", with: "") + " failed",
                          line: line, details: fits ? nil : error, staysUntilClosed: true)
    }

    private static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
}
