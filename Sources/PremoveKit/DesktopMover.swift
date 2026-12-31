/// Moves a window to another desktop the way a person does: grab its title bar,
/// press control-arrow while holding it, let go.
///
/// This is the only route found that works with SIP fully on. The private CGS
/// move calls execute and change nothing; a held drag carried through a real,
/// Dock-driven desktop switch does move the window — measured on macOS 27.0,
/// also right after a walk by direct CGS switches.
///
/// The steps are synthetic input, so every one is checked by reading state back
/// rather than trusted: the window must visibly follow the cursor before any
/// switch is pressed, every hop must land on the desktop expected, and the
/// result is the window's desktop membership afterwards. Whatever happens, the
/// button is released, the physical mouse re-attached, the cursor put back,
/// and the user returned to the desktop they were on.
///
/// Pure orchestration over `DesktopMoveInput`, so every abort path can be
/// driven by a fake world rather than a real screen.
public final class DesktopMover {

    private let input: any DesktopMoveInput
    /// How long one desktop switch may take to read back. A real one took
    /// ~1.4s including the chord; 2.5s leaves room without hiding a no-op.
    private let hopTimeout: Double
    private let maxGrabAttempts: Int
    private let modifierTimeout: Double
    /// Step-by-step narration for diagnosing a live move; nil in normal use.
    private let trace: ((String) -> Void)?

    /// How far the window is pulled to prove it follows. macOS absorbs the
    /// first ~4pt as its drag threshold, so a real follow reads 16 of 20.
    static let pull: Double = 20
    /// A press whose window has not moved at all by then is a miss.
    static let missAfter = 0.25
    /// How long a window's desktops may take to settle to one (`move`).
    static let membershipSettle = 1.0
    static let followRange: ClosedRange<Double> = 8...24

    private let timing: MoveTiming

    public init(input: any DesktopMoveInput, hopTimeout: Double = 2.5, maxGrabAttempts: Int = 6,
                modifierTimeout: Double = 3, timing: MoveTiming = .standard, trace: ((String) -> Void)? = nil) {
        self.timing = timing
        self.trace = trace
        self.input = input
        self.hopTimeout = hopTimeout
        self.maxGrabAttempts = maxGrabAttempts
        self.modifierTimeout = modifierTimeout
    }

