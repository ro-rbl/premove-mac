import Testing
import Foundation
import ApplicationServices
@testable import PremoveSystem
@testable import PremoveKit

private let display = DisplayInfo(uuid: "D1", widthPx: 1440, heightPx: 900,
                                  originX: 0, originY: 0, scale: 1, isMain: true)
private let fingerprint = DisplayFingerprint(displays: [display])

/// A window server that remembers which desktop is showing and can be told to
/// refuse a particular switch, so the "the switch did not land" branch is
/// reachable without waiting for a real one to misbehave.
private final class FakeSwitcher: DesktopSwitching, @unchecked Sendable {
    var spaces: [String: [UInt64]]
    var current: [String: UInt64]
    /// Spaces the window server will silently decline to switch to. Silently is
    /// the point: the real SPI returns void, so a refusal is only ever visible
    /// in the read-back.
    var refuses: Set<UInt64> = []
    /// Every space handed to `setCurrentSpace`, in order, including the return.
    private(set) var requested: [UInt64] = []

    init(spaces: [String: [UInt64]], current: [String: UInt64]) {
        self.spaces = spaces; self.current = current
    }

    func userSpaces(onDisplay uuid: String) -> [UInt64] { spaces[uuid] ?? [] }
    func currentSpace(onDisplay uuid: String) -> UInt64? { current[uuid] }
    func setCurrentSpace(_ space: UInt64, onDisplay uuid: String) -> Bool {
        requested.append(space)
        if refuses.contains(space) { return true }   // attempted, but does not land
        current[uuid] = space
        return true
    }
    /// Homes asked for through the real transition, and whether it lands.
    private(set) var returnedHome: [UInt64] = []
    var realTransitionLands = true
    func returnHome(_ space: UInt64, onDisplay uuid: String) {
        returnedHome.append(space)
        if realTransitionLands { current[uuid] = space }
    }
}

/// Reports whatever windows the fake world has placed on the desktop that is
/// currently showing — the property that makes the walk observable at all.
private final class PerDesktopScanner: WindowScanning {
    let switcher: FakeSwitcher
    var windowsBySpace: [UInt64: [LiveWindow]]
    var throwOnSpace: UInt64?
    private(set) var scannedSpaces: [UInt64] = []

    init(switcher: FakeSwitcher, windowsBySpace: [UInt64: [LiveWindow]]) {
        self.switcher = switcher; self.windowsBySpace = windowsBySpace
    }

    func scan(fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan {
        let space = switcher.current["D1"] ?? 0
        scannedSpaces.append(space)
        if space == throwOnSpace { throw ScanFailure() }
        let windows = windowsBySpace[space] ?? []
        rememberScan(windows)
        return AXWindowSource.Scan(fingerprint: fingerprint, windows: windows,
                                   skipped: [], limitations: [])
    }

    /// Mimics AXWindowSource exactly: the handle table is rebuilt on every scan,
    /// so only the most recent desktop's windows resolve. That is the whole
    /// reason the walking scanner has to accumulate them.
    func element(for windowID: UInt32) -> AXUIElement? {
        lastScanIDs.contains(windowID) ? AXUIElementCreateApplication(getpid()) : nil
    }
    private var lastScanIDs: Set<UInt32> = []
    func rememberScan(_ windows: [LiveWindow]) { lastScanIDs = Set(windows.map(\.id)) }
    struct ScanFailure: Error {}
}

private func window(id: UInt32, bundle: String, ordinal: Int) -> LiveWindow {
    LiveWindow(id: id, bundleID: bundle, appName: bundle, title: "w\(id)", indexInApp: 0,
               displayUUID: "D1", frameInDisplay: Rect(x: 0, y: 0, width: 10, height: 10),
               spaceOrdinalOnDisplay: ordinal, isMinimized: false, isFullScreen: false,
               isHidden: false, isOnAllSpaces: false)
}

/// Desktops 1..3 are spaces 3, 5, 4. The user is standing on desktop 2.
private func makeWorld() -> (FakeSwitcher, PerDesktopScanner) {
    let switcher = FakeSwitcher(spaces: ["D1": [3, 5, 4]], current: ["D1": 5])
    let scanner = PerDesktopScanner(switcher: switcher, windowsBySpace: [
        3: [window(id: 1, bundle: "com.one", ordinal: 1)],
        5: [window(id: 2, bundle: "com.two", ordinal: 2)],
        4: [window(id: 3, bundle: "com.three", ordinal: 3)],
    ])
    return (switcher, scanner)
}

private func makeScanner(_ switcher: FakeSwitcher, _ source: PerDesktopScanner) -> AllDesktopsScanner {
    // No real waiting: the settle delay is the only slow part and it has nothing
    // to decide, so tests drive it as a no-op.
    AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in })
}

@Test func everyDesktopIsScannedNotJustTheOneOnScreen() throws {
    // The whole point. Accessibility alone sees only the desktop in front of
    // the user: measured, 6 windows captured out of 13.
    let (switcher, source) = makeWorld()
    let scan = try makeScanner(switcher, source).scan(fingerprint: fingerprint)
    #expect(scan.windows.map(\.id).sorted() == [1, 2, 3])
    #expect(Set(source.scannedSpaces) == [3, 5, 4])
}

