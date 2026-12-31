import Foundation

public struct Match: Equatable, Sendable {
    public var record: WindowRecord
    public var window: LiveWindow
    public var score: Int
}

public struct MatchResult: Equatable, Sendable {
    public var matches: [Match]
    public var unmatchedRecords: [WindowRecord]
    /// Live windows whose app appears nowhere in the profile.
    public var strays: [LiveWindow]
    /// Live windows of a recorded app that no record claimed — more windows
    /// open now than when the layout was recorded.
    public var extras: [LiveWindow] = []
}

/// Pairs recorded windows with the live windows that are "the same window".
///
/// There is no window identity that survives a restart — CGWindowIDs are
/// reissued — so matching is a scored guess. It degrades deliberately: exact
/// title, then normalised title, then token overlap, then position, and
/// finally a floor that guarantees any window of a recorded app can still be
/// placed. The floor matters more than it looks: without it a renamed window
/// would be left unplaced rather than merely imperfectly placed.
public enum Matcher {

    /// Any pair sharing a bundle ID scores at least this, so order always works
    /// as a fallback and no window of a recorded app is left unplaced.
    static let sameAppFloor = 1

    /// Added when a record and a window are known to be on the same desktop.
    ///
    /// Reported from a live restore: two Finder windows both titled "Recents",
    /// one on desktop 3 and one on desktop 4, came back as a MIRRORED pair of
    /// wrong-desktop rows. Every pairing scored 100 and the tie went to sort
    /// order, when the other pairing put both windows where they belonged.
    ///
    /// Sized to settle ties and nothing else. The tiers are 100 / 80 / 40–70 /
    /// 10 / 1, and 5 moves no score across a tier boundary: 75 < 80, 15 < 40,
    /// 6 < 10. A window with the right title on the wrong desktop must still
    /// beat a differently-titled window that happens to sit on the right one,
    /// or dragging a window between desktops would re-pair the whole app.
    static let sameDesktopBonus = 5

    /// A pairing that must never be made, whatever else scores: two windows
    /// of different Chrome profiles — a work window placed where the
    /// personal one belongs. Negative, so the assignment never picks it, and
    /// the same-app floor cannot rescue it.
    static let forbidden = -1

    static func score(_ record: WindowRecord, _ window: LiveWindow) -> Int {
        if let a = ChromeProfiles.name(bundleID: record.bundleID, title: record.title),
           let b = ChromeProfiles.name(bundleID: window.bundleID, title: window.title), a != b {
            return forbidden
        }
        var total = titleScore(record, window)
        // The same file is the same window, whatever the title says now: an
        // Xcode title follows the file in its editor. As strong as an exact title.
        // Files only: two Chrome windows on the same web page are not one window.
        if let a = record.documentURL, let b = window.documentURL, a == b, a.hasPrefix("file://") {
            total = max(total, 100)
        }
        // Both ordinals must be KNOWN. nil means the desktop could not be read,
        // and treating that as agreement would invent a reason to prefer one
        // pairing over another.
        // And on the same display: desktop 2 of the MacBook is not desktop 2
        // of the iMac.
        if let recorded = record.spaceOrdinalOnDisplay,
           let actual = window.spaceOrdinalOnDisplay, recorded == actual,
           record.displayUUID == window.displayUUID {
            total += sameDesktopBonus
        }
        return total
    }

    static func titleScore(_ record: WindowRecord, _ window: LiveWindow) -> Int {
        if record.title == window.title { return 100 }

        let a = TitleNormalizer.normalize(record.title, appName: record.appName)
        let b = TitleNormalizer.normalize(window.title, appName: window.appName)
        if !a.isEmpty, a == b { return 80 }

        let ta = TitleNormalizer.tokens(a), tb = TitleNormalizer.tokens(b)
        let union = ta.union(tb).count
        if union > 0 {
            let jaccard = Double(ta.intersection(tb).count) / Double(union)
            if jaccard >= 0.6 {
                return 40 + Int(((jaccard - 0.6) / 0.4) * 30)
            }
        }

        // The same spot on the same display: stronger evidence than the
        // window's position in its app's list, which shifts whenever a
        // window opens or closes. Seen with Finder:
        // a record whose title no window had any more was paired by index
        // with a window 410pt away, while another window sat exactly on its
        // recorded frame. Below every title tier (40), so a title still wins.
        if sameSpot(record, window) { return sameSpotScore }
        if record.indexInApp == window.indexInApp { return 10 }
        return sameAppFloor
    }

