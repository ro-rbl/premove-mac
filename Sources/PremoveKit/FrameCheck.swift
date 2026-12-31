/// Deciding what a frame write achieved, separated from performing it.
///
/// Inside the loop over AX calls it is easy to get wrong: a read that succeeds
/// out of tolerance followed by a read that fails must still be reported. It is
/// pure here so every combination can be enumerated in a test instead of
/// reasoned about.
public enum FrameOutcome: Equatable, Sendable {
    /// A read-back confirmed the window landed within tolerance.
    case placed
    /// The window was measured and missed. Carries what was actually observed.
    case approximate(actual: Rect)
    /// The frame was written but the result could not be read, so whether it
    /// moved is unknown. Never reported as success.
    case unverifiable
}

public enum FrameCheck {

    /// `reads` is the sequence of read-backs, in order, one per write attempt;
    /// `nil` means that read failed.
    ///
    /// If the LAST read failed the outcome is `.unverifiable` even when an
    /// earlier read succeeded: another write happened after that earlier read,
    /// so its value no longer describes the window.
    /// Contract note: an in-tolerance read anywhere in the sequence wins, even
    /// if a later read is worse. That is sound only because the sole caller,
    /// `RestoreExecutor.applyFrame`, stops writing as soon as a read lands in
    /// tolerance — so `[good, bad]` cannot arise there. A future caller that
    /// keeps writing after a good read would need "last read wins" instead.
    public static func outcome(target: Rect, reads: [Rect?], tolerance: Double) -> FrameOutcome {
        for case let actual? in reads where within(tolerance, actual, target) {
            return .placed
        }
        guard let last = reads.last, let actual = last else { return .unverifiable }
        return .approximate(actual: actual)
    }

    public static func within(_ tolerance: Double, _ a: Rect, _ b: Rect) -> Bool {
        abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}