@Test func theDesktopOnScreenIsScannedFirstAndWithoutASwitch() throws {
    let (switcher, source) = makeWorld()
    _ = try makeScanner(switcher, source).scan(fingerprint: fingerprint)
    #expect(source.scannedSpaces.first == 5)
    // 3 and 4 to walk, directly; never 5 on the way in. The way back to 5 goes
    // through the real transition, not a direct switch.
    #expect(switcher.requested == [3, 4])
    #expect(switcher.returnedHome == [5])
}

@Test func theUserIsReturnedToTheDesktopTheyWereOn() throws {
    let (switcher, source) = makeWorld()
    _ = try makeScanner(switcher, source).scan(fingerprint: fingerprint)
    #expect(switcher.current["D1"] == 5)
    #expect(switcher.returnedHome == [5])
}

@Test func theUserIsReturnedEvenWhenAScanThrowsPartWayThrough() throws {
    // A walk that gives up holding the user on desktop 3 has broken something
    // no error message repairs: they did not ask to be moved. The return has to
    // run on the failure path too, not only the happy one.
    let (switcher, source) = makeWorld()
    source.throwOnSpace = 4
    #expect(throws: PerDesktopScanner.ScanFailure.self) {
        _ = try makeScanner(switcher, source).scan(fingerprint: fingerprint)
    }
    #expect(switcher.current["D1"] == 5)
}

@Test func aSwitchThatDoesNotLandIsReportedRatherThanScannedAnyway() throws {
    // The SPI returns void, so a refused switch is indistinguishable from a
    // successful one except by reading back. Scanning anyway would attribute
    // the desktop we are still standing on to the desktop we failed to reach —
    // silently duplicating one desktop's windows and losing another's.
    let (switcher, source) = makeWorld()
    switcher.refuses = [4]
    let scan = try makeScanner(switcher, source).scan(fingerprint: fingerprint)

    // Exactly two scans, not three: asserting only that space 4 was never
    // scanned would also pass if the walk scanned the desktop it was stuck on a
    // second time, which is the actual failure mode being guarded against.
    #expect(source.scannedSpaces == [5, 3])
    #expect(scan.windows.map(\.id).sorted() == [1, 2])
    // Names the desktop it could not reach. A bare "a desktop failed" would
    // leave the user unable to tell which part of their layout is missing.
    #expect(scan.limitations.contains { $0.contains("Desktop 3") })
}

@Test func aRefusedSwitchStillLeavesTheUserWhereTheyStarted() throws {
    let (switcher, source) = makeWorld()
    switcher.refuses = [4]
    _ = try makeScanner(switcher, source).scan(fingerprint: fingerprint)
    #expect(switcher.current["D1"] == 5)
}

@Test func aSingleDesktopMachineIsNeverSwitchedAtAll() throws {
    // Most machines have one desktop. Paying a switch and a settle there, or
    // worse flickering the screen, would be a cost for nothing.
    let switcher = FakeSwitcher(spaces: ["D1": [3]], current: ["D1": 3])
    let source = PerDesktopScanner(switcher: switcher,
                                   windowsBySpace: [3: [window(id: 1, bundle: "com.one", ordinal: 1)]])
    let scan = try makeScanner(switcher, source).scan(fingerprint: fingerprint)
    #expect(switcher.requested.isEmpty)
    #expect(scan.windows.map(\.id) == [1])
}

@Test func whatEachDesktopCouldNotCaptureIsCarriedThroughTheMerge() throws {
    // `skipped` is how the project refuses to lose a window silently. A merge
    // that kept only the last desktop's would reintroduce exactly that loss.
    let (switcher, _) = makeWorld()
    // A different window skipped on each desktop: every one must survive.
    let scanner = AllDesktopsScanner(source: SkippingScanner(switcher: switcher) { space in
        AXWindowSource.SkippedWindow(appName: "Ghost", bundleID: "com.ghost",
                                     reason: .noMatchingDisplay, detail: "window 0 (id \(space)) off screen")
    }, switcher: switcher, settle: { _ in })
    let scan = try scanner.scan(fingerprint: fingerprint)
    #expect(scan.skipped.count == 3)              // one per desktop walked
    #expect(Set(scan.skipped.map(\.detail)).count == 3)
    #expect(scan.skipped.allSatisfy { $0.bundleID == "com.ghost" })
}

@Test func aWindowSkippedOnEveryDesktopIsReportedOnce() throws {
    // Measured: three cmux windows Accessibility lists from every
    // desktop came back from a six-desktop walk as "18 unreadable". The same
    // window counted once per desktop overstates the gap sixfold.
    let (switcher, _) = makeWorld()
    let scanner = AllDesktopsScanner(source: SkippingScanner(switcher: switcher) { _ in
        AXWindowSource.SkippedWindow(appName: "Ghost", bundleID: "com.ghost",
                                     reason: .noWindowID, detail: "window 0 has no CGWindowID")
    }, switcher: switcher, settle: { _ in })
    let scan = try scanner.scan(fingerprint: fingerprint)
    #expect(scan.skipped.count == 1)
}

