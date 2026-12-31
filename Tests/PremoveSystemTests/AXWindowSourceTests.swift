import Testing
import Foundation
import CoreGraphics
import ApplicationServices
@testable import PremoveSystem
@testable import PremoveKit

// MARK: - CGWindowList reconciliation

@Test func layerZeroCountsIgnoreNonZeroLayersAndMalformedEntries() {
    let info: [[String: Any]] = [
        [kCGWindowOwnerPID as String: pid_t(10), kCGWindowLayer as String: 0],
        [kCGWindowOwnerPID as String: pid_t(10), kCGWindowLayer as String: 0],
        // A menu bar / HUD window sits above layer 0 and is not a real window.
        [kCGWindowOwnerPID as String: pid_t(10), kCGWindowLayer as String: 25],
        [kCGWindowOwnerPID as String: pid_t(11), kCGWindowLayer as String: 0],
        // Malformed entries must be skipped, not crash or miscount.
        [kCGWindowLayer as String: 0],
        [kCGWindowOwnerPID as String: pid_t(12)],
    ]
    let counts = AXWindowSource.layerZeroWindowCounts(from: info)
    #expect(counts[10] == 2)
    #expect(counts[11] == 1)
    #expect(counts[12] == nil)
}

@Test func reconciliationReportsAgreementShortfallAndNothingToCompare() {
    // AX saw everything CGWindowList did.
    #expect(AXWindowSource.reconcile(axCount: 3, cgCount: 3) == .agrees)
    // AX saw more than CGWindowList (offscreen windows CG does not list) --
    // not a shortfall, nothing is being lost.
    #expect(AXWindowSource.reconcile(axCount: 4, cgCount: 3) == .agrees)
    // The failure this exists to catch: AX returned success but came up short.
    #expect(AXWindowSource.reconcile(axCount: 0, cgCount: 2) == .axShort(missing: 2))
    #expect(AXWindowSource.reconcile(axCount: 1, cgCount: 3) == .axShort(missing: 2))
    // CGWindowList has nothing to compare against, so silence is not evidence.
    #expect(AXWindowSource.reconcile(axCount: 0, cgCount: 0) == .nothingToCompare)
}

@Test func anEmptyReadIsNeverTrustedEvenWhenNothingIsExpected() {
    // CGWindowList's on-screen list omits minimized windows, so `expected` is
    // legitimately 0 for an app whose windows are all minimized. Trusting the
    // first read there is exactly where the known empty-list flake silently
    // drops every window of that app -- and reconcile(0, 0) reports nothing.
    #expect(AXWindowSource.needsAnotherRead(count: 0, expected: 0))
    #expect(AXWindowSource.needsAnotherRead(count: 0, expected: 3))
    #expect(AXWindowSource.needsAnotherRead(count: 1, expected: 3))
    // A non-empty read that meets or beats expectation is trustworthy.
    #expect(!AXWindowSource.needsAnotherRead(count: 3, expected: 3))
    #expect(!AXWindowSource.needsAnotherRead(count: 5, expected: 3))
    #expect(!AXWindowSource.needsAnotherRead(count: 2, expected: 0))
}

@Test func aShortfallIsAShortfallEvenWhenAXReturnedSomething() {
    // The bug is not "AX returned nothing" -- it is "AX returned fewer than
    // exist", which loses a window while still looking like a successful read.
    guard case .axShort(let missing) = AXWindowSource.reconcile(axCount: 2, cgCount: 5) else {
        Issue.record("expected a shortfall")
        return
    }
    #expect(missing == 3)
}

// MARK: - Against the real window server

/// Not a pure test. Enumerates this machine's actual windows and asserts the
/// scan is internally consistent. "It builds" is not evidence that enumeration
/// works, and a single clean run is not evidence either — the AX window list
/// is intermittently empty, so this runs the scan repeatedly.
/// Opt-in for the same reason as the topology live test: it needs a real
/// window server and real windows, and would fail on a headless runner.
///   PREMOVE_LIVE_TESTS=1 swift test
@Test(.enabled(if: ProcessInfo.processInfo.environment["PREMOVE_LIVE_TESTS"] != nil))
func realScanIsInternallyConsistentAcrossRepeatedRuns() throws {
    let source = AXWindowSource(topology: DisplayTopology(), spaces: UnavailableSpacesProvider())

    for attempt in 1...3 {
        let scan = try source.scan()

        // Every window must resolve back to a handle the executor can act on.
        for window in scan.windows {
            #expect(source.element(for: window.id) != nil,
                    "attempt \(attempt): no AX handle for window \(window.id)")
        }
        // CGWindowIDs must be unique within a scan, or the handle table has
        // silently collapsed two windows into one.
        #expect(Set(scan.windows.map(\.id)).count == scan.windows.count)
        // indexInApp must be contiguous from 0 within each app, which is what
        // filtering panels out before indexing is supposed to guarantee.
        for (_, group) in Dictionary(grouping: scan.windows, by: \.bundleID) {
            #expect(Set(group.map(\.indexInApp)) == Set(0..<group.count))
        }
        // Frames are display-relative, so a recorded frame must sit inside its
        // display rather than carrying global coordinates.
        #expect(scan.windows.allSatisfy { $0.frameInDisplay.width > 0 && $0.frameInDisplay.height > 0 })
        // Not observable, so the limitation must be declared rather than
        // silently expressed as a false.
        #expect(scan.limitations.contains { $0.contains("isOnAllSpaces") })
        #expect(scan.windows.allSatisfy { $0.spaceOrdinalOnDisplay == nil })

        print("[scan \(attempt)] \(scan.windows.count) windows, \(scan.skipped.count) skipped")
        for skip in scan.skipped { print("    skipped \(skip.appName): \(skip.reason.rawValue) — \(skip.detail)") }
    }
}

