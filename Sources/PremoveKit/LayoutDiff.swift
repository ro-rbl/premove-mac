import Foundation

/// What turns "restore works" into output that can be read rather than a claim.
public enum DiffVerdict: String, Sendable, CaseIterable {
    case ok, wrongDisplay, drifted, wrongDesktop, missing, stray
    /// Not found, but its app has a window in full screen now: verify does
    /// not take windows out of full screen, so this one was not checked.
    /// Not a mismatch, and not "missing" either.
    case fullScreen
}

public struct DiffRow: Equatable, Sendable {
    public var app: String
    public var title: String
    public var expected: Rect
    public var actual: Rect?
    public var deltaPoints: Int
    public var expectedDesktop: Int?
    public var actualDesktop: Int?
    public var verdict: DiffVerdict
}

public enum LayoutDiff {

    /// `numbering` turns the Desktop column into Mission Control's numbers;
    /// verdicts are decided on per-display numbers before that.
    public static func compare(profile: Profile, live: [LiveWindow], tolerance: Double,
                               numbering: DesktopNumbering? = nil,
                               appsInFullScreen: Set<String> = []) -> [DiffRow] {
        let result = Matcher.match(records: profile.windows, live: live)
        var rows: [DiffRow] = []
        func shown(_ ordinal: Int?, _ display: String) -> Int? {
            ordinal.map { numbering.number(display: display, ordinal: $0) }
        }

        for match in result.matches {
            let expected = match.record.frameInDisplay
            let actual = match.window.frameInDisplay
            let delta = max(max(abs(actual.x - expected.x), abs(actual.y - expected.y)),
                            max(abs(actual.width - expected.width), abs(actual.height - expected.height)))

            // Frame drift outranks a desktop mismatch: a window of the wrong
            // size in the right place is the more visible problem, and showing
            // one verdict per row keeps the table readable.
            let verdict: DiffVerdict
            if match.window.displayUUID != match.record.displayUUID {
                // First: frames are stored relative to their display, so a
                // window on the MacBook at the spot it had on the iMac reads
                // as zero drift — and its desktop number belongs to the other
                // display. Neither comparison means anything until it is on
                // the right display.
                verdict = .wrongDisplay
            } else if delta > tolerance {
                verdict = .drifted
            } else if let expectedDesktop = match.record.spaceOrdinalOnDisplay,
                      let actualDesktop = match.window.spaceOrdinalOnDisplay,
                      expectedDesktop != actualDesktop {
                // Reading a window's desktop works even where moving it does
                // not, so this is where a wrong-desktop window gets
                // surfaced for the user to fix by hand. Both ordinals must be
                // known — a nil live ordinal means "not observable", and
                // treating that as a mismatch would mark every window wrong and
                // drown the real signal.
                verdict = .wrongDesktop
            } else {
                verdict = .ok
            }

            rows.append(DiffRow(app: match.record.appName, title: match.record.title,
                                expected: expected, actual: actual,
                                deltaPoints: Int(delta.rounded()),
                                expectedDesktop: shown(match.record.spaceOrdinalOnDisplay, match.record.displayUUID),
                                actualDesktop: shown(match.window.spaceOrdinalOnDisplay, match.window.displayUUID),
                                verdict: verdict))
        }

        for record in result.unmatchedRecords {
            rows.append(DiffRow(app: record.appName, title: record.title,
                                expected: record.frameInDisplay, actual: nil,
                                deltaPoints: -1,
                                expectedDesktop: shown(record.spaceOrdinalOnDisplay, record.displayUUID), actualDesktop: nil,
                                verdict: appsInFullScreen.contains(record.bundleID) ? .fullScreen : .missing))
        }

        // Strays: live windows whose app appears nowhere in the profile.
        // "Does the layout match" is not answered by looking only at the windows
        // the profile knows about; a window that should not be there is part of
        // the answer.
        // Sorted. `Matcher.strays` preserves the raw scan order, which is AX
        // enumeration order — and that is not stable across runs, the very
        // reason the matched side canonicalises before assigning. An unsorted
        // stray list means two verify runs against an unchanged layout render
        // the table in different orders, which makes the output useless for
        // diffing.
        for stray in result.strays.sorted(by: {
            if $0.bundleID != $1.bundleID { return $0.bundleID < $1.bundleID }
            if $0.title != $1.title { return $0.title < $1.title }
            return $0.id < $1.id
        }) {
            rows.append(DiffRow(app: stray.appName, title: stray.title,
                                expected: stray.frameInDisplay, actual: stray.frameInDisplay,
                                deltaPoints: -1,
                                expectedDesktop: nil, actualDesktop: shown(stray.spaceOrdinalOnDisplay, stray.displayUUID),
                                verdict: .stray))
        }
        return rows
    }

    public static func render(_ rows: [DiffRow]) -> String {
        guard !rows.isEmpty else { return "Profile has no windows." }
        var lines = ["| App | Window | Expected | Actual | Delta | Desktop | Verdict |",
                     "|---|---|---|---|---|---|---|"]
        for row in rows {
            let expected = describe(row.expected)
            let actual = row.actual.map(describe) ?? "—"
            let delta = row.deltaPoints < 0 ? "—" : "\(row.deltaPoints)pt"
            let desktop: String
            switch (row.expectedDesktop, row.actualDesktop) {
            case (let want?, let got?): desktop = want == got ? "\(want)" : "\(want) -> \(got)"
            case (let want?, nil):      desktop = "\(want) -> ?"
            case (nil, let got?):       desktop = "? -> \(got)"
            case (nil, nil):            desktop = "—"
            }
            lines.append("| \(row.app) | \(row.title.prefix(30)) | \(expected) | \(actual) | \(delta) | \(desktop) | \(row.verdict.rawValue) |")
        }
        let ok = rows.filter { $0.verdict == .ok }.count
        lines.append("")
        lines.append("\(ok)/\(rows.count) window(s) match the profile.")

        // Name every non-ok verdict present, so the table is not the only place
        // a problem appears.
        let problems = DiffVerdict.allCases.filter { verdict in
            verdict != .ok && verdict != .fullScreen && rows.contains { $0.verdict == verdict }
        }
        if !problems.isEmpty {
            lines.append("Not matching: " + problems.map { verdict in
                "\(rows.filter { $0.verdict == verdict }.count) \(verdict.rawValue)"
            }.joined(separator: ", "))
        }
        let inFullScreen = rows.filter { $0.verdict == .fullScreen }.count
        if inFullScreen > 0 {
            lines.append("Not checked: \(inFullScreen) in full screen (verify does not take windows out of full screen)")
        }
        return lines.joined(separator: "\n")
    }

    private static func describe(_ frame: Rect) -> String {
        "\(Int(frame.x)),\(Int(frame.y)) \(Int(frame.width))x\(Int(frame.height))"
    }
}