/// Reports one skipped window per scan, built from the desktop on screen, so
/// the merge's handling of `skipped` is observable independently of the
/// window list.
private final class SkippingScanner: WindowScanning {
    let switcher: FakeSwitcher
    let skip: (UInt64) -> AXWindowSource.SkippedWindow
    init(switcher: FakeSwitcher, skip: @escaping (UInt64) -> AXWindowSource.SkippedWindow) {
        self.switcher = switcher; self.skip = skip
    }
    func scan(fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan {
        AXWindowSource.Scan(fingerprint: fingerprint, windows: [],
                            skipped: [skip(switcher.currentSpace(onDisplay: "D1") ?? 0)],
                            limitations: ["same note every time"])
    }
    func element(for windowID: UInt32) -> AXUIElement? { nil }
}

@Test func aLimitationRepeatedOnEveryDesktopIsReportedOnce() throws {
    // Every desktop's scan reports the same standing limitations. Printing
    // "windows cannot be moved between desktops" five times teaches the user to
    // skim past the notes, which is where the real ones live.
    let (switcher, _) = makeWorld()
    let scanner = AllDesktopsScanner(source: SkippingScanner(switcher: switcher) { _ in
        AXWindowSource.SkippedWindow(appName: "Ghost", bundleID: "com.ghost", reason: .noWindowID, detail: "d")
    }, switcher: switcher, settle: { _ in })
    let scan = try scanner.scan(fingerprint: fingerprint)
    #expect(scan.limitations.filter { $0 == "same note every time" }.count == 1)
}


// MARK: - Handles must survive the walk

@Test func aHandleFromTheFirstDesktopStillResolvesAfterTheWalkEnds() throws {
    // MEASURED: a window CAN be placed from another desktop
    // through a handle captured while standing on its own — cross-desktop AX
    // read AND write both work, exactly, 0pt. That is what lets restore walk
    // once, come home, and place everything from one place.
    //
    // It only works if the handles survive. AXWindowSource rebuilds its table on
    // every scan, so after a five-desktop walk it holds handles for the desktop
    // the walk FINISHED on and nothing else — every earlier desktop's windows
    // would be unplaceable, which is precisely the layout restore exists to fix.
    let (switcher, source) = makeWorld()
    let scanner = makeScanner(switcher, source)
    _ = try scanner.scan(fingerprint: fingerprint)

    // Window 2 is on the desktop the walk started from, window 3 on the one it
    // ended on. The underlying source can only resolve the latter.
    #expect(source.element(for: 2) == nil, "fixture check: the raw source must have forgotten it")
    #expect(scanner.element(for: 2) != nil)
    #expect(scanner.element(for: 3) != nil)
}

@Test func aWindowThatWasNeverScannedHasNoHandle() {
    // Accumulating must not turn into inventing. A handle for a window no scan
    // ever saw would send a write to whatever that id now belongs to.
    let (switcher, source) = makeWorld()
    let scanner = makeScanner(switcher, source)
    #expect(scanner.element(for: 999) == nil)
}

// MARK: - Two displays (multi-display part 1)

/// Sees the desktop showing on EVERY display at once, the way one AX scan does.
private final class TwoDisplayScanner: WindowScanning {
    let switcher: FakeSwitcher
    let windowsBySpace: [UInt64: [LiveWindow]]
    private(set) var scans = 0
    init(switcher: FakeSwitcher, windowsBySpace: [UInt64: [LiveWindow]]) {
        self.switcher = switcher; self.windowsBySpace = windowsBySpace
    }
    func scan(fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan {
        scans += 1
        let showing = switcher.current.values.sorted()
        return AXWindowSource.Scan(fingerprint: fingerprint,
                                   windows: showing.flatMap { windowsBySpace[$0] ?? [] },
                                   skipped: [], limitations: [])
    }
    func element(for windowID: UInt32) -> AXUIElement? { nil }
}

@Test func twoDisplaysAreWalkedTogetherAndTheOneDesktopDisplayIsNeverSwitched() throws {
    // The MacBook has several desktops, the iMac one.
    let imacDisplay = DisplayInfo(uuid: "D2", widthPx: 1920, heightPx: 1080,
                                  originX: 1440, originY: 0, scale: 1, isMain: false)
    let switcher = FakeSwitcher(spaces: ["D1": [3, 5, 4], "D2": [9]], current: ["D1": 5, "D2": 9])
    var onIMac = window(id: 20, bundle: "com.claude", ordinal: 1)
    onIMac.displayUUID = "D2"
    let source = TwoDisplayScanner(switcher: switcher, windowsBySpace: [
        3: [window(id: 1, bundle: "com.one", ordinal: 1)],
        5: [window(id: 2, bundle: "com.two", ordinal: 2)],
        4: [window(id: 3, bundle: "com.three", ordinal: 3)],
        9: [onIMac],
    ])
    let scan = try AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in })
        .scan(fingerprint: DisplayFingerprint(displays: [display, imacDisplay]))
    // Every window once, the iMac's included although every round saw it.
    #expect(scan.windows.map(\.id).sorted() == [1, 2, 3, 20])
    #expect(scan.windows.first { $0.id == 20 }?.displayUUID == "D2")
    // One scan per MacBook desktop, not one per desktop of both displays.
    #expect(source.scans == 3)
    #expect(!switcher.requested.contains(9))
    #expect(switcher.current == ["D1": 5, "D2": 9])
}

// MARK: - Esc stops the walk

@Test func escDuringAWalkStopsItAndThrowsCancelled() throws {
    // The walk checks for Esc between desktops; otherwise Esc would do nothing
    // until every desktop had been visited.
    let (switcher, source) = makeWorld()
    var asked = 0
    let scanner = AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                     cancelled: { asked += 1; return asked > 1 })
    #expect(throws: DesktopMoveError.cancelled) { try scanner.scan(fingerprint: fingerprint) }
    #expect(switcher.current["D1"] == 5)   // still taken back to the desktop it started on
}

