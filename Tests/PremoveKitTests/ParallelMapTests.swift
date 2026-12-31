import Testing
import Foundation
@testable import PremoveKit

@Test func parallelMapKeepsTheInputOrder() {
    // The scan numbers windows per app in list order; a map that returned
    // results in completion order would renumber them.
    let out = ParallelMap.map(Array(0..<50)) { n -> Int in
        usleep(useconds_t((50 - n) * 200))   // later items finish first
        return n * 2
    }
    #expect(out == (0..<50).map { $0 * 2 })
}

@Test func parallelMapRunsTheSlowCallsAtTheSameTime() {
    // Measured: six apps each hit the 2s Accessibility timeout on
    // one desktop, read one after another — 12s for that desktop alone. Read
    // together, a desktop costs about as long as its slowest app.
    let start = Date()
    // 40 waits of 0.25s: one after another is 10s, and batched by CPU core
    // count (10 here) still 1.0s.
    _ = ParallelMap.map(Array(0..<40)) { _ in usleep(250_000) }
    #expect(Date().timeIntervalSince(start) < 0.8)
}

@Test func bothRunsItsTwoCallsAtTheSameTimeAndReturnsBoth() throws {
    let start = Date()
    let (a, b) = try ParallelMap.both({ usleep(300_000); return 1 }, { usleep(300_000); return "two" })
    #expect(a == 1 && b == "two")
    #expect(Date().timeIntervalSince(start) < 0.5, "one after another is 0.6s")
}