    public func move(windowID: UInt32, toOrdinal ordinal: Int, onDisplay displayUUID: String) throws {
        let spaces = input.userSpaces(display: displayUUID)
        guard ordinal >= 1, ordinal <= spaces.count else {
            throw DesktopMoveError("desktop \(ordinal) does not exist on this display (it has \(spaces.count))")
        }
        let target = spaces[ordinal - 1]
        // A window crossing screens reads on both displays' desktops, or on
        // none, for a moment. Seen with an external display: the frame write had
        // already carried it to the target, and a read straight after said
        // "not on exactly one desktop" — a failure row for a window in place.
        var membership = input.spaces(ofWindow: windowID)
        var waited = 0.0
        while membership.count != 1 && waited < Self.membershipSettle {
            input.wait(timing.hopPoll)
            waited += timing.hopPoll
            membership = input.spaces(ofWindow: windowID)
        }
        // Exactly one user desktop: a full-screen window reports a space that is
        // not a user desktop, and a window on every desktop reports all of them.
        // Neither can be carried by a drag, and guessing would move the wrong thing.
        guard membership.count == 1, let source = membership.first, spaces.contains(source) else {
            throw DesktopMoveError("it is not on exactly one desktop (full screen, or shown on every desktop)")
        }
        if source == target { return }
        guard let start = input.currentSpace(display: displayUUID), spaces.contains(start) else {
            throw DesktopMoveError("the desktop on screen could not be read")
        }

        let cursorStart = input.cursor()
        input.setPhysicalMouseDetached(true)
        var heldAt: Point?
        defer {
            if let point = heldAt { input.mouseUp(point) }
            // Best effort: a failure here must not mask the original error.
            // Esc does not stop this: cancelling must still bring the user home.
            do {
                try goEmptyHanded(to: start, spaces: spaces, display: displayUUID, honourCancel: false)
            } catch {
                // Never leave the user stranded on some other desktop.
                trace?("way home failed (\(error)); switching back directly")
                input.jump(to: start, display: displayUUID)
            }
            trace?("back on \(input.currentSpace(display: displayUUID).map(String.init) ?? "?")")
            input.warpCursor(cursorStart)
            input.setPhysicalMouseDetached(false)
        }

        try waitForHandsOffModifiers()
        trace?("start: standing on \(start); window \(windowID) is on \(source)")
        try goEmptyHanded(to: source, spaces: spaces, display: displayUUID)
        trace?("now on \(input.currentSpace(display: displayUUID).map(String.init) ?? "?")")
        input.raise(window: windowID)
        input.wait(timing.afterRaise)
        guard let frame = input.frame(ofWindow: windowID) else {
            throw DesktopMoveError("its frame could not be read")
        }
        trace?("window \(windowID): on \(source), to \(target), frame \(frame)")
        let windowsBefore = input.windowCount(sameAppAs: windowID)

        let grab: Point?
        var presses = PressTally()
        do {
            grab = try findGrip(windowID: windowID, frame: frame, windowsBefore: windowsBefore,
                                heldAt: &heldAt, tally: &presses)
        } catch {
            if let point = heldAt { input.mouseUp(point); heldAt = nil }
            _ = putBack(windowID: windowID, to: frame)
            throw error
        }
        guard let grab else {
            // Read before `putBack`, which would hide a shove (a Finder window
            // once moved 291pt on release, and Finder normally drags fine).
            let unmoved = input.frame(ofWindow: windowID).map {
                abs($0.x - frame.x) < Self.missedBy && abs($0.y - frame.y) < Self.missedBy
            } ?? false
            let covered = input.whatCovers(window: windowID, frame: frame) != nil
            let missed = presses.made > 0 && !presses.anyMoved && !presses.unsure && unmoved && !covered
            throw DesktopMoveError(noGripReason(windowID: windowID, frame: frame)
                                 + (missed ? " (macOS sometimes refuses that until you log out or restart)" : "")
                                 + putBack(windowID: windowID, to: frame),
                                   everyPressMissed: missed, cannotBeDragged: presses.made == 0 && !covered)
        }

        try carry(from: source, to: target, ordinal: ordinal, spaces: spaces, display: displayUUID)
        trace?("  carried to \(target)")
        input.wait(timing.afterCarry)
        // Bring it back under the point it was grabbed at, then let go.
        for step in stride(from: Self.pull - 4, through: 0, by: -4.0) {
            input.mouseDrag(Point(x: grab.x + step, y: grab.y))
        }
        input.mouseUp(grab)
        heldAt = nil
        input.wait(timing.afterRelease)
        trace?("  released")

        // No torn-tab check here: the window was following the cursor, so the
        // press grabbed the window itself and cannot have pulled a tab out. A
        // new window now is the app's own doing (Chess opens its board overlay
        // a moment after launch) — measured, and failed as a tear before.
        let after = input.spaces(ofWindow: windowID)
        guard after == [target] else {
            throw DesktopMoveError("the drag finished but it reports desktop(s) \(after.compactMap { ordinalOf($0, spaces) }), "
                                 + "not \(ordinal)")
        }
    }

    private func ordinalOf(_ space: UInt64, _ spaces: [UInt64]) -> Int? {
        PremoveKit.ordinal(of: space, in: spaces)
    }

    /// A drag on the wrong spot in a tabbed app can pull a tab into a window of
    /// its own. That must be reported, never left for the user to discover.
    private func checkNoNewWindow(windowID: UInt32, before: Int?) throws {
        guard let before, let now = input.windowCount(sameAppAs: windowID), now > before else { return }
        throw DesktopMoveError("a new window of the same app appeared during the drag — "
                             + "it may have pulled a tab out; check that app")
    }