@Test func finderWindowsGetTheirFolderAndFinderIsAskedOnlyWhenOneIsOpen() throws {
    // Accessibility gives no folder for a Finder window; one Apple Event per
    // walk does. Not asked at all when no Finder window is open.
    let switcher = FakeSwitcher(spaces: ["D1": [3]], current: ["D1": 3])
    var asked = 0
    let withFinder = TwoDisplayScanner(switcher: switcher, windowsBySpace: [
        3: [window(id: 7, bundle: "com.apple.finder", ordinal: 1), window(id: 8, bundle: "com.two", ordinal: 1)]])
    let scan = try AllDesktopsScanner(source: withFinder, switcher: switcher, settle: { _ in },
                                      folders: { asked += 1; return [7: "file:///Users/me/output/", 8: "file:///x/"] })
        .scan(fingerprint: DisplayFingerprint(displays: [display]))
    #expect(scan.windows.first { $0.id == 7 }?.documentURL == "file:///Users/me/output/")
    #expect(scan.windows.first { $0.id == 8 }?.documentURL == nil)
    #expect(asked == 1)

    let without = TwoDisplayScanner(switcher: switcher, windowsBySpace: [3: [window(id: 8, bundle: "com.two", ordinal: 1)]])
    _ = try AllDesktopsScanner(source: without, switcher: switcher, settle: { _ in },
                               folders: { asked += 1; return [:] })
        .scan(fingerprint: DisplayFingerprint(displays: [display]))
    #expect(asked == 1, "Finder was sent an Apple Event with no Finder window open")
}

// MARK: - Looking again after launches without walking

private let fp = DisplayFingerprint(displays: [display])

@Test func afterALaunchOnlyTheDesktopOnScreenIsReadAgain() throws {
    let (switcher, source) = makeWorld()
    let scanner = AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                     appWindows: { _ in [9] }, existingWindows: { [1, 2, 3, 9] })
    let before = try scanner.scan(fingerprint: fp)
    let walked = switcher.requested.count
    // The launched app opened window 9 on the desktop on screen (space 5).
    source.windowsBySpace[5, default: []].append(window(id: 9, bundle: "com.new", ordinal: 2))
    let after = try scanner.rescan(after: before, changedApps: ["com.new"], fingerprint: fp)
    #expect(switcher.requested.count == walked, "the quick look switched desktops")
    #expect(after.windows.map(\.id).sorted() == [1, 2, 3, 9])
}

@Test func aLaunchedAppsWindowOnAnotherDesktopMakesItWalkAgain() throws {
    // macOS can restore an app's windows onto their old desktops; reading only
    // the one on screen would miss them and New Window would open duplicates.
    let (switcher, source) = makeWorld()
    let scanner = AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                     appWindows: { _ in [9] }, existingWindows: { [1, 2, 3, 9] })
    let before = try scanner.scan(fingerprint: fp)
    source.windowsBySpace[4, default: []].append(window(id: 9, bundle: "com.new", ordinal: 3))
    let walked = switcher.requested.count
    let after = try scanner.rescan(after: before, changedApps: ["com.new"], fingerprint: fp)
    #expect(switcher.requested.count > walked)
    #expect(after.windows.contains { $0.id == 9 })
}

@Test func quickMergeDropsClosedWindowsAndKeepsAKnownFolder() {
    var finder = window(id: 5, bundle: "com.apple.finder", ordinal: 2)
    finder.documentURL = "file:///Users/me/output/"
    let previous = [window(id: 1, bundle: "com.one", ordinal: 1), finder, window(id: 7, bundle: "com.gone", ordinal: 3)]
    var moved = window(id: 1, bundle: "com.one", ordinal: 2)
    moved.frameInDisplay = Rect(x: 50, y: 50, width: 10, height: 10)
    let merged = QuickRescan.merge(previous: previous,
                                   visible: [moved, window(id: 5, bundle: "com.apple.finder", ordinal: 2)],
                                   existing: [1, 5])
    #expect(merged.map(\.id).sorted() == [1, 5], "window 7 no longer exists")
    #expect(merged.first { $0.id == 1 }?.frameInDisplay.x == 50, "a window seen now uses its new reading")
    #expect(merged.first { $0.id == 5 }?.documentURL == "file:///Users/me/output/")
}


// MARK: - Ending a walk through the real transition, so that no windows of other
// desktops stay drawn on screen

@Test func aWalkEndsByGoingHomeThroughTheRealTransition() throws {
    let (switcher, source) = makeWorld()
    _ = try makeScanner(switcher, source).scan(fingerprint: fp)
    #expect(switcher.returnedHome == [5])
    #expect(switcher.current["D1"] == 5)
    // Landed, so no direct switch home on top of it: the last direct switch
    // was the walk's own last desktop.
    #expect(switcher.requested.last != 5)
}

@Test func whenTheRealTransitionDoesNotLandTheWalkSwitchesHomeDirectly() throws {
    let (switcher, source) = makeWorld()
    switcher.realTransitionLands = false
    _ = try makeScanner(switcher, source).scan(fingerprint: fp)
    #expect(switcher.returnedHome == [5])
    #expect(switcher.requested.last == 5)
    #expect(switcher.current["D1"] == 5, "the user must never be left on another desktop")
}

@Test func aWalkThatNeverLeftHomeDoesNotTransition() throws {
    let switcher = FakeSwitcher(spaces: ["D1": [3]], current: ["D1": 3])
    let source = PerDesktopScanner(switcher: switcher, windowsBySpace: [3: [window(id: 1, bundle: "com.one", ordinal: 1)]])
    _ = try makeScanner(switcher, source).scan(fingerprint: fp)
    #expect(switcher.returnedHome.isEmpty)
}


