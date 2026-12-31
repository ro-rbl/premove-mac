import Testing
@testable import PremoveKit

/// A simulated window server: desktops, one window that can be held, and the
/// rules measured on the real one — a held window follows the cursor past a
/// 4pt threshold, and a desktop switch carries whatever is held.
private final class FakeDesktop: DesktopMoveInput {
    var spaces: [UInt64] = [10, 20, 30, 40]
    /// Every space in Mission Control order, full-screen ones included.
    /// Measured: an empty-handed control-arrow stops on a full-screen space;
    /// one carrying a window skips it.
    var everySpace: [UInt64]?
    var current: UInt64 = 10
    var jumps = 0
    var windowSpace: [UInt32: [UInt64]] = [7: [20]]
    var frames: [UInt32: Rect] = [7: Rect(x: 100, y: 100, width: 600, height: 400)]
    var appWindows = 3

    /// Candidate points offered, and which of them actually drag the window.
    var candidates = [Point(x: 400, y: 110)]
    /// The first this-many candidate lookups find nothing — a notification
    /// banner covering the title strip, measured over a Stickies note.
    var coveredFor = 0
    var candidateLookups = 0
    private var lastLookupCovered = false
    var draggable: Set<Double> = [400]   // keyed by x
    /// Points that grip the window but let it travel only 3pt (never into
    /// the follow range); pulled back before release, it ends where it was.
    var slips: Set<Double> = []
    var switchWorks = true
    /// Switches stop working after this many (nil: never stop).
    var switchesWorkFor: Int?
    /// Set to simulate a tab torn into its own window by a press.
    var pressSpawnsWindow = false
    /// An app that opens a window of its own while one is being carried.
    var carrySpawnsWindow = false
    /// How many frame reads after a drag still report the old position —
    /// measured: CGWindowList reports a dragged window's new frame late.
    var frameLagReads = 0
    private var staleReadsLeft = 0
    private var staleFrame: Rect?
    /// How many checks report a modifier still held before it comes up (-1: never).
    var modifierHeldFor = 0
    /// Esc is reported pressed once this many desktop switches have happened.
    var cancelAfterSwitches: Int?
    /// Presses made so far; Esc, a modifier, or an unreadable frame can be
    /// made to arrive during one.
    var presses = 0
    var cancelAfterPresses: Int?
    var modifierFromPress: Int?
    var frameUnreadableWhilePressed = false

    var cursorAt = Point(x: 5, y: 5)
    var detached = false
    var held: (window: UInt32, origin: Point, frame: Rect)?
    var pressedDown: Point?
    var switchesPressed = 0
    var log: [String] = []

    func userSpaces(display: String) -> [UInt64] { spaces }
    func allSpaces(display: String) -> [UInt64] { everySpace ?? spaces }
    var jumpWorks = true
    func jump(to space: UInt64, display: String) { jumps += 1; if jumpWorks { current = space } }
    func currentSpace(display: String) -> UInt64? { current }
    /// Reads answered before `windowSpace`: a window crossing displays reads
    /// on both, or on none, for a moment.
    var membershipReads: [[UInt64]] = []
    func spaces(ofWindow id: UInt32) -> [UInt64] {
        if !membershipReads.isEmpty { return membershipReads.removeFirst() }
        return windowSpace[id] ?? []
    }
    func frame(ofWindow id: UInt32) -> Rect? {
        if frameUnreadableWhilePressed, pressedDown != nil { return nil }
        if staleReadsLeft > 0, let stale = staleFrame { staleReadsLeft -= 1; return stale }
        return frames[id]
    }
    func windowCount(sameAppAs id: UInt32) -> Int? { appWindows }
    func raise(window id: UInt32) { log.append("raise") }
    func grabCandidates(window id: UInt32, frame: Rect) -> [Point] {
        candidateLookups += 1
        lastLookupCovered = coveredFor > 0
        if coveredFor > 0 { coveredFor -= 1; return [] }
        return candidates
    }

