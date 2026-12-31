/// What a restore actually did, as opposed to what it was asked to do.
///
/// `placed` is only ever recorded after a read-back confirmed the window
/// landed. `approximate` means it was measured and missed. Neither is inferred
/// from the fact that an instruction was issued.
public enum RowStatus: String, Codable, Sendable, CaseIterable {
    /// `unreadable` is deliberately NOT `failed`. It records a window the scan
    /// could not enumerate — which may belong to an app the profile never
    /// mentioned — so counting it as a restore failure would make the exit code
    /// report a perfectly successful restore as broken whenever some unrelated
    /// background app had an Accessibility hiccup.
    /// A standing statement about what this macOS build cannot do — identical
    /// on every run, and carrying no information about what just happened.
    /// Separate from `note` so a result can lead with the outcome instead of
    /// three capability lines the user learns to skim past.
    /// `notFound`, `missingDesktop` and `cannotGrab` were split from `note` and
    /// `wrongDesktop` for the same reason: each asks something else of the user.
    case placed, approximate, failed, unreadable, launched, hidden, note, notFound, wrongDesktop, missingDesktop,
         cannotGrab, limitation
}

public struct ReportRow: Codable, Equatable, Sendable {
    public var status: RowStatus
    public var detail: String
    /// The windows it is about; none for an app, a desktop or a general remark.
    public var windows: [UInt32] = []
}

public struct RestoreReport: Codable, Equatable, Sendable {
    public private(set) var rows: [ReportRow] = []
    public init() {}

    public mutating func add(_ status: RowStatus, _ detail: String, windows: [UInt32] = []) {
        rows.append(ReportRow(status: status, detail: detail, windows: windows))
    }

    /// A row about one step on one window: "window 5" and what follows.
    public mutating func add(_ status: RowStatus, _ window: UInt32, _ step: String) {
        add(status, "window \(window)\(step)", windows: [window])
    }

    public var failed: [ReportRow] { rows.filter { $0.status == .failed } }

    /// One line saying what happened, for somewhere the user reads a result
    /// rather than a log — a dialog, a notification.
    ///
    /// Exists because a successful no-op restore rendered as "3 note" followed
    /// by three standing capability notes, and was reported as an error. Every
    /// word of it was true and the outcome was nowhere in the first line.
    ///
    /// Failures lead even when something also succeeded: the failure is the part
    /// the user has to act on, and "Placed 2 windows" on a restore that also
    /// failed one is true and misleading.
    public var headline: String {
        guard !rows.isEmpty else { return "Nothing to do." }
        let placed = placedWindows
        let placedPart = placed > 0 ? "Placed \(placed) window\(placed == 1 ? "" : "s")." : nil

        // The user pressed Esc. Saying every window is in place, or listing
        // failures first, would describe a restore that never finished.
        if stopped { return ["Stopped — you pressed Esc.", placedPart].compactMap { $0 }.joined(separator: " ") }

        let failed = windows([.failed]).count
        let other = rows.filter { $0.status == .failed && $0.windows.isEmpty }.count
        let wrongDesktop = windowCount(.wrongDesktop), missingDesktop = windowCount(.missingDesktop)
        let parts: [String?] = [
            failed == 0 ? nil : "\(failed) window\(failed == 1 ? "" : "s") could not be placed.",
            // An app that did not start, a desktop that could not be added.
            other == 0 ? nil : "\(other) \(failed > 0 ? "other " : "")thing\(other == 1 ? "" : "s") could not be done.",
            placedPart,
            // Before anything claims success: a window on the wrong desktop
            // cannot be moved on this build, so it needs no action and produced
            // no failure, and "every window was already in place" was said over
            // a layout that was half wrong.
            wrongDesktop == 0 ? nil
                : "\(wrongDesktop) window\(wrongDesktop == 1 ? " is" : "s are") on the wrong "
                + "desktop and cannot be moved — drag \(wrongDesktop == 1 ? "it" : "them") across "
                + "in Mission Control.",
            missingDesktop == 0 ? nil
                : missingDesktop == 1 ? "1 window belongs on a desktop that doesn’t exist now."
                : "\(missingDesktop) windows belong on desktops that don’t exist now.",
        ]
        let said = parts.compactMap { $0 }
        if !said.isEmpty { return said.joined(separator: " ") }

        // A window that is not open, a known app left where it is, an app shown
        // or hidden: nothing failed, but "every window was already in place"
        // would not be true.
        let leftOut: Set<RowStatus> = [.notFound, .cannotGrab, .hidden, .placed]
        if rows.contains(where: { leftOut.contains($0.status) }) { return "No windows were moved." }
        // No failures and nothing placed means every window was already where
        // the profile says. That is a success, and has to read like one.
        return "Nothing needed moving — every window was already in place."
    }