// MARK: - The undo scan without a walk

/// What the window list shows on the desktops that are not on screen.
private func otherDesktops() -> [LiveWindow] {
    [window(id: 1, bundle: "com.one", ordinal: 1), window(id: 3, bundle: "com.three", ordinal: 3)]
}

/// A layout that recorded those windows under the same titles.
private let knownLayout = otherDesktops().map { $0.asRecord() }

@Test func theQuickScanReadsOtherDesktopsFromTheWindowListWithoutSwitching() throws {
    let (switcher, source) = makeWorld()
    let scanner = AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                     windowList: { _ in otherDesktops() }, titlesReadable: { true })
    let scan = try scanner.quickScan(fingerprint: fp, layout: knownLayout)
    #expect(switcher.requested.isEmpty, "the quick scan switched desktops")
    #expect(switcher.returnedHome.isEmpty)
    #expect(source.scannedSpaces == [5], "only the desktop on screen is read over Accessibility")
    #expect(scan.windows.map(\.id).sorted() == [1, 2, 3])
    #expect(scan.otherDesktopsFromWindowList)
    #expect(scan.windowListOnly == [1, 3])
    #expect(scanner.element(for: 2) != nil, "the desktop on screen was read: its window has a handle")
    #expect(scanner.element(for: 1) == nil, "a window-list window has no handle")
}

@Test func windowListWindowsAreMarkedMinimizedUnknownAndScreenWindowsAreNot() throws {
    let (switcher, source) = makeWorld()
    let scan = try AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                      windowList: { _ in otherDesktops() }, titlesReadable: { true })
        .quickScan(fingerprint: fp, layout: knownLayout)
    #expect(scan.windows.first { $0.id == 1 }?.minimizedUnknown == true)
    #expect(scan.windows.first { $0.id == 2 }?.minimizedUnknown == nil)
}

/// Measured: asked about one window alone, the
/// window server returns no row for a minimized one and a row for a normal
/// one on another desktop. A window-list window whose state that reading
/// gives is no longer unknown; one it cannot say about stays unknown.
@Test func aWindowListWindowTakesItsMinimizedStateFromTheWindowServerWhenItCanSay() throws {
    let (switcher, source) = makeWorld()
    var asked: [UInt32] = []
    let scan = try AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                      windowList: { _ in otherDesktops() }, titlesReadable: { true },
                                      minimizedNow: { ids in asked = ids.sorted(); return [1: true] })
        .quickScan(fingerprint: fp, layout: knownLayout)
    #expect(asked == [1, 3], "only window-list windows are asked about")
    let one = scan.windows.first { $0.id == 1 }, three = scan.windows.first { $0.id == 3 }
    #expect(one?.isMinimized == true)
    #expect(one?.minimizedUnknown == nil)
    #expect(three?.isMinimized == false)
    #expect(three?.minimizedUnknown == true, "no answer for it: still unknown")
}

@Test func aWindowAccessibilityReadIsNotTakenAgainFromTheWindowList() throws {
    let (switcher, source) = makeWorld()
    var stale = window(id: 2, bundle: "com.two", ordinal: 2)
    stale.title = "from the window list"
    let scan = try AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                      windowList: { _ in otherDesktops() + [stale] }, titlesReadable: { true })
        .quickScan(fingerprint: fp, layout: knownLayout)
    #expect(scan.windows.filter { $0.id == 2 }.count == 1)
    #expect(scan.windows.first { $0.id == 2 }?.title == "w2", "the Accessibility reading wins")
    #expect(!scan.windowListOnly.contains(2))
}

@Test func withoutReadableTitlesTheQuickScanWalksAsBefore() throws {
    // Titles pair windows; without them two swapped windows of one app read
    // as in place and nothing would be done or said.
    let (switcher, source) = makeWorld()
    let scan = try AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                      windowList: { _ in otherDesktops() }, titlesReadable: { false })
        .quickScan(fingerprint: fp, layout: knownLayout)
    #expect(!switcher.requested.isEmpty, "it should have walked")
    #expect(!scan.otherDesktopsFromWindowList)
    #expect(scan.windowListOnly.isEmpty)
}

@Test func aWalkLeavesNoWindowMarkedAsReadFromTheWindowList() throws {
    let (switcher, source) = makeWorld()
    let scan = try AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                      windowList: { _ in otherDesktops() }, titlesReadable: { true })
        .scan(fingerprint: fp)
    #expect(!scan.otherDesktopsFromWindowList)
    #expect(scan.windowListOnly.isEmpty)
    #expect(scan.windows.allSatisfy { $0.minimizedUnknown == nil })
}

@Test func aQuickLookAfterAQuickScanKeepsTheWindowListWindowsMarked() throws {
    let (switcher, source) = makeWorld()
    let scanner = AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                     appWindows: { _ in [] }, existingWindows: { [1, 2, 3, 9] },
                                     windowList: { _ in otherDesktops() }, titlesReadable: { true })
    let before = try scanner.quickScan(fingerprint: fp, layout: knownLayout)
    source.windowsBySpace[5, default: []].append(window(id: 9, bundle: "com.new", ordinal: 2))
    let after = try scanner.rescan(after: before, changedApps: ["com.new"], fingerprint: fp)
    #expect(switcher.requested.isEmpty)
    #expect(after.windows.map(\.id).sorted() == [1, 2, 3, 9])
    #expect(after.otherDesktopsFromWindowList)
    #expect(after.windowListOnly == [1, 3])
    #expect(scanner.element(for: 9) != nil)
}