    /// control+digit ("Switch to Desktop N"): offered, works, and where it
    /// lands when it lands somewhere else.
    var shortcutOffered = false
    var shortcutWorks = true
    var shortcutLandsOn: Int?
    var shortcutsPressed: [Int] = []
    var shortcutFailures = 0
    func canJumpByShortcut(toOrdinal ordinal: Int, display: String) -> Bool { shortcutOffered && ordinal <= 9 }
    func pressJump(toOrdinal ordinal: Int, display: String) {
        shortcutsPressed.append(ordinal)
        guard shortcutWorks else { return }
        current = spaces[(shortcutLandsOn ?? ordinal) - 1]
        if let h = held { windowSpace[h.window] = [current] }
    }
    func jumpByShortcutFailed() { shortcutFailures += 1; shortcutOffered = false }
    func pressSwitch(right: Bool) {
        switchesPressed += 1
        guard switchWorks, switchesPressed <= (switchesWorkFor ?? .max) else { return }
        // Carrying a window skips full-screen spaces; empty-handed stops on them.
        let order = held == nil ? (everySpace ?? spaces) : spaces
        guard let i = order.firstIndex(of: current) else { return }
        let j = right ? i + 1 : i - 1
        guard order.indices.contains(j) else { return }
        current = order[j]
        if let h = held { windowSpace[h.window] = [current]; if carrySpawnsWindow { appWindows += 1 } }
    }
    /// A press that does not grab but shoves the window on release — measured:
    /// a Finder window ended 13pt right and 291pt down after a failed grip
    /// search.
    var shoveOnPress: (dx: Double, dy: Double)?
    /// Whether a position write takes; every write is logged.
    var positionWorks = true
    var positionsSet: [(UInt32, Point)] = []
    func setPosition(window id: UInt32, to p: Point) {
        positionsSet.append((id, p))
        guard positionWorks, let f = frames[id] else { return }
        frames[id] = Rect(x: p.x, y: p.y, width: f.width, height: f.height)
    }
    func mouseDown(_ p: Point) {
        pressedDown = p
        presses += 1
        if pressSpawnsWindow { appWindows += 1 }
        if draggable.union(slips).contains(p.x), windowSpace[7] == [current], let f = frames[7] {
            held = (7, p, f)
            staleFrame = f      // late reads report where the window was grabbed
        }
    }
    func mouseDrag(_ p: Point) {
        cursorAt = p
        guard let h = held else { return }
        if frameLagReads > 0 { staleReadsLeft = frameLagReads }
        let dx = p.x - h.origin.x
        // The 4pt threshold: the first 4pt of travel are absorbed.
        var applied = dx > 4 ? dx - 4 : (dx < -4 ? dx + 4 : 0)
        if slips.contains(h.origin.x) { applied = max(-3, min(3, applied)) }
        frames[h.window] = Rect(x: h.frame.x + applied, y: h.frame.y, width: h.frame.width, height: h.frame.height)
    }
    func mouseUp(_ p: Point) {
        // The shove lands late, as the window is let go.
        if let shove = shoveOnPress, held == nil, pressedDown != nil, let f = frames[7] {
            frames[7] = Rect(x: f.x + shove.dx, y: f.y + shove.dy, width: f.width, height: f.height)
        }
        held = nil; pressedDown = nil; log.append("up")
    }
    func cursor() -> Point { cursorAt }
    func warpCursor(_ p: Point) { cursorAt = p }
    func setPhysicalMouseDetached(_ d: Bool) { detached = d; log.append(d ? "detach" : "attach") }
    var cover: String?
    /// A banner over the strip is what an empty lookup during `coveredFor` is.
    func whatCovers(window id: UInt32, frame: Rect) -> String? {
        cover ?? (lastLookupCovered ? "a notification banner — dismiss it" : nil)
    }
    func modifierKeysHeld() -> Bool {
        if let n = modifierFromPress, presses >= n { return true }
        if modifierHeldFor == 0 { return false }
        if modifierHeldFor > 0 { modifierHeldFor -= 1 }
        return true
    }
    func cancelRequested() -> Bool {
        if let n = cancelAfterPresses, presses >= n { return true }
        return cancelAfterSwitches.map { switchesPressed >= $0 } ?? false
    }
    /// Seconds the mover asked to wait, in all.
    var waited = 0.0
    func wait(_ seconds: Double) { waited += seconds }
}