    /// Gets to `space` with nothing held: a direct switch, read back, falling
    /// back to keystrokes if it did not take.
    ///
    /// Only the CARRYING leg needs the Dock's transition — that is what takes
    /// the window along. Empty-handed, the direct switch costs ~0.8s however
    /// far it goes, against ~1.45s per desktop by keystroke, which roughly
    /// halves a restore that moves many windows. The direct switch can leave
    /// other desktops' windows drawn on screen until a real transition; the
    /// provider ends each batch with one. Measured: a grab still works after it.
    private func goEmptyHanded(to space: UInt64, spaces: [UInt64], display: String,
                               honourCancel: Bool = true) throws {
        guard let here = input.currentSpace(display: display), here != space else { return }
        if honourCancel { try checkCancel() }
        input.jump(to: space, display: display)
        if input.currentSpace(display: display) == space { return }
        trace?("direct switch to \(space) did not take; stepping by keystroke")
        try navigate(from: input.currentSpace(display: display) ?? here, to: space,
                     spaces: spaces, display: display, honourCancel: honourCancel)
    }

    /// The carrying leg. Where offered, one control+digit ("Switch to Desktop
    /// N") first: measured, a window held by its title bar
    /// travels with it, two desktops in one 0.2s switch, where control-arrow
    /// takes ~1.45s a desktop. Read back like every hop: landed on the target,
    /// done; landed elsewhere, step on from there; nothing happened (the
    /// shortcut is off), step as before and do not try it again this run.
    private func carry(from source: UInt64, to target: UInt64, ordinal: Int, spaces: [UInt64],
                       display: String) throws {
        var from = source
        if input.canJumpByShortcut(toOrdinal: ordinal, display: display) {
            try checkCancel()
            input.pressJump(toOrdinal: ordinal, display: display)
            if let landed = waitForChange(from: source, display: display) {
                trace?("    control-\(ordinal) landed on \(landed)")
                if landed == target { return }
                from = landed
            } else {
                trace?("    control-\(ordinal) did nothing; stepping with control-arrow")
                input.jumpByShortcutFailed()
            }
        }
        try navigate(from: from, to: target, spaces: spaces, display: display)
    }

    /// Steps with control-arrow until the target is showing, confirming each
    /// hop by reading the current space back.
    ///
    /// Steps over EVERY space, full-screen ones included. Measured on macOS
    /// 27.0: empty-handed, control-arrow stops on a full-screen space; carrying
    /// a window, it skips it. So a hop is not "to the next user desktop" but
    /// "somewhere further in the right direction", and both are accepted.
    private func navigate(from: UInt64, to: UInt64, spaces: [UInt64], display: String,
                          honourCancel: Bool = true) throws {
        let order = input.allSpaces(display: display)
        guard var index = order.firstIndex(of: from), let goal = order.firstIndex(of: to) else {
            throw DesktopMoveError("a desktop it needed is no longer listed")
        }
        while index != goal {
            if honourCancel { try checkCancel() }
            let right = goal > index
            input.pressSwitch(right: right)
            guard let landed = waitForChange(from: order[index], display: display),
                  let next = order.firstIndex(of: landed), right ? next > index : next < index else {
                let ordinal = spaces.firstIndex(of: to).map { $0 + 1 }
                throw DesktopMoveError("the switch toward desktop \(ordinal.map(String.init) ?? "?") did not happen — "
                                     + "is Mission Control's \"Move left/right a space\" shortcut still control-arrow?")
            }
            index = next
            trace?("    hop landed on \(landed)")
        }
    }

    /// The space showing once it is no longer `space`, or nil on timeout.
    private func waitForChange(from space: UInt64, display: String) -> UInt64? {
        var waited = 0.0
        while waited < hopTimeout {
            input.wait(timing.hopPoll)
            waited += timing.hopPoll
            if let now = input.currentSpace(display: display), now != space { return now }
        }
        return nil
    }

    /// Presses candidate points until one drags the window, and returns it
    /// with the button STILL DOWN (recorded in `heldAt`). Nil when none did.
    ///
    /// Each candidate is only a guess — Chrome exposes its whole tab strip as
    /// a plain group — so a miss is pulled back to where it started before the
    /// button is released, which drops a nudged tab back into its slot.
    /// Presses made by one grip search, and whether any moved the window.
    /// `unsure`: a press whose miss says nothing about the app — its frame
    /// was never read, or Esc or a modifier came during it.
    struct PressTally { var made = 0; var anyMoved = false; var unsure = false }

    /// Under this many points of travel, a press moved the window not at all.
    static let missedBy = 0.5