@Test func aQuickLookThatHasToWalkClearsTheWindowListMarks() throws {
    let (switcher, source) = makeWorld()
    let scanner = AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                     appWindows: { _ in [9] }, existingWindows: { [1, 2, 3, 9] },
                                     windowList: { _ in otherDesktops() }, titlesReadable: { true })
    let before = try scanner.quickScan(fingerprint: fp, layout: knownLayout)
    source.windowsBySpace[4, default: []].append(window(id: 9, bundle: "com.new", ordinal: 3))
    let after = try scanner.rescan(after: before, changedApps: ["com.new"], fingerprint: fp)
    #expect(!switcher.requested.isEmpty)
    #expect(!after.otherDesktopsFromWindowList)
    #expect(after.windowListOnly.isEmpty)
}

@Test func aWindowListTitleTheLayoutDoesNotKnowMakesItWalk() throws {
    // Chrome's window-list title has no profile tail (measured).
    let (switcher, source) = makeWorld()
    var chrome = window(id: 1, bundle: "com.one", ordinal: 1).asRecord()
    chrome.title = "w1 - Google Chrome - Alex"
    let scan = try AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                      windowList: { _ in otherDesktops() }, titlesReadable: { true })
        .quickScan(fingerprint: fp, layout: [chrome])
    #expect(!switcher.requested.isEmpty, "it should have walked")
    #expect(!scan.otherDesktopsFromWindowList)
    // On purpose: the desktop on screen is
    // read alongside the tokens, before the walk is decided, so a restore
    // that walks reads it once for nothing (~0.35s), then once per desktop.
    #expect(source.scannedSpaces.count == 4, "one read alongside the tokens, then one per desktop")
}


// MARK: - Other desktops through Accessibility tokens

/// The fake world of `makeWorld`, whose source also reads the other desktops
/// "through tokens". Like `AXWindowSource`, those handles come back in the
/// reading and never through `element(for:)`, which only the scan of the
/// desktop on screen fills. The two reads run at the same time, so the
/// token read touches nothing the scan does.
private final class TokenWorldScanner: WindowScanning {
    let inner: PerDesktopScanner
    let tokenWindows: [LiveWindow]?
    /// Windows the "tokens" say Accessibility does not show at all.
    var notShown: Set<UInt32> = []
    /// Token windows whose handle does not resolve.
    var noHandle: Set<UInt32> = []
    init(_ inner: PerDesktopScanner, tokenWindows: [LiveWindow]?) { self.inner = inner; self.tokenWindows = tokenWindows }
    func scan(fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan {
        try inner.scan(fingerprint: fingerprint)
    }
    func element(for windowID: UInt32) -> AXUIElement? { inner.element(for: windowID) }
    func readOtherDesktops(fingerprint: DisplayFingerprint) throws -> OtherDesktopsReading? {
        let notShown = notShown, noHandle = noHandle
        return tokenWindows.map { windows in
            var handles: [UInt32: AXUIElement] = [:]
            for window in windows where !noHandle.contains(window.id) {
                handles[window.id] = AXUIElementCreateApplication(getpid())
            }
            return OtherDesktopsReading(windows: windows, notShownToAccessibility: notShown, handles: handles)
        }
    }
}

/// What the window list shows: Chrome-like titles the layout never recorded.
private func staleWindowList() -> [LiveWindow] {
    otherDesktops().map { var w = $0; w.title = "page only"; return w }
}

@Test func otherDesktopsReadThroughTokensNeedNoWalkAndHaveHandles() throws {
    // What the window list cannot do: Chrome's titles there
    // have no profile, so the layout's titles never match and every restore
    // would walk. Read over Accessibility, the titles are the layout's own.
    let (switcher, inner) = makeWorld()
    let source = TokenWorldScanner(inner, tokenWindows: otherDesktops())
    let scanner = AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                     windowList: { _ in staleWindowList() }, titlesReadable: { true })
    let scan = try scanner.quickScan(fingerprint: fp, layout: knownLayout)
    #expect(switcher.requested.isEmpty, "it walked")
    #expect(scan.windows.map(\.id).sorted() == [1, 2, 3])
    #expect(scan.windows.first { $0.id == 1 }?.title == "w1", "the Accessibility reading, not the window list's")
    #expect(scan.windows.first { $0.id == 1 }?.minimizedUnknown == nil, "minimized state was read")
    #expect(scan.windowListOnly.isEmpty)
    #expect(scanner.element(for: 1) != nil, "the token handle outlives the read of the desktop on screen")
    #expect(scanner.element(for: 3) != nil)
}

@Test func aWindowTheTokensDidNotReachComesFromTheWindowListMarkedSo() throws {
    let (switcher, inner) = makeWorld()
    let source = TokenWorldScanner(inner, tokenWindows: [window(id: 1, bundle: "com.one", ordinal: 1)])
    let scan = try AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                      windowList: { _ in otherDesktops() }, titlesReadable: { true })
        .quickScan(fingerprint: fp, layout: knownLayout)
    #expect(switcher.requested.isEmpty)
    #expect(scan.windows.map(\.id).sorted() == [1, 2, 3])
    #expect(scan.windowListOnly == [3])
    #expect(scan.windows.first { $0.id == 3 }?.minimizedUnknown == true)
    #expect(scan.windows.first { $0.id == 1 }?.minimizedUnknown == nil)
}