private func mover(_ world: FakeDesktop) -> DesktopMover { DesktopMover(input: world, hopTimeout: 0.3) }

/// What must be true after ANY move, successful or not.
private func expectTidy(_ world: FakeDesktop, startedOn: UInt64 = 10,
                        sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(world.held == nil, "the button was left down", sourceLocation: sourceLocation)
    #expect(world.detached == false, "the user's mouse was left detached", sourceLocation: sourceLocation)
    #expect(world.cursorAt == Point(x: 5, y: 5), "the cursor was not put back", sourceLocation: sourceLocation)
    #expect(world.current == startedOn, "the user was not returned to their desktop", sourceLocation: sourceLocation)
}

@Test func aWindowIsCarriedTwoDesktopsAndTheUserIsPutBackWhereTheyWere() throws {
    let world = FakeDesktop()
    try mover(world).move(windowID: 7, toOrdinal: 4, onDisplay: "D")
    #expect(world.windowSpace[7] == [40])
    expectTidy(world)
}

@Test func aWindowAlreadyOnItsDesktopIsNotTouched() throws {
    let world = FakeDesktop()
    try mover(world).move(windowID: 7, toOrdinal: 2, onDisplay: "D")
    #expect(world.switchesPressed == 0)
    #expect(world.log.isEmpty)
}

@Test func aPressThatDoesNotDragIsPulledBackAndTheNextCandidateIsTried() throws {
    let world = FakeDesktop()
    world.candidates = [Point(x: 150, y: 110), Point(x: 400, y: 110)]   // the first is, say, a tab
    try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D")
    #expect(world.windowSpace[7] == [30])
    expectTidy(world)
}

@Test func whenNothingDragsTheWindowNoDesktopIsSwitchedWithAButtonDown() {
    let world = FakeDesktop()
    world.draggable = []
    #expect(throws: DesktopMoveError.self) {
        try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D")
    }
    #expect(world.windowSpace[7] == [20])
    #expect(world.frames[7]?.x == 100)   // nothing was nudged and left
    expectTidy(world)
}

@Test func aSwitchThatDoesNotHappenEndsTheMoveAndReleasesTheWindow() {
    let world = FakeDesktop()
    world.current = 20                    // standing on the window's desktop
    world.switchWorks = false
    #expect(throws: DesktopMoveError.self) {
        try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D")
    }
    #expect(world.windowSpace[7] == [20])
    expectTidy(world, startedOn: 20)
}

@Test func aFullScreenOrEveryDesktopWindowIsRefusedWithoutAnyInput() {
    let world = FakeDesktop()
    world.windowSpace[7] = [10, 20, 30, 40]          // shown on every desktop
    #expect(throws: DesktopMoveError.self) {
        try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D")
    }
    world.windowSpace[7] = [99]                       // a full-screen space
    #expect(throws: DesktopMoveError.self) {
        try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D")
    }
    #expect(world.log.isEmpty)
}

@Test func aTornOffTabIsReportedRatherThanMissed() {
    let world = FakeDesktop()
    world.draggable = []
    world.candidates = [Point(x: 150, y: 110), Point(x: 300, y: 110), Point(x: 450, y: 110)]
    world.pressSpawnsWindow = true
    #expect(throws: DesktopMoveError.self) {
        try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D")
    }
    // One press, then it stops: it must not keep pressing and tear off more.
    #expect(world.appWindows == 4)
    expectTidy(world)
}

@Test func aDesktopThatDoesNotExistIsRefused() {
    let world = FakeDesktop()
    #expect(throws: DesktopMoveError.self) {
        try mover(world).move(windowID: 7, toOrdinal: 9, onDisplay: "D")
    }
    #expect(world.log.isEmpty)
}

@Test func theErrorStillTellsTheUserHowToFinishByHand() {
    #expect(DesktopMoveError("x").description.contains("Mission Control"))
}

@Test func aBrieflyHeldModifierIsWaitedOutAndTheMoveGoesAhead() throws {
    let world = FakeDesktop()
    world.modifierHeldFor = 5
    try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D")
    #expect(world.windowSpace[7] == [30])
    expectTidy(world)
}