/// Regression: the window filter was an ALLOW-list requiring
/// `AXSubrole == AXStandardWindow`, which is wrong in both directions on this
/// OS. Measured: Chess's board window reports `AXUnknown` and was excluded — a
/// main window silently missing from the recorded layout — while TextEdit's
/// Open panel reports `AXStandardWindow` and was included, which is the exact
/// thing the filter existed to exclude.
@Test func theWindowFilterKeepsRealWindowsAndDropsOnlyNonPlaceableOnes() {
    let window = kAXWindowRole as String

    // Chess's board window: role AXWindow, subrole AXUnknown. The old
    // allow-list required AXStandardWindow and silently dropped it — a real
    // main window missing from the recorded layout.
    #expect(AXWindowSource.isRecordable(role: window, subrole: "AXUnknown"))
    // A window with no subrole at all must still be recorded.
    #expect(AXWindowSource.isRecordable(role: window, subrole: nil))
    #expect(AXWindowSource.isRecordable(role: window, subrole: "AXStandardWindow"))
    // A dialog is something the user treats as a window; the deny-list stays
    // narrow because dropping a real window is silent and permanent while
    // including a panel is a visible wart the matcher already tolerates.
    #expect(AXWindowSource.isRecordable(role: window, subrole: "AXDialog"))

    // Sheets are attached to a parent and cannot be placed independently.
    #expect(!AXWindowSource.isRecordable(role: window, subrole: "AXSheet"))
    #expect(!AXWindowSource.isRecordable(role: window, subrole: "AXSystemDialog"))
    #expect(!AXWindowSource.isRecordable(role: window, subrole: "AXSystemFloatingWindow"))

    // Anything that is not a window at all is not a window, whatever its
    // subrole says. Dropping this check is what let the TextEdit Open panel in.
    #expect(!AXWindowSource.isRecordable(role: "AXButton", subrole: "AXStandardWindow"))
    #expect(!AXWindowSource.isRecordable(role: nil, subrole: "AXStandardWindow"))
}

/// Shows what desktop each live window reports, and whether that resolves to a
/// user-space ordinal. A window on
/// a FULL-SCREEN space is not on any user space, so a nil ordinal there is
/// correct rather than a failure to read.
///
///   PREMOVE_LIVE_TESTS=1 swift test --filter desktopOrdinals
@Test(.enabled(if: ProcessInfo.processInfo.environment["PREMOVE_LIVE_TESTS"] != nil))
func desktopOrdinalsAreReadWhenTheWindowIsOnAUserSpace() throws {
    let provider = ReadOnlySpacesProvider()
    print("[spaces] canReadSpaces=\(provider.canReadSpaces) isAvailable=\(provider.isAvailable)")
    for (display, spaces) in provider.userSpaceOrdinals() {
        print("[spaces] display \(display.prefix(8)) user spaces: \(spaces)")
    }

    let source = AXWindowSource(topology: DisplayTopology(), spaces: provider)
    let scan = try source.scan()
    for window in scan.windows {
        let membership = CGSSPI.spaces(for: [window.id])
        // EXACTLY one: a window shown on every desktop (measured: Wispr Flow's
        // reports all seven) is deliberately given no ordinal, and counting
        // "on any user space" made the test fail on correct behaviour.
        let onUserSpace = (provider.userSpaceOrdinals()[window.displayUUID]?
            .filter(membership.contains).count ?? 0) == 1
        print("[spaces] \(window.appName) id=\(window.id) reports \(membership) "
            + "onUserSpace=\(onUserSpace) ordinal=\(String(describing: window.spaceOrdinalOnDisplay))")
        // The invariant: an ordinal is present exactly when the window sits on
        // one of its display's user spaces. Anything else means reading is
        // broken rather than inapplicable.
        #expect((window.spaceOrdinalOnDisplay != nil) == onUserSpace)
    }
}

// MARK: - Counting only what the desktop on screen could actually show