    /// The tier for an untitled match at the recorded frame. Above index
    /// (10) by more than one index pairing can add, below the title tiers.
    static let sameSpotScore = 30

    /// Same display, and every edge within 2pt of the recorded frame.
    static func sameSpot(_ record: WindowRecord, _ window: LiveWindow) -> Bool {
        guard record.displayUUID == window.displayUUID else { return false }
        let a = record.frameInDisplay, b = window.frameInDisplay
        return abs(a.x - b.x) <= 2 && abs(a.y - b.y) <= 2
            && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    /// Above this many windows for one app, fall back to greedy. The exact
    /// search is O(n · 2^m · m), which is trivial at realistic window counts
    /// and would not be beyond them.
    static let maxExactWindows = 12

    /// Best total-score assignment of one app's records to its live windows.
    ///
    /// Greedy first-come-first-served is not good enough here. Taking the
    /// single best pair first can strand a better overall pairing: with pair
    /// scores (r0,w0)=90, (r1,w0)=85, (r0,w1)=80, (r1,w1)=10, greedy takes
    /// 90 and is then forced into 10 for a total of 100, while 85+80=165 is
    /// available. Two windows of one app with similar titles — browsers,
    /// editors, terminals — is the common case, not a corner one, and the
    /// cost of getting it wrong is two windows swapped on screen.
    ///
    /// Every score is >= sameAppFloor, i.e. strictly positive, so maximising
    /// the total also maximises how many records get placed.
    static func assign(records: [(index: Int, record: WindowRecord)],
                       windows: [LiveWindow]) -> [(recordIndex: Int, window: LiveWindow, score: Int)] {
        let scores = records.map { pair in windows.map { score(pair.record, $0) } }
        // Scores decide; nearness only breaks ties between equal totals
        // (without it, two Finder windows with the same title can land in
        // each other's spots, because every pairing scores the same and the
        // tie goes to sort order). Scaled so all of one app's nearness together is worth less
        // than one score point.
        let composite = records.indices.map { r in
            windows.indices.map { w -> Int in
                let base = scores[r][w]
                guard base >= 0 else { return base }
                return base * tieScale + nearness(records[r].record, windows[w])
            }
        }
        return bestAssignment(scores: composite).map {
            (records[$0.row].index, windows[$0.column], scores[$0.row][$0.column])
        }
    }

    /// Larger than `maxNearness` times the most windows the exact search
    /// handles, so nearness can never outweigh a score point.
    static let tieScale = 1_000_000
    static let maxNearness = 999

    /// 0…999: how close the window is now to where the record had it.
    /// On another display it is not close at all.
    static func nearness(_ record: WindowRecord, _ window: LiveWindow) -> Int {
        guard record.displayUUID == window.displayUUID else { return 0 }
        let a = record.frameInDisplay, b = window.frameInDisplay
        let distance = abs(a.x - b.x) + abs(a.y - b.y) + abs(a.width - b.width) + abs(a.height - b.height)
        return max(0, maxNearness - Int(distance / 4))
    }

    /// The assignment itself, over a plain score matrix so it can be tested
    /// directly rather than only through whatever scores real titles happen to
    /// produce. `scores[r][w]` is the score for pairing record r with window w.
    /// Returns at most one window per record and one record per window.
    static func bestAssignment(scores: [[Int]]) -> [(row: Int, column: Int, score: Int)] {
        let n = scores.count
        let m = scores.first?.count ?? 0
        guard n > 0, m > 0 else { return [] }
        guard m <= maxExactWindows else { return greedyAssignment(scores: scores) }

        let full = 1 << m
        var current = [Int](repeating: Int.min, count: full)
        current[0] = 0
        // choice[i * full + mask] = the decision that produced `mask` at step i:
        // -1 means the record was left unplaced, otherwise the window index.
        var choice = [Int](repeating: -1, count: n * full)

        for i in 0..<n {
            var next = [Int](repeating: Int.min, count: full)
            for mask in 0..<full where current[mask] != Int.min {
                // Leaving this record unplaced, considered first so that ties
                // resolve deterministically.
                if current[mask] > next[mask] {
                    next[mask] = current[mask]
                    choice[i * full + mask] = -1
                }
                for j in 0..<m where mask & (1 << j) == 0 && scores[i][j] >= 0 {
                    let newMask = mask | (1 << j)
                    let value = current[mask] + scores[i][j]
                    if value > next[newMask] {
                        next[newMask] = value
                        choice[i * full + newMask] = j
                    }
                }
            }
            current = next
        }

        // Smallest mask among equal totals, so the result is reproducible.
        var bestMask = 0
        var bestValue = Int.min
        for mask in 0..<full where current[mask] > bestValue {
            bestValue = current[mask]
            bestMask = mask
        }

        var assignments: [(row: Int, column: Int, score: Int)] = []
        var mask = bestMask
        for i in stride(from: n - 1, through: 0, by: -1) {
            let decision = choice[i * full + mask]
            if decision >= 0 {
                assignments.append((i, decision, scores[i][decision]))
                mask &= ~(1 << decision)
            }
        }
        return assignments.sorted { $0.row < $1.row }
    }

    /// Used only when an app has more windows than the exact search allows.
    /// Kept testable alongside `bestAssignment` so the two can be compared.
    static func greedyAssignment(scores: [[Int]]) -> [(row: Int, column: Int, score: Int)] {
        var candidates: [(i: Int, j: Int, score: Int)] = []
        for i in scores.indices {
            for j in scores[i].indices where scores[i][j] >= 0 { candidates.append((i, j, scores[i][j])) }
        }
        candidates.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.i != $1.i { return $0.i < $1.i }
            return $0.j < $1.j
        }
        var usedRows = Set<Int>(), usedColumns = Set<Int>()
        var assignments: [(row: Int, column: Int, score: Int)] = []
        for candidate in candidates {
            guard !usedRows.contains(candidate.i), !usedColumns.contains(candidate.j) else { continue }
            usedRows.insert(candidate.i); usedColumns.insert(candidate.j)
            assignments.append((candidate.i, candidate.j, candidate.score))
        }
        return assignments.sorted { $0.row < $1.row }
    }