    /// Esc ended it: before anything moved, or between two steps.
    public var stopped: Bool { rows.contains { $0.status == .note && $0.detail.hasPrefix("Stopped:") } }

    /// Windows that ended where the layout has them. Not rows: a window that
    /// changes desktop takes two steps, and six of them would read "Placed 12
    /// windows."
    public var placedWindows: Int {
        windows([.placed, .approximate])
            .subtracting(windows([.failed, .wrongDesktop, .missingDesktop, .cannotGrab])).count
    }

    /// What was left out and the headline does not say, a short sentence each.
    public var remarks: [String] {
        func sentence(_ n: Int, _ noun: String, _ one: String, _ many: String) -> String? {
            n == 0 ? nil : n == 1 ? "1 \(noun) \(one)." : "\(n) \(noun)s \(many)."
        }
        return [sentence(windowCount(.cannotGrab), "window", "can only be moved by hand until you log out",
                         "can only be moved by hand until you log out"),
                sentence(windowCount(.notFound), "window", "was not found", "were not found"),
                sentence(slightlyOff, "window", "is slightly off", "are slightly off"),
                sentence(windowCount(.hidden), "app", "was hidden", "were hidden")].compactMap { $0 }
    }

    /// Judged by the last step: a window carried to another screen is framed
    /// there, moved to its desktop, and framed again.
    private var slightlyOff: Int {
        var last: [UInt32: RowStatus] = [:]
        for row in rows where row.status == .placed || row.status == .approximate {
            for id in row.windows { last[id] = row.status }
        }
        return last.values.filter { $0 == .approximate }.count
    }

    private func windows(_ statuses: Set<RowStatus>) -> Set<UInt32> {
        Set(rows.filter { statuses.contains($0.status) }.flatMap(\.windows))
    }

    /// A row that names no window is about one thing: a closed window, an app.
    private func windowCount(_ status: RowStatus) -> Int {
        windows([status]).count + rows.filter { $0.status == status && $0.windows.isEmpty }.count
    }

    /// Everything, for the command line: the counts, by step, and every row
    /// that is not a verified clean placement in full. A restore that
    /// half-worked has to say which half.
    public func rendered() -> String {
        guard !rows.isEmpty else { return "Nothing to do." }
        let counts = RowStatus.allCases.compactMap { status -> String? in
            let n = rows.filter { $0.status == status }.count
            return n > 0 ? "\(n) \(status.rawValue)" : nil
        }
        return ([counts.joined(separator: ", ")] + rows.filter { $0.status != .placed }.map { "  " + Self.inFull($0) })
            .joined(separator: "\n")
    }

    /// For the note's Details: the rows alone. No counts, which the note gave
    /// in windows ("6 placed" under "Placed 3 windows." reads as a mistake),
    /// and no standing limitations, which are the same every time. The command
    /// line keeps those: they explain why some things are never fixed.
    public var details: String? {
        let news = rows.filter { $0.status != .placed && $0.status != .limitation }
        return news.isEmpty ? nil : news.map(Self.inFull).joined(separator: "\n")
    }

    private static func inFull(_ row: ReportRow) -> String { "[\(row.status.rawValue)] \(row.detail)" }
}

extension RestoreReport {
    /// Rows for the windows taken out of full screen before the scan.
    public static let stoppedBeforeAnyMoveNote = "Stopped: you pressed Esc before any window moved."

    /// A restore Esc stopped during its scans: nothing changed, nothing to undo.
    public var stoppedBeforeAnyMove: Bool {
        rows.contains { $0.status == .note && $0.detail == Self.stoppedBeforeAnyMoveNote }
    }

    /// `putBack` go back into full screen without being placed (Restore Only).
    /// Written first, because it happened first.
    public mutating func addFullScreen(_ outcome: FullScreenOutcome, putBack: [UInt32] = []) {
        if !outcome.exited.isEmpty {
            rows.insert(ReportRow(status: .placed,
                                  detail: "took \(outcome.exited.count) window(s) out of full screen so they could be placed",
                                  windows: outcome.exited.filter { !putBack.contains($0) }), at: 0)
        }
        for failure in outcome.failures { add(.failed, failure) }
    }
}