@Test func aModifierThatStaysDownStopsTheMoveBeforeAnythingIsPressed() {
    // A held command turns the press into a command-click, which on a document
    // title opens its path menu instead of dragging the window.
    let world = FakeDesktop()
    world.modifierHeldFor = -1
    #expect(throws: DesktopMoveError.self) {
        try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D")
    }
    #expect(world.pressedDown == nil && world.switchesPressed == 0)
    #expect(world.windowSpace[7] == [20])
    expectTidy(world)
}

@Test func escStopsTheMoveButStillReleasesTheWindowAndBringsTheUserHome() {
    let world = FakeDesktop()
    world.cancelAfterSwitches = 1          // Esc lands after the first desktop hop
    #expect(throws: DesktopMoveError.cancelled) {
        try mover(world).move(windowID: 7, toOrdinal: 4, onDisplay: "D")
    }
    expectTidy(world)
}

@Test func aFullScreenSpaceInTheWayDoesNotStrandTheUser() {
    // Measured: a full-screen space sat between desktop 5 and the
    // new desktop 6. The carried window skipped it, but the empty-handed trip
    // home stopped on it, the hop read back as "did not happen", and the user
    // was left on the full-screen space.
    let world = FakeDesktop()
    world.everySpace = [10, 20, 30, 99, 40]   // 99 is full screen
    world.windowSpace[7] = [10]
    #expect(throws: Never.self) { try mover(world).move(windowID: 7, toOrdinal: 4, onDisplay: "D") }
    #expect(world.windowSpace[7] == [40])
    expectTidy(world)
}

@Test func emptyHandedTripsUseTheDirectSwitchAndOnlyTheCarryUsesKeystrokes() {
    // The speed-up: out and back by direct switch (~0.8s any distance), and
    // only the carried leg by control-arrow (~1.45s per desktop).
    let world = FakeDesktop()
    world.windowSpace[7] = [30]
    try? mover(world).move(windowID: 7, toOrdinal: 4, onDisplay: "D")
    #expect(world.windowSpace[7] == [40])
    #expect(world.switchesPressed == 1)    // 30 -> 40, carried
    #expect(world.jumps == 2)              // out to 30, back to 10
    expectTidy(world)
}

@Test func ifTheDirectSwitchDoesNotTakeKeystrokesGetThereInstead() {
    let world = FakeDesktop()
    world.jumpWorks = false
    world.windowSpace[7] = [20]
    #expect(throws: Never.self) { try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D") }
    #expect(world.windowSpace[7] == [30])
    expectTidy(world)
}

@Test func whenEveryWayHomeFailsTheUserIsStillNotLeftOnTheWrongDesktop() {
    let world = FakeDesktop()
    world.jumpWorks = false
    world.switchesWorkFor = 2              // out by keystroke, carried one, then nothing
    world.windowSpace[7] = [20]
    try? mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D")
    // The last-resort jump also fails in this world, so the best that can be
    // checked is that it was attempted rather than the user silently left.
    #expect(world.jumps >= 3)
    #expect(world.held == nil && world.detached == false)
}

@Test func aWindowTheAppOpensWhileItsWindowIsCarriedIsNotCalledATornTab() {
    // Measured: Chess, just relaunched by the restore, created its
    // board overlay window mid-carry. The move had worked — Chess was on the
    // right desktop at the right frame — but was failed as a torn-off tab. A
    // tab can only be torn by a press that did NOT grab the window, so once
    // the window is following, a new window is not a tear.
    let world = FakeDesktop()
    world.carrySpawnsWindow = true
    #expect(throws: Never.self) { try mover(world).move(windowID: 7, toOrdinal: 4, onDisplay: "D") }
    #expect(world.windowSpace[7] == [40])
    expectTidy(world)
}

@Test func aWindowWhosePositionIsReportedLateStillCountsAsFollowing() {
    // Measured on Notes, Terminal and a half-screen window: the
    // first press dragged the window, but its frame read back only 2–7pt moved
    // after 0.1s, so the grab was abandoned; every later attempt then measured
    // against the stale original frame and read -17 to -28pt.
    let world = FakeDesktop()
    world.frameLagReads = 3
    #expect(throws: Never.self) { try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D") }
    #expect(world.windowSpace[7] == [30])
    expectTidy(world)
}