    private func findGrip(windowID: UInt32, frame: Rect, windowsBefore: Int?,
                          heldAt: inout Point?, tally: inout PressTally) throws -> Point? {
        // Nothing offered can be a passing cover — a notification banner over
        // the title strip (measured: Notification Center over a Stickies note).
        // Raise and look again rather than fail at once.
        // Only while something IS on top: with nothing covering, nothing was
        // offered because nothing is safe (the Claude app's strip is all web
        // content), and looking again cost ~4.5s for nothing.
        var candidates = input.grabCandidates(window: windowID, frame: frame)
        for _ in 0..<3 where candidates.isEmpty && input.whatCovers(window: windowID, frame: frame) != nil {
            try checkCancel()
            trace?("  nothing safe to press yet; waiting and looking again")
            input.wait(1.5)
            input.raise(window: windowID)
            input.wait(0.3)
            candidates = input.grabCandidates(window: windowID, frame: frame)
        }
        for candidate in candidates.prefix(maxGrabAttempts) {
            try checkCancel()
            try waitForHandsOffModifiers()
            // Measured from where the window is NOW, not where it was before
            // the first attempt: an earlier attempt may have moved it late.
            let origin = input.frame(ofWindow: windowID)?.x ?? frame.x
            input.warpCursor(candidate)
            input.mouseDown(candidate)
            heldAt = candidate
            for step in stride(from: 4.0, through: Self.pull, by: 4.0) {
                input.mouseDrag(Point(x: candidate.x + step, y: candidate.y))
            }
            // The window server reports a dragged window's new frame late
            // (measured: 2–7pt after 0.1s on Notes and Terminal, which then did
            // follow). Keep reading for up to half a second.
            var followed = 0.0
            var looked = 0.0
            var read = false
            while looked < 0.5 {
                input.wait(timing.hopPoll)
                looked += timing.hopPoll
                let now = input.frame(ofWindow: windowID)
                if now != nil { read = true }
                followed = (now?.x ?? origin) - origin
                if Self.followRange.contains(followed) { break }
                // A real follow shows within 0.1s (2-7pt, measured); not a
                // point after a quarter second is a miss.
                if looked >= Self.missAfter - 1e-9, abs(followed) < 0.5 { break }
            }
            trace?("  pressed \(candidate), window followed \(followed)pt")
            tally.made += 1
            if abs(followed) >= Self.missedBy { tally.anyMoved = true }
            if Self.followRange.contains(followed) { return candidate }
            if !read || input.cancelRequested() || input.modifierKeysHeld() { tally.unsure = true }
            input.mouseDrag(candidate)
            input.mouseUp(candidate)
            heldAt = nil
            try checkNoNewWindow(windowID: windowID, before: windowsBefore)
        }
        trace?("  candidates offered: \(candidates)")
        return nil
    }

    /// A press that did not grab can still shove the window: measured, a
    /// Finder window ended 291pt down after a failed grip
    /// search, and Undo did not bring it back. Writes its position back and
    /// reads it again. Empty when it is where it was; otherwise the words to
    /// add to the failure, so a window left elsewhere is never silent.
    private func putBack(windowID: UInt32, to frame: Rect) -> String {
        func offBy() -> Double? {
            guard let now = input.frame(ofWindow: windowID) else { return nil }
            let d = ((now.x - frame.x) * (now.x - frame.x) + (now.y - frame.y) * (now.y - frame.y)).squareRoot()
            return d > Self.putBackTolerance ? d : 0
        }
        guard let before = offBy(), before > 0 else { return "" }
        trace?("  the window moved \(before)pt without being grabbed; putting it back")
        input.setPosition(window: windowID, to: Point(x: frame.x, y: frame.y))
        var off = offBy() ?? before
        var looked = 0.0
        while off > 0 && looked < 0.5 {
            input.wait(timing.hopPoll)
            looked += timing.hopPoll
            off = offBy() ?? off
        }
        guard off > 0 else { return "" }
        return "; the attempt left it \(Int(off.rounded()))pt from where it was"
    }

    /// The executor's frame tolerance: 2pt counts as in place.
    static let putBackTolerance: Double = 2

    private func noGripReason(windowID: UInt32, frame: Rect) -> String {
        if let cover = input.whatCovers(window: windowID, frame: frame) {
            return "its title bar is covered by \(cover)"
        }
        return "no part of its title bar would drag it"
    }