    public static func match(records: [WindowRecord], live: [LiveWindow]) -> MatchResult {
        let recordedBundles = Set(records.map(\.bundleID))
        let strays = live.filter { !recordedBundles.contains($0.bundleID) }

        var matches: [Match] = []
        var matchedRecordIndices = Set<Int>()

        for bundleID in recordedBundles.sorted() {
            // Canonicalise both sides before assigning. The assignment breaks
            // ties by position, so feeding it the caller's order would let the
            // order windows happen to be enumerated in decide which of several
            // equal-scoring assignments wins — and AX enumeration order is not
            // stable across runs. That would mean the same windows and the
            // same profile could restore to different places on different
            // runs, which is precisely what this tool exists not to do.
            let groupRecords = records.enumerated()
                .filter { $0.element.bundleID == bundleID }
                .map { (index: $0.offset, record: $0.element) }
                .sorted {
                    if $0.record.indexInApp != $1.record.indexInApp { return $0.record.indexInApp < $1.record.indexInApp }
                    if $0.record.title != $1.record.title { return $0.record.title < $1.record.title }
                    // Frame breaks ties between same-title records. Falling
                    // straight to the original index here would make the order
                    // depend on how the profile happened to list them, which
                    // is the dependency this sort exists to remove: two
                    // records with the same title but different frames would
                    // swap which live window they claimed. Records identical
                    // in all of these are interchangeable, so index is a safe
                    // last resort.
                    let a = $0.record.frameInDisplay, b = $1.record.frameInDisplay
                    if a.x != b.x { return a.x < b.x }
                    if a.y != b.y { return a.y < b.y }
                    if a.width != b.width { return a.width < b.width }
                    if a.height != b.height { return a.height < b.height }
                    return $0.index < $1.index
                }
            let groupWindows = live
                .filter { $0.bundleID == bundleID }
                .sorted {
                    if $0.indexInApp != $1.indexInApp { return $0.indexInApp < $1.indexInApp }
                    return $0.id < $1.id
                }

            for assignment in assign(records: groupRecords, windows: groupWindows) {
                matchedRecordIndices.insert(assignment.recordIndex)
                matches.append(Match(record: records[assignment.recordIndex],
                                     window: assignment.window,
                                     score: assignment.score))
            }
        }

        let unmatched = records.enumerated()
            .filter { !matchedRecordIndices.contains($0.offset) }
            .map(\.element)

        let matchedWindowIDs = Set(matches.map(\.window.id))
        let extras = live.filter { recordedBundles.contains($0.bundleID) && !matchedWindowIDs.contains($0.id) }
        return MatchResult(matches: matches, unmatchedRecords: unmatched, strays: strays, extras: extras)
    }
}