@Test func aTitleStripCoveredForAMomentIsLookedAtAgain() {
    // A notification banner sat over a Stickies note: every point hit-tested as
    // Notification Center, nothing was offered, and the move failed at once.
    let world = FakeDesktop()
    world.coveredFor = 2
    #expect(throws: Never.self) { try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D") }
    #expect(world.windowSpace[7] == [30])
    expectTidy(world)
}

@Test func whenSomethingCoversTheTitleBarTheErrorNamesIt() {
    // Measured: a "Software Update Available" banner parked over a Stickies note.
    let world = FakeDesktop()
    world.candidates = []
    world.cover = "a notification banner — dismiss it"
    do {
        try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D")
        Issue.record("expected a refusal")
    } catch {
        #expect("\(error)".contains("covered by a notification banner"))
    }
    expectTidy(world)
}


// MARK: - Timing

@Test func moveTimingParsesOverridesAndRefusesUnknownKeys() {
    let t = MoveTiming.parse("afterRaise=0.15,afterCarry=0.12,afterRelease=0.2,poll=0.07,afterJump=0.3")
    #expect(t?.afterRaise == 0.15 && t?.afterCarry == 0.12 && t?.afterRelease == 0.2)
    #expect(t?.hopPoll == 0.07 && t?.afterJump == 0.3)
    #expect(MoveTiming.parse("pipeline=0.15") == nil, "removed: bursts were slower")
    #expect(MoveTiming.parse("") == .standard)
    #expect(MoveTiming.parse("afterRaze=0.1") == nil, "a typo must not silently mean the defaults")
    #expect(MoveTiming.parse("afterRaise=fast") == nil)
}

// After a full-screen exit the scan walks every desktop (~9s for 9), so the
// panel must not say "about 2s".
@Test func theScanEstimateCountsTheWalkOnlyWhenThereIsOne() {
    #expect(MoveEstimate.scanSeconds(desktops: 9, walking: false) == 2.0)
    let walk = MoveEstimate.scanSeconds(desktops: 9, walking: true)
    #expect(walk > 9 && walk < 10)                       // 9 × 0.85 + 1.5 = 9.15
    #expect(MoveEstimate.scanSeconds(desktops: 2, walking: true) < walk)
    #expect(MoveEstimate.scanSeconds(desktops: 0, walking: true) > MoveEstimate.walkHome)  // never just "home"
}

// MARK: - A failed grip search leaves the window where it was

@Test func aFailedGripSearchPutsAShovedWindowBackWhereItWas() throws {
    let world = FakeDesktop()
    world.draggable = []
    world.shoveOnPress = (13, 291)
    let start = world.frames[7]!
    #expect(throws: DesktopMoveError.self) { try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D") }
    #expect(world.frames[7] == start, "the failed drag left the window moved")
    #expect(world.windowSpace[7] == [20])
    expectTidy(world)
}

@Test func aFailedGripSearchThatCannotPutTheWindowBackSaysHowFarOffItIs() throws {
    let world = FakeDesktop()
    world.draggable = []
    world.shoveOnPress = (13, 291)
    world.positionWorks = false
    do {
        try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D")
        Issue.record("the move should have failed")
    } catch let error as DesktopMoveError {
        #expect(error.reason.contains("291pt from where it was"), "\(error.reason)")
    }
    #expect(world.positionsSet.count >= 1, "no attempt was made to put it back")
    expectTidy(world)
}

@Test func aFailedGripSearchThatMovedNothingWritesNoPosition() throws {
    let world = FakeDesktop()
    world.draggable = []
    #expect(throws: DesktopMoveError.self) { try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D") }
    #expect(world.positionsSet.isEmpty)
}

// MARK: - control+digit carries a held window in one jump