    private func checkCancel() throws {
        if input.cancelRequested() { throw DesktopMoveError.cancelled }
    }

    /// The physical mouse is detached during a move, the keyboard is not. A
    /// held command, option, shift or control turns the press into a modified
    /// click — command on a title opens its path menu instead of dragging — so
    /// wait for the keys to come up, and give up rather than press through.
    private func waitForHandsOffModifiers() throws {
        var waited = 0.0
        while input.modifierKeysHeld() {
            try checkCancel()
            guard waited < modifierTimeout else {
                throw DesktopMoveError("a modifier key (command, option, shift or control) was held down")
            }
            input.wait(0.1)
            waited += 0.1
        }
    }

}

public struct DesktopMoveError: Error, CustomStringConvertible, Equatable {
    public let reason: String
    /// At least one press was made, every one moved the window 0pt, nothing
    /// covered the title strip, and the window ended where it started: the
    /// evidence for remembering the app as one whose windows cannot be
    /// grabbed.
    public let everyPressMissed: Bool
    /// A drag cannot move this window: every press missed, nothing in its
    /// title strip is safe to press, or macOS is known to refuse. Its app may
    /// still be moved as a whole (`WholeApp`).
    public let cannotBeDragged: Bool
    public init(_ reason: String, everyPressMissed: Bool = false, cannotBeDragged: Bool = false) {
        self.reason = reason
        self.everyPressMissed = everyPressMissed
        self.cannotBeDragged = cannotBeDragged || everyPressMissed
    }
    public var description: String { "could not move it: \(reason) — drag it across in Mission Control" }

    /// The user pressed Esc. Every later move in the same restore is skipped too.
    public static let cancelled = DesktopMoveError("cancelled — you pressed Esc")
    /// Not tried: this login's presses on the app's windows moved nothing.
    public static let refused = DesktopMoveError("macOS is not letting its windows be dragged, which logging out or "
                                               + "restarting usually clears", cannotBeDragged: true)
}

/// A point in global screen coordinates, top-left origin (the space CGEvent
/// and CGWindowList use). Hand-written for the same reason as `Rect`.
public struct Point: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

/// Everything the drag macro needs from the system.
public protocol DesktopMoveInput: AnyObject {
    func userSpaces(display: String) -> [UInt64]
    /// Every space on the display in Mission Control order, full-screen included.
    func allSpaces(display: String) -> [UInt64]
    /// Switches the showing space directly — the fallback that keeps a user
    /// from being stranded when keystroke navigation fails.
    func jump(to space: UInt64, display: String)
    func currentSpace(display: String) -> UInt64?
    func spaces(ofWindow id: UInt32) -> [UInt64]
    /// Global, top-left origin.
    func frame(ofWindow id: UInt32) -> Rect?
    /// Moves the window's top-left corner there (global, top-left origin)
    /// without a drag. Used only to undo a shove from a press that missed.
    func setPosition(window id: UInt32, to point: Point)
    /// How many windows the window's app has, or nil when unreadable.
    func windowCount(sameAppAs id: UInt32) -> Int?
    func raise(window id: UInt32)
    /// Points in the window's title strip that are safe to press, best first.
    /// Must exclude anything interactive and anything another window covers.
    func grabCandidates(window id: UInt32, frame: Rect) -> [Point]
    /// Control-left/right-arrow, as a hardware keyboard sends it.
    func pressSwitch(right: Bool)
    /// Whether control+digit may be tried for desktop `ordinal` on `display`.
    func canJumpByShortcut(toOrdinal ordinal: Int, display: String) -> Bool
    /// Presses control+digit for desktop `ordinal` and lets control go.
    func pressJump(toOrdinal ordinal: Int, display: String)
    /// A control+digit switched nothing: do not offer it again this run.
    func jumpByShortcutFailed()
    func mouseDown(_ point: Point)
    func mouseDrag(_ point: Point)
    func mouseUp(_ point: Point)
    func cursor() -> Point
    func warpCursor(_ point: Point)
    /// Detached, the user's own mouse cannot move the cursor mid-drag.
    func setPhysicalMouseDetached(_ detached: Bool)
    /// True while the user holds command, option, shift or control.
    func modifierKeysHeld() -> Bool
    /// True once the user has pressed Esc to stop the moves.
    func cancelRequested() -> Bool
    /// What is on top of the window's title strip, if something else is.
    func whatCovers(window id: UInt32, frame: Rect) -> String?
    func wait(_ seconds: Double)
}

