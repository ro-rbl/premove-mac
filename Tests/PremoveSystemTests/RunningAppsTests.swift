import Testing
import Foundation
import AppKit
@testable import PremoveSystem

// The same defect has turned up in four places:
//
//   launching   — Calculator and Dictionary launched, were genuinely running,
//                 and never appeared in the collection (WorkspaceLauncher).
//   unhiding    — four apps reported "the system refused" (RestoreExecutor).
//   launch      — hasStandardWindow never saw a window for 5 of 6 apps, while a
//   detection     fresh query saw a real AXStandardWindow within 0.33-2.79s.
//   the scan    — AXWindowSource enumerated apps from it, so a just-launched
//                 app's windows were invisible to record AND restore.
//
// `NSWorkspace.shared.runningApplications` is refreshed by notifications
// delivered on the MAIN thread's run loop. The CLI never pumps one, so in that
// process the collection is frozen at whatever existed when it started.

@Test func theStaleWorkspaceCollectionIsNotReachedForOutsideOneHelper() throws {
    // A source-level guard, because a local fix does not tell the next author.
    // RunningApps is the one place allowed to
    // touch it, and only because it merges something fresh in.
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let sources = root.appendingPathComponent("Sources/PremoveSystem")
    let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)

    var offenders: [String] = []
    for file in files where file.pathExtension == "swift" && file.lastPathComponent != "RunningApps.swift" {
        for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false) {
            let code = line.trimmingCharacters(in: .whitespaces)
            guard !code.hasPrefix("//"), !code.hasPrefix("///") else { continue }
            if code.contains("NSWorkspace.shared.runningApplications") {
                offenders.append("\(file.lastPathComponent): \(code)")
            }
        }
    }
    #expect(offenders.isEmpty, "use RunningApps.current() instead: \(offenders)")
}

@Test func mergingTheTwoSourcesNeverListsTheSameProcessTwice() {
    // The fresh side and the workspace side overlap for every app that was
    // already running. Listing one twice would make the scan AX-enumerate it
    // twice and report its windows twice.
    let me = NSRunningApplication.current
    let merged = RunningApps.merge(workspace: [me], fromWindows: [me])
    #expect(merged.count == 1)
    #expect(merged.first?.processIdentifier == me.processIdentifier)
}

@Test func anAppOnlyTheFreshSideKnowsAboutIsStillIncluded() {
    // The whole point: the window-derived side is what carries an app that
    // launched after this process started.
    let me = NSRunningApplication.current
    #expect(RunningApps.merge(workspace: [], fromWindows: [me]).count == 1)
}

@Test func currentNeverLosesAnythingTheOldCollectionWouldHaveReported() {
    // The helper ADDS to the workspace collection; it must never subtract. A
    // regression here would silently shrink every scan, and a scan that came
    // back short would read as an Accessibility failure rather than as this.
    //
    // Asserted as a superset by pid rather than against a named app, so it does
    // not depend on what happens to be running. An earlier version of this test
    // asserted that `NSRunningApplication.current` was present — which is a pid
    // of -1 in a test process, i.e. the instrument was wrong, not the code.
    let before = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
    let after = Set(RunningApps.current().map(\.processIdentifier))
    #expect(before.subtracting(after).isEmpty)
    #expect(!after.isEmpty)
}

// An app's version for remembering it as ungrabbable.
@Test func anAppVersionJoinsTheShortVersionAndTheBuild() {
    #expect(AppVersion.format(short: "1.2", build: "345") == "1.2 (345)")
    #expect(AppVersion.format(short: "1.2", build: nil) == "1.2")
    #expect(AppVersion.format(short: nil, build: "345") == "345")
    #expect(AppVersion.format(short: nil, build: nil) == nil)
    #expect(AppVersion.format(short: " ", build: "") == nil)
}

// Bundle caches Info.plist per path, so a long-running menu bar app would keep
// reading the version from before an in-place update.
@Test func anAppVersionIsReadAfreshAfterTheAppUpdatesInPlace() throws {
    let app = FileManager.default.temporaryDirectory.appendingPathComponent("premove-ver-\(UUID().uuidString)/Fake.app")
    let contents = app.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    func write(_ version: String) throws {
        let plist: [String: Any] = ["CFBundleIdentifier": "com.example.fake", "CFBundleShortVersionString": version]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
    }
    try write("1.0")
    #expect(AppVersion.read(bundleURL: app) == "1.0")
    try write("2.0")
    #expect(AppVersion.read(bundleURL: app) == "2.0")
}