@Test func aCarryUsesOneControlDigitJumpWhenItIsOffered() throws {
    let world = FakeDesktop()
    world.shortcutOffered = true
    try mover(world).move(windowID: 7, toOrdinal: 4, onDisplay: "D")
    #expect(world.windowSpace[7] == [40])
    #expect(world.shortcutsPressed == [4])
    #expect(world.switchesPressed == 0, "stepped with control-arrow although the jump landed")
    expectTidy(world)
}

@Test func aControlDigitThatDoesNothingFallsBackToSteppingAndIsNotTriedAgain() throws {
    let world = FakeDesktop()
    world.shortcutOffered = true
    world.shortcutWorks = false
    try mover(world).move(windowID: 7, toOrdinal: 4, onDisplay: "D")
    #expect(world.windowSpace[7] == [40])
    #expect(world.shortcutsPressed == [4])
    #expect(world.shortcutFailures == 1)
    #expect(world.switchesPressed == 2)
    world.windowSpace[7] = [20]
    try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D")
    #expect(world.shortcutsPressed == [4], "tried the shortcut again after it failed")
    expectTidy(world)
}

@Test func aControlDigitThatLandsOnTheWrongDesktopStepsOnFromThere() throws {
    let world = FakeDesktop()
    world.shortcutOffered = true
    world.shortcutLandsOn = 1   // behind where it started: steps must count from here
    try mover(world).move(windowID: 7, toOrdinal: 4, onDisplay: "D")
    #expect(world.windowSpace[7] == [40])
    #expect(world.switchesPressed == 3)
    expectTidy(world)
}

@Test func noControlDigitIsPressedWhenItIsNotOffered() throws {
    let world = FakeDesktop()
    try mover(world).move(windowID: 7, toOrdinal: 4, onDisplay: "D")
    #expect(world.shortcutsPressed.isEmpty)
    #expect(world.windowSpace[7] == [40])
}

// MARK: - A window still crossing screens

@Test func aWindowStillCrossingScreensIsWaitedForNotReportedAsOnEveryDesktop() throws {
    // The frame write has already carried it onto the target desktop; a read
    // mid-transfer must not report "not on exactly one desktop".
    let world = FakeDesktop()
    world.windowSpace[7] = [30]
    world.membershipReads = [[20, 30], []]
    try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D")
    #expect(world.switchesPressed == 0)
    #expect(world.log.isEmpty, "touched a window that was already there")
}

@Test func aWindowThatStaysOnEveryDesktopIsStillRefused() {
    let world = FakeDesktop()
    world.windowSpace[7] = [10, 20, 30, 40]
    #expect(throws: DesktopMoveError.self) { try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D") }
    #expect(world.switchesPressed == 0)
}

// MARK: - Speed: windows that cannot be grabbed

@Test func nothingToPressAndNothingCoveringFailsAtOnceWithoutTheBannerRetries() {
    // Some apps' whole top strip is web content, so nothing is offered, and no
    // other app is on top. Waiting 3 x 1.8s for a banner to go would cost
    // ~4.5s a window for nothing.
    let world = FakeDesktop()
    world.candidates = []
    #expect(throws: DesktopMoveError.self) { try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D") }
    #expect(world.candidateLookups == 1, "looked again although nothing covers the window")
    #expect(world.waited < 1)
    expectTidy(world)
}

@Test func aPressThatMovesNothingIsGivenUpAfterAQuarterSecond() {
    // A real follow shows 2-7pt within 0.1s (measured); 0pt after 0.25s is a
    // miss. Without that, cmux took six presses of ~0.9s each.
    let world = FakeDesktop()
    world.draggable = []
    #expect(throws: DesktopMoveError.self) { try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D") }
    #expect(world.waited <= 0.1 + 0.25 + 1e-9, "waited \(world.waited)s for a press that moved nothing")
    expectTidy(world)
}

// MARK: - "Every press missed": the evidence for remembering an app

private func failure(_ world: FakeDesktop, sourceLocation: SourceLocation = #_sourceLocation) -> DesktopMoveError? {
    do {
        try mover(world).move(windowID: 7, toOrdinal: 3, onDisplay: "D")
        Issue.record("the move should have failed", sourceLocation: sourceLocation)
        return nil
    } catch let error as DesktopMoveError {
        return error
    } catch {
        Issue.record("unexpected error \(error)", sourceLocation: sourceLocation)
        return nil
    }
}