@Test func aWindowTheTokensDidNotReachStillHasItsTitleChecked() throws {
    let (switcher, inner) = makeWorld()
    let source = TokenWorldScanner(inner, tokenWindows: [window(id: 1, bundle: "com.one", ordinal: 1)])
    _ = try AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                               windowList: { _ in staleWindowList() }, titlesReadable: { true })
        .quickScan(fingerprint: fp, layout: knownLayout)
    #expect(!switcher.requested.isEmpty, "window 3's window-list title is unknown to the layout: it must walk")
}

@Test func aTokenWindowWithoutAHandleCountsAsNotReached() throws {
    // Read but not reachable: acting on it would fail with "no live handle",
    // so it is left to the window list, where a needed action makes it walk.
    let (switcher, inner) = makeWorld()
    let source = TokenWorldScanner(inner, tokenWindows: otherDesktops())
    source.noHandle = [3]
    let scan = try AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                      windowList: { _ in otherDesktops() }, titlesReadable: { true })
        .quickScan(fingerprint: fp, layout: knownLayout)
    #expect(scan.windowListOnly == [3])
}

@Test func aWindowAccessibilityDoesNotShowAtAllIsLeftOutAsAWalkWould() throws {
    // As Wispr Flow's main window: in the window list, absent from
    // a walk and from a full token sweep. Its window-list title is unknown to
    // the layout, which would make every restore walk for nothing.
    let (switcher, inner) = makeWorld()
    let source = TokenWorldScanner(inner, tokenWindows: [window(id: 1, bundle: "com.one", ordinal: 1)])
    source.notShown = [3]
    let scan = try AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                      windowList: { _ in staleWindowList() }, titlesReadable: { true })
        .quickScan(fingerprint: fp, layout: knownLayout)
    #expect(switcher.requested.isEmpty, "it walked")
    #expect(scan.windows.map(\.id).sorted() == [1, 2])
    #expect(scan.windowListOnly.isEmpty)
}

@Test func anAppWithAWindowAccessibilityDoesNotShowIsReportedAsNotShowingAll() throws {
    // So nothing is reopened for it: Fusion's main window can have no window
    // id, and then its record looks missing.
    let (switcher, inner) = makeWorld()
    let source = TokenWorldScanner(inner, tokenWindows: [window(id: 1, bundle: "com.one", ordinal: 1)])
    source.notShown = [3]
    let scan = try AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                      windowList: { _ in otherDesktops() }, titlesReadable: { true })
        .quickScan(fingerprint: fp, layout: knownLayout)
    #expect(scan.skipped.contains { $0.bundleID == "com.three" && $0.reason == .axListedFewerThanCGWindowList })
    #expect(!scan.skipped.contains { $0.bundleID == "com.one" })
}


// MARK: - Record, verify and dry-run without a walk

@Test func aFullScanReadsOtherDesktopsThroughTokensWithoutSwitching() throws {
    let (switcher, inner) = makeWorld()
    let source = TokenWorldScanner(inner, tokenWindows: otherDesktops())
    let scanner = AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                     windowList: { _ in staleWindowList() }, titlesReadable: { true })
    let scan = try scanner.scanWithoutWalking(fingerprint: fp)
    #expect(switcher.requested.isEmpty, "it walked")
    #expect(switcher.returnedHome.isEmpty)
    #expect(scan.windows.map(\.id).sorted() == [1, 2, 3])
    #expect(scan.windows.first { $0.id == 1 }?.title == "w1", "Accessibility's reading, never the window list's")
    #expect(!scan.otherDesktopsFromWindowList, "a complete reading, as a walk's")
    #expect(scan.windowListOnly.isEmpty)
    #expect(scanner.element(for: 1) != nil && scanner.element(for: 2) != nil)
}

@Test func aFullScanWalksWhenTheTokensMissAWindowTheWindowListShows() throws {
    // A record must not lose a real window: there is no window-list stand-in here.
    let (switcher, inner) = makeWorld()
    let source = TokenWorldScanner(inner, tokenWindows: [window(id: 1, bundle: "com.one", ordinal: 1)])
    let scan = try AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                      windowList: { _ in otherDesktops() }, titlesReadable: { true })
        .scanWithoutWalking(fingerprint: fp)
    #expect(!switcher.requested.isEmpty, "window 3 was not read: it must walk")
    #expect(scan.windows.map(\.id).sorted() == [1, 2, 3])
}

@Test func aFullScanWalksWhenTokensAreNotAvailable() throws {
    let (switcher, inner) = makeWorld()
    let source = TokenWorldScanner(inner, tokenWindows: nil)
    // An empty window list: unavailable tokens alone must make it walk.
    _ = try AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                               windowList: { _ in [] }, titlesReadable: { true })
        .scanWithoutWalking(fingerprint: fp)
    #expect(!switcher.requested.isEmpty)
}

@Test func aWindowNotShownToAccessibilityIsReportedButDoesNotMakeItsAppUnreadable() throws {
    // A walk never flags these (Wispr Flow's ordered-out main window), and a
    // layout that marks an app unreadable leaves all its windows alone.
    let (switcher, inner) = makeWorld()
    let source = TokenWorldScanner(inner, tokenWindows: [window(id: 1, bundle: "com.one", ordinal: 1)])
    source.notShown = [3]
    let scan = try AllDesktopsScanner(source: source, switcher: switcher, settle: { _ in },
                                      windowList: { _ in otherDesktops() }, titlesReadable: { true })
        .scanWithoutWalking(fingerprint: fp)
    #expect(switcher.requested.isEmpty)
    #expect(scan.windows.map(\.id).sorted() == [1, 2])
    #expect(scan.skipped.contains { $0.bundleID == "com.three" && $0.reason == .notShownToAccessibility })
    #expect(!scan.skipped.contains { $0.reason == .axListedFewerThanCGWindowList })
}

