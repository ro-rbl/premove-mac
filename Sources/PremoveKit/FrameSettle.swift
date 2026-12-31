import Foundation

/// Writes a window's frame and waits for it to land, by polling rather than
/// a fixed sleep.
///
/// With a fixed 150ms sleep after each write, a window that has landed waits
/// the full time for nothing, on every window of every restore: most apps
/// apply a frame before the write call returns.
///
/// Per write: read at once, then every `interval`, until two reads in a row
/// are within `tolerance` of `target` (one passing read could be a frame the
/// app is about to change again), or `budget` has passed. A frame that is
/// off target is polled for the whole budget, for apps that apply a frame
/// late. A miss is written once more.
public enum FrameSettle {
    /// The last read of each write, oldest first, for `FrameCheck.outcome`.
    /// Only the last: `outcome` counts any read within tolerance as placed,
    /// so a passing read that did not hold must not be in it.
    public static func run(target: Rect, tolerance: Double,
                           write: () -> Void, read: () -> Rect?,
                           sleep: (TimeInterval) -> Void, now: () -> Date,
                           budget: TimeInterval = 0.15, interval: TimeInterval = 0.02,
                           writes: Int = 2) -> [Rect?] {
        func landed(_ frame: Rect?) -> Bool {
            frame.map { FrameCheck.within(tolerance, $0, target) } ?? false
        }
        var reads: [Rect?] = []
        for _ in 1...max(1, writes) {
            write()
            let deadline = now().addingTimeInterval(budget)
            var last = read()
            var held = false
            while now() < deadline {
                sleep(interval)
                let previous = last
                last = read()
                if landed(previous) && landed(last) { held = true; break }
            }
            reads.append(last)
            if held || landed(last) { break }
        }
        return reads
    }
}