/// How long moves take, from what was measured on macOS 27.0: ~1.45s per
/// desktop hop by keystroke including the read-back, ~0.8s for a direct
/// switch of any distance, plus the raise, grab and settle.
/// How long the drag macro waits between its steps; `PREMOVE_MOVE_TIMING`
/// ("afterRaise=0.1,afterJump=0.25") overrides them for live trials.
///
/// Measured (4 moves of 2, 5, 7 and 8 desktops per restore, 16 moves per
/// setting, no failure in any): longer waits
/// (0.3 / 0.3 / 0.4 / 0.8, poll 0.1) placed in 20.1s; these (one step above
/// the fastest that still never failed, for slower real apps) in 15.4s; the
/// fastest tried (0.05 / 0.05 / 0.1 / 0.15) in 14.4s. A carried desktop costs
/// ~0.37s whatever the waits. Pressing the arrows in a burst while carrying
/// was slower (24s): macOS drops a press made during a carried transition.
public struct MoveTiming: Equatable, Sendable {
    /// After raising the window, before reading its frame and grabbing it.
    public var afterRaise = 0.1
    /// After the last desktop of the carry, before letting go.
    public var afterCarry = 0.1
    /// After letting go, before checking where it landed and going home.
    public var afterRelease = 0.15
    /// How often a desktop switch, or a grabbed window following, is checked for.
    public var hopPoll = 0.05
    /// After a direct switch, empty-handed (the provider's `jump`).
    public var afterJump = 0.25

    public static let standard = MoveTiming()
    public init() {}

    /// `standard` with the named values changed. Nil for an unknown name or a
    /// value that is not a number: a typo must not silently mean the defaults.
    public static func parse(_ text: String) -> MoveTiming? {
        var timing = MoveTiming.standard
        for part in text.split(separator: ",") {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, let value = Double(pair[1]), value >= 0 else { return nil }
            switch pair[0] {
            case "afterRaise": timing.afterRaise = value
            case "afterCarry": timing.afterCarry = value
            case "afterRelease": timing.afterRelease = value
            case "poll": timing.hopPoll = max(value, 0.01)
            case "afterJump": timing.afterJump = value
            default: return nil
            }
        }
        return timing
    }
}

/// Measured with `MoveTiming.standard`: ~0.37s a carried desktop,
/// a 2-desktop move 1.85s in all.
public enum MoveEstimate {
    public static let perHop = 0.4
    public static let perJump = 0.3
    public static let perMove = 0.9
    /// Mission Control open, hover, click, read back, close.
    public static let createDesktop = 5.0
    /// The batch's closing real transition home (a jump next door, one hop back).
    public static let settleHome = perJump + perHop

    /// The first look at every desktop, for the progress panel. Without a walk
    /// the desktops are read without switching (~1–2s). With one (after
    /// windows left full screen) each desktop is a switch and a scan, then a
    /// trip home: measured at ~0.47s + ~0.38s a desktop and
    /// ~1.5s home (9 desktops: the walk took ~9s, while the panel said 2s).
    public static let scanWithoutWalk = 2.0
    public static let walkPerDesktop = 0.85
    public static let walkHome = 1.5
    public static func scanSeconds(desktops: Int, walking: Bool) -> Double {
        walking ? Double(max(desktops, 1)) * walkPerDesktop + walkHome : scanWithoutWalk
    }

    /// One move as the mover performs it: a direct switch out to the window's
    /// desktop, carried across by keystroke, a direct switch back.
    /// `byShortcut`: carried with one control+N (`DesktopMover.carry`).
    public static func seconds(standingOn start: Int, windowOn source: Int, to target: Int,
                               byShortcut: Bool = false) -> Double {
        guard source != target else { return 0 }
        let out = source == start ? 0 : perJump
        let back = target == start ? 0 : perJump
        let hops = byShortcut ? 1 : abs(target - source)
        return out + Double(hops) * perHop + back + perMove
    }
}