// MARK: - The first look's reads at the same time

/// Each caller waits, up to 2s, until `parties` callers have arrived. Every
/// caller sees all of them only if the calls were running at the same time:
/// one after another, the first gives up alone.
private final class Rendezvous: @unchecked Sendable {
    private let condition = NSCondition()
    private let parties: Int
    private var arrived = 0
    private var outcomes: [Bool] = []
    init(parties: Int) { self.parties = parties }
    func arrive() {
        condition.lock()
        arrived += 1
        condition.broadcast()
        let deadline = Date().addingTimeInterval(2)
        while arrived < parties, condition.wait(until: deadline) {}
        outcomes.append(arrived >= parties)
        condition.unlock()
    }
    var met: [Bool] { condition.lock(); defer { condition.unlock() }; return outcomes }
}

/// `TokenWorldScanner`, whose two reads each stop at `meeting`.
private final class MeetingScanner: WindowScanning {
    let inner: TokenWorldScanner
    let meeting: Rendezvous
    init(_ inner: TokenWorldScanner, _ meeting: Rendezvous) { self.inner = inner; self.meeting = meeting }
    func scan(fingerprint: DisplayFingerprint) throws -> AXWindowSource.Scan {
        meeting.arrive()
        return try inner.scan(fingerprint: fingerprint)
    }
    func element(for windowID: UInt32) -> AXUIElement? { inner.element(for: windowID) }
    func readOtherDesktops(fingerprint: DisplayFingerprint) throws -> OtherDesktopsReading? {
        meeting.arrive()
        return try inner.readOtherDesktops(fingerprint: fingerprint)
    }
}

@Test func theFirstLooksThreeReadsRunAtTheSameTime() throws {
    // One after another they took 0.30 + 0.35 + 0.22s (48 windows, 9
    // desktops): the tokens, the desktop on screen, Finder's folders.
    for quick in [false, true] {
        let (switcher, inner) = makeWorld()
        let meeting = Rendezvous(parties: 3)
        let scanner = AllDesktopsScanner(source: MeetingScanner(TokenWorldScanner(inner, tokenWindows: otherDesktops()), meeting),
                                         switcher: switcher, settle: { _ in },
                                         folders: { meeting.arrive(); return [:] },
                                         windowList: { _ in otherDesktops() }, titlesReadable: { true },
                                         finderListed: { true })
        let scan = quick ? try scanner.quickScan(fingerprint: fp, layout: knownLayout)
                         : try scanner.scanWithoutWalking(fingerprint: fp)
        let name = quick ? "quickScan" : "scanWithoutWalking"
        #expect(switcher.requested.isEmpty, "\(name) walked")
        #expect(scan.windows.map(\.id).sorted() == [1, 2, 3])
        #expect(meeting.met == [true, true, true], "\(name): a read ran alone")
        #expect(scanner.element(for: 1) != nil && scanner.element(for: 2) != nil && scanner.element(for: 3) != nil,
                "\(name): a handle was lost")
    }
}

@Test func finderFoldersReadAlongsideTheFirstLookAreUsedAndNotReadAgain() throws {
    for quick in [false, true] {
        let (switcher, inner) = makeWorld()
        inner.windowsBySpace[5] = [window(id: 2, bundle: "com.apple.finder", ordinal: 2)]
        var asked = 0
        let scanner = AllDesktopsScanner(source: TokenWorldScanner(inner, tokenWindows: otherDesktops()),
                                         switcher: switcher, settle: { _ in },
                                         folders: { asked += 1; return [2: "file:///x/"] },
                                         windowList: { _ in otherDesktops() }, titlesReadable: { true },
                                         finderListed: { true })
        let scan = quick ? try scanner.quickScan(fingerprint: fp, layout: knownLayout)
                         : try scanner.scanWithoutWalking(fingerprint: fp)
        #expect(scan.windows.first { $0.id == 2 }?.documentURL == "file:///x/")
        #expect(asked == 1, "\(quick ? "quickScan" : "scanWithoutWalking") asked Finder \(asked) times")
    }
}

@Test func aFinderWindowTheWindowServerDidNotListStillGetsItsFolderAfterwards() throws {
    // The window-server check only starts the folders early. A Finder window
    // that Accessibility read anyway still gets its folder, one read later.
    for quick in [false, true] {
        let (switcher, inner) = makeWorld()
        inner.windowsBySpace[5] = [window(id: 2, bundle: "com.apple.finder", ordinal: 2)]
        var asked = 0
        let scanner = AllDesktopsScanner(source: TokenWorldScanner(inner, tokenWindows: otherDesktops()),
                                         switcher: switcher, settle: { _ in },
                                         folders: { asked += 1; return [2: "file:///x/"] },
                                         windowList: { _ in otherDesktops() }, titlesReadable: { true },
                                         finderListed: { false })
        let scan = quick ? try scanner.quickScan(fingerprint: fp, layout: knownLayout)
                         : try scanner.scanWithoutWalking(fingerprint: fp)
        #expect(scan.windows.first { $0.id == 2 }?.documentURL == "file:///x/")
        #expect(asked == 1)
    }
}