@Test func theCrossCheckCountsOnlyWindowsOnTheDesktopCurrentlyShowing() {
    // MEASURED: CGWindowList's on-screen list does not track a desktop switch.
    // Standing on a desktop with nothing on it, it still reported 12 layer-0
    // windows, unchanged 4 seconds later. So the raw count is not an
    // expectation for what Accessibility should see here — AX reports the
    // desktop on screen, and comparing the two makes every window on every
    // other desktop look like a window AX failed to read.
    let info: [[String: Any]] = [
        [kCGWindowLayer as String: 0, kCGWindowOwnerPID as String: pid_t(10), kCGWindowNumber as String: 1],
        [kCGWindowLayer as String: 0, kCGWindowOwnerPID as String: pid_t(10), kCGWindowNumber as String: 2],
        [kCGWindowLayer as String: 0, kCGWindowOwnerPID as String: pid_t(10), kCGWindowNumber as String: 3],
    ]
    let counts = AXWindowSource.layerZeroWindowCounts(from: info, onVisibleSpaces: [1, 2])
    #expect(counts[10] == 2)
}

@Test func anUnreadableSpaceMembershipCountsEveryWindowAsBefore() {
    // nil means membership could not be read at all, not "no windows are
    // visible". Treating it as an empty set would silence the cross-check
    // entirely and hide the AX empty-list flake it exists to catch.
    let info: [[String: Any]] = [
        [kCGWindowLayer as String: 0, kCGWindowOwnerPID as String: pid_t(10), kCGWindowNumber as String: 1],
        [kCGWindowLayer as String: 0, kCGWindowOwnerPID as String: pid_t(10), kCGWindowNumber as String: 2],
    ]
    #expect(AXWindowSource.layerZeroWindowCounts(from: info, onVisibleSpaces: nil)[10] == 2)
}

@Test func aWindowWithNoIdIsCountedRatherThanQuietlyDropped() {
    // A CG entry with no window number cannot be tested for membership. Dropping
    // it would lower the expectation and turn a genuine AX shortfall into
    // apparent agreement — failing open in the one direction that loses windows.
    let info: [[String: Any]] = [
        [kCGWindowLayer as String: 0, kCGWindowOwnerPID as String: pid_t(10)],
        [kCGWindowLayer as String: 0, kCGWindowOwnerPID as String: pid_t(10), kCGWindowNumber as String: 9],
    ]
    #expect(AXWindowSource.layerZeroWindowCounts(from: info, onVisibleSpaces: [1])[10] == 1)
}

@Test func aZeroSizedWindowIsNotCountedAsAWindowAccessibilityShouldHaveFound() {
    // MEASURED: Gemini owns a 0x0 layer-0 window that CGWindowList reports as
    // on-screen. Accessibility exposes it as role=AXGroup subrole=AXHostingView
    // — correctly not a window — so the cross-check reported "1 could not be
    // read" on every single restore. Nothing was being lost; the baseline was
    // counting something that is not a window.
    //
    // A window with no area cannot be seen, cannot be placed, and cannot be the
    // window a user is missing. Excluding it lowers the expected count, which is
    // the direction that normally risks hiding a real shortfall — but a REAL
    // window is never 0x0, so nothing real can hide here.
    let info: [[String: Any]] = [
        [kCGWindowLayer as String: 0, kCGWindowOwnerPID as String: pid_t(10),
         kCGWindowNumber as String: 1,
         kCGWindowBounds as String: ["Width": 0, "Height": 0]],
        [kCGWindowLayer as String: 0, kCGWindowOwnerPID as String: pid_t(10),
         kCGWindowNumber as String: 2,
         kCGWindowBounds as String: ["Width": 800, "Height": 600]],
    ]
    #expect(AXWindowSource.layerZeroWindowCounts(from: info)[10] == 1)
}

@Test func aWindowWithNoReadableBoundsIsStillCounted() {
    // Missing bounds is not evidence of zero size. Dropping it would lower the
    // expectation on a guess, which is the direction that hides a real loss.
    let info: [[String: Any]] = [
        [kCGWindowLayer as String: 0, kCGWindowOwnerPID as String: pid_t(10),
         kCGWindowNumber as String: 1],
    ]
    #expect(AXWindowSource.layerZeroWindowCounts(from: info)[10] == 1)
}

@Test func aWindowWithOnlyOneZeroDimensionIsAlsoNotAWindow() {
    let info: [[String: Any]] = [
        [kCGWindowLayer as String: 0, kCGWindowOwnerPID as String: pid_t(10),
         kCGWindowNumber as String: 1,
         kCGWindowBounds as String: ["Width": 1200, "Height": 0]],
    ]
    #expect(AXWindowSource.layerZeroWindowCounts(from: info)[10] == nil)
}

// cmux's two menu-bar status items, 34x0 and 32x0, are listed as windows with no
// window id. They must not be reported as "could not be captured" on every run.
@Test func aZeroSizeAccessibilityWindowIsNotAWindow() {
    #expect(AXWindowSource.hasNoArea(Rect(x: 0, y: 1080, width: 34, height: 0)))
    #expect(AXWindowSource.hasNoArea(Rect(x: 0, y: 1080, width: 0, height: 20)))
    #expect(!AXWindowSource.hasNoArea(Rect(x: -1710, y: 38, width: 1710, height: 1007)))
    // A small real window (cmux's 64x64 and 104x21 helpers) is not skipped
    // here; an unreadable frame stays a reported gap.
    #expect(!AXWindowSource.hasNoArea(Rect(x: 1143, y: 708, width: 104, height: 21)))
    #expect(!AXWindowSource.hasNoArea(nil))
}