@Test func everyPressAtZeroMarksTheErrorAsEveryPressMissed() {
    // As measured with cmux: six presses, the window moved 0pt each time.
    let world = FakeDesktop()
    world.candidates = [Point(x: 150, y: 110), Point(x: 250, y: 110), Point(x: 400, y: 110)]
    world.draggable = []
    let error = failure(world)
    #expect(error?.everyPressMissed == true)
    #expect(error?.reason.contains("no part of its title bar would drag it") == true)
    #expect(error?.reason.contains("log out or restart") == true, "what clears it")
    expectTidy(world)
}

// These may still go with their whole app. Every other
// failure says nothing about whether the window can be dragged.
@Test func aDragCannotMoveAWindowWhenEveryPressMissedOrNothingIsSafeToPress() {
    let missed = FakeDesktop(), nowhere = FakeDesktop()
    missed.draggable = []
    nowhere.candidates = []
    #expect(failure(missed)?.cannotBeDragged == true)
    #expect(failure(nowhere)?.cannotBeDragged == true)

    let covered = FakeDesktop(), shoved = FakeDesktop(), escaped = FakeDesktop(), stuck = FakeDesktop()
    covered.candidates = []
    covered.cover = "a notification banner — dismiss it"
    shoved.draggable = []
    shoved.shoveOnPress = (3, 0)
    escaped.cancelAfterSwitches = 0
    stuck.switchWorks = false
    for (name, world) in [("covered", covered), ("shoved", shoved), ("Esc", escaped), ("no switch", stuck)] {
        #expect(failure(world)?.cannotBeDragged == false, "\(name)")
    }
}

@Test func aPressThatMovedTheWindowIsNotEveryPressMissed() {
    // A Finder window once moved 291pt on a failed search, and Finder normally
    // drags fine: it must not be remembered.
    let world = FakeDesktop()
    world.draggable = []
    world.shoveOnPress = (3, 0)
    #expect(failure(world)?.everyPressMissed == false)
}

@Test func aCoveredStripIsNotEveryPressMissed() {
    let world = FakeDesktop()
    world.draggable = []
    world.cover = "a notification banner — dismiss it"
    #expect(failure(world)?.everyPressMissed == false)
}

@Test func noCandidatesIsNotEveryPressMissed() {
    // Nothing pressed: an app slow to answer Accessibility looks the same.
    let world = FakeDesktop()
    world.candidates = []
    #expect(failure(world)?.everyPressMissed == false)
}

@Test func escIsNeverEveryPressMissed() {
    let world = FakeDesktop()
    world.draggable = []
    world.cancelAfterSwitches = 0
    let error = failure(world)
    #expect(error == .cancelled)
    #expect(error?.everyPressMissed == false)
}

@Test func aPressThatMovedTheWindowWhileHeldIsNotEveryPressMissed() {
    // A press that moved it at all is not the "cannot be grabbed" evidence,
    // even when the window ends back where it started.
    let world = FakeDesktop()
    world.draggable = []
    world.slips = [400]
    let start = world.frames[7]
    let error = failure(world)
    #expect(world.frames[7] == start)
    #expect(error?.everyPressMissed == false)
}

// Only the last press is unguarded — the checks before
// each press do not see what happens during it.

@Test func escDuringTheLastPressIsNotEveryPressMissed() {
    let world = FakeDesktop()
    world.draggable = []
    world.cancelAfterPresses = 1
    #expect(failure(world)?.everyPressMissed == false)
}

@Test func aModifierHeldDuringTheLastPressIsNotEveryPressMissed() {
    // command on a title opens its path menu instead of dragging: a miss
    // that says nothing about the app.
    let world = FakeDesktop()
    world.draggable = []
    world.modifierFromPress = 1
    #expect(failure(world)?.everyPressMissed == false)
}

@Test func aPressWhoseFrameCouldNotBeReadIsNotAMiss() {
    // An app slow to answer: no read is not a 0pt read.
    let world = FakeDesktop()
    world.draggable = []
    world.frameUnreadableWhilePressed = true
    #expect(failure(world)?.everyPressMissed == false)
}
