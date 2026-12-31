import Testing
import Foundation
import AppKit
import ApplicationServices
@testable import PremoveSystem
@testable import PremoveKit

/// The launch path against real apps.
///
/// Nothing is ever quit to create the "not running" condition — this project
/// never quits an app — so these tests adapt to the machine and skip, loudly,
/// when every candidate is already up.
///
///   PREMOVE_LIVE_TESTS=1 swift test --filter LaunchPath
///
/// Whatever gets launched is HIDDEN afterwards, never quit.
private let candidates = ["com.apple.calculator", "com.apple.Dictionary",
                          "com.apple.FontBook", "com.apple.Chess",
                          "com.apple.Stickies", "com.apple.Preview"]

private func firstNotRunning() -> String? {
    candidates.first { NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["PREMOVE_LIVE_TESTS"] != nil))
func launchingAnAppThatIsNotRunningMakesItAppear() throws {
    guard let bundleID = firstNotRunning() else {
        print("[launch-path] every candidate is already running — skipping rather than quitting one")
        return
    }
    let launcher = WorkspaceLauncher()
    print("[launch-path] launching \(bundleID)")
    try launcher.launch(bundleID: bundleID)

    // Checked through the non-cached API, for the reason launch() documents:
    // NSWorkspace.runningApplications is refreshed by main-thread notifications
    // that never arrive inside this process, so it reported a successfully
    // launched app as missing for ten full seconds.
    #expect(!NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty)

    try launcher.hide(bundleID: bundleID)
    print("[launch-path] \(bundleID) left running but hidden")
}

/// A MEASUREMENT, not a gate.
///
/// It records how long a just-launched, non-activated app takes to expose a
/// window to Accessibility — the `awaitWindows` step the executor depends on
/// before it can place anything it launched. It deliberately does not assert a
/// deadline, because the honest answer is currently "sometimes
/// never": Preview and Font Book each launched successfully and exposed no AX
/// window within 15s, while Font Book demonstrably had one when queried later.
///
/// That is an open risk, not a solved problem. Asserting a
/// deadline here would either fail the suite permanently or, worse, get tuned
/// until it passed — which is how a real defect becomes a green check.
@Test(.enabled(if: ProcessInfo.processInfo.environment["PREMOVE_LIVE_TESTS"] != nil))
func measureTimeForALaunchedAppToExposeAWindowToAccessibility() throws {
    guard let bundleID = firstNotRunning() else {
        print("[await-measure] every candidate is already running — nothing to measure")
        return
    }
    let launcher = WorkspaceLauncher()
    try launcher.launch(bundleID: bundleID)

    let start = Date()
    var sawWindow = false
    while Date().timeIntervalSince(start) < 20, !sawWindow {
        if AXWindowSource.hasStandardWindow(bundleID: bundleID) { sawWindow = true } else { usleep(250_000) }
    }
    let elapsed = String(format: "%.1f", Date().timeIntervalSince(start))
    if sawWindow {
        print("[await-measure] \(bundleID) exposed a window to AX after \(elapsed)s")
    } else {
        print("[await-measure] \(bundleID) exposed NO window to AX within \(elapsed)s "
            + "— restore cannot place windows of apps it launches while this holds")
    }

    try launcher.hide(bundleID: bundleID)
}
