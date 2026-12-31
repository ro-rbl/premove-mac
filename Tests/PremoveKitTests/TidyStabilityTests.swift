// Tidy must not move a window it already moved. Random same-titled windows, the
// real planner, one move failing at random and the app reporting its windows in
// a new order afterwards, as apps do. 200,000 trials found no such flip; with
// the same-desktop bonus removed, 51,965.
import Testing
import Foundation
@testable import PremoveKit

private struct LCG { var s: UInt64; mutating func next(_ n: Int) -> Int { s = s &* 6364136223846793005 &+ 1442695040888963407; return Int((s >> 33) % UInt64(n)) } }

@Test func tidyNeverMovesAgainAWindowItAlreadyMovedAmongSameTitledWindows() {
    let display = DisplayInfo(uuid: "AAA", widthPx: 1710, heightPx: 1112, originX: 0, originY: 0, scale: 1, isMain: true)
    let fp = DisplayFingerprint(displays: [display])
    let caps = Narrowing.capabilities(PlannerCapabilities(spacesAvailable: true, desktopCounts: ["AAA": 6]))
    let frames = [Rect(x: 424, y: 197, width: 920, height: 492), Rect(x: 466, y: 517, width: 920, height: 436),
                  Rect(x: 602, y: 196, width: 920, height: 492), Rect(x: 14, y: 225, width: 920, height: 492)]
    var rng = LCG(s: 42); var found = 0
    for trial in 0..<3000 {
        let k = 2 + rng.next(5), m = 2 + rng.next(5)
        let records = (0..<k).map { i in WindowRecord(bundleID: "com.apple.finder", appName: "Finder", title: "output", indexInApp: i,
            displayUUID: "AAA", frameInDisplay: frames[rng.next(frames.count)], spaceOrdinalOnDisplay: 1 + rng.next(7),
            isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false) }
        var live = (0..<m).map { i in LiveWindow(id: UInt32(100 + i), bundleID: "com.apple.finder", appName: "Finder", title: "output",
            indexInApp: i, displayUUID: "AAA", frameInDisplay: rng.next(3) == 0 ? Rect(x: Double(rng.next(800)), y: Double(38 + rng.next(500)), width: 920, height: 492) : frames[rng.next(frames.count)], spaceOrdinalOnDisplay: 1 + rng.next(6),
            isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false) }
        let profile = Profile(name: "home", displayFingerprint: fp, windows: records)
        func plan(_ l: [LiveWindow]) -> [UInt32: Int] {
            var out: [UInt32: Int] = [:]
            for a in Tidy.actions(Narrowing.gentle(RestorePlanner.planPlacement(profile: profile, live: l, capabilities: caps),
                                                   profile: profile, live: l, selection: .everything, numbering: nil),
                                  live: l, displays: [display]) { if case .moveToSpace(let id, _, let o) = a { out[id] = o } }
            return out
        }
        let first = plan(live)
        guard !first.isEmpty else { continue }
        let failed = first.keys.sorted()[rng.next(first.count)]
        let useFail = rng.next(2) == 0
        let before = live
        for i in live.indices { if let to = first[live[i].id], !(useFail && live[i].id == failed) { live[i].spaceOrdinalOnDisplay = to } }
        // The app reports its windows in a new order after moves.
        var order = Array(live.indices)
        for i in stride(from: order.count - 1, to: 0, by: -1) { order.swapAt(i, rng.next(i + 1)) }
        for (n, i) in order.enumerated() { live[i].indexInApp = n }
        let second = plan(live)
        // A window the first plan moved successfully moving again.
        let bad = second.filter { first[$0.key] != nil && !(useFail && $0.key == failed) }
        if !bad.isEmpty && found < 3 {
            found += 1
            print("Tidy stability: trial \(trial) fail=\(useFail ? String(failed) : "none")")
            for r in records { print("  R d\(r.spaceOrdinalOnDisplay!) \(r.frameInDisplay)") }
            for w in before { print("  W\(w.id) d\(w.spaceOrdinalOnDisplay!) \(w.frameInDisplay)") }
            print("  first \(first.sorted { $0.key < $1.key })  second \(second.sorted { $0.key < $1.key })")
        } else if !bad.isEmpty { found += 1 }
    }
    #expect(found == 0, "windows moved again: \(found)")
}
