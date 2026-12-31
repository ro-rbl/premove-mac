import Foundation
import Testing
@testable import PremoveKit

// Remember apps whose windows cannot be grabbed.

private func win(_ id: UInt32, _ bundleID: String, _ appName: String) -> LiveWindow {
    LiveWindow(id: id, bundleID: bundleID, appName: appName, title: "t", indexInApp: 0, displayUUID: "MAC",
               frameInDisplay: Rect(x: 0, y: 0, width: 600, height: 400), spaceOrdinalOnDisplay: 2,
               isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
}

private let dec20 = Date(timeIntervalSince1970: 1_797_732_000)   // 2026-12-20 02:00 UTC: still Dec 19 west of UTC
private let utc = TimeZone(identifier: "UTC")!

private func remembering(_ bundleID: String, _ version: String) -> UngrabbableApps {
    var apps = UngrabbableApps()
    apps.remember(bundleID: bundleID, version: version, session: "login", now: dec20)
    return apps
}

private let stays = "macOS has not let its windows be dragged since 2026-12-20, which logging out or restarting usually clears"

private func tempFile() -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ungrabbable-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("ungrabbable.json")
}

@Test func rememberedAppIsMatchedOnlyAtTheSameVersion() {
    let apps = remembering("com.x", "1.0")
    #expect(apps.entry(bundleID: "com.x", version: "1.0", session: "login") != nil)
    #expect(apps.entry(bundleID: "com.x", version: "1.1", session: "login") == nil)
    #expect(apps.entry(bundleID: "com.x", version: nil, session: "login") == nil)
    #expect(apps.entry(bundleID: "com.y", version: "1.0", session: "login") == nil)
}

// An app must not be skipped for good: a restart clears what made macOS refuse
// its drags.
@Test func rememberedAppIsMatchedOnlyInTheLoginItWasSeenIn() {
    let apps = remembering("com.x", "1.0")
    #expect(apps.entry(bundleID: "com.x", version: "1.0", session: "next login") == nil)
    #expect(apps.entry(bundleID: "com.x", version: "1.0", session: nil) == nil)
    let actions: [RestoreAction] = [.moveToSpace(windowID: 1, displayUUID: "MAC", ordinal: 1)]
    #expect(apps.skipping(actions, live: [win(1, "com.x", "X")], version: { _ in "1.0" }, session: "next login") == actions)
}

@Test func aFileFromBeforeLoginsWereKeptHoldsForNone() throws {
    // A file in the early format, with no "session".
    let url = tempFile()
    try Data(#"{"apps":[{"bundleID":"com.cmuxterm.app","since":"2026-12-21T19:53:19Z","version":"0.65.2 (113)"}]}"#.utf8).write(to: url)
    var apps = UngrabbableApps.load(from: url)
    #expect(apps.apps.count == 1)
    for session in ["login", nil] {
        #expect(apps.entry(bundleID: "com.cmuxterm.app", version: "0.65.2 (113)", session: session) == nil)
        #expect(!apps.skipping([.moveToSpace(windowID: 1, displayUUID: "MAC", ordinal: 1)],
                               live: [win(1, "com.cmuxterm.app", "cmux")], version: { _ in "0.65.2 (113)" }, session: session)
            .contains { if case .cannotGrab = $0 { return true } else { return false } })
    }
    apps.remember(bundleID: "com.cmuxterm.app", version: "0.65.2 (113)", session: "login", now: dec20)
    #expect(apps.apps.count == 1, "the old entry is replaced, not kept beside the new one")
}

@Test func noVersionOrNoLoginIsNeverRemembered() {
    var apps = UngrabbableApps()
    apps.remember(bundleID: "com.x", version: nil, session: "login", now: dec20)
    apps.remember(bundleID: "com.x", version: "1.0", session: nil, now: dec20)
    #expect(apps.apps.isEmpty)
}

@Test func rememberingAgainKeepsTheFirstDateAndANewVersionOrLoginReplacesIt() {
    var apps = remembering("com.x", "1.0")
    apps.remember(bundleID: "com.x", version: "1.0", session: "login", now: dec20.addingTimeInterval(86_400))
    #expect(apps.apps == [UngrabbableApp(bundleID: "com.x", version: "1.0", session: "login", since: dec20)])
    let later = dec20.addingTimeInterval(2 * 86_400)
    apps.remember(bundleID: "com.x", version: "2.0", session: "login", now: later)
    #expect(apps.apps == [UngrabbableApp(bundleID: "com.x", version: "2.0", session: "login", since: later)])
    apps.remember(bundleID: "com.x", version: "2.0", session: "next login", now: dec20)
    #expect(apps.apps == [UngrabbableApp(bundleID: "com.x", version: "2.0", session: "next login", since: dec20)])
}

@Test func rememberedAppsSaveThenLoadRoundTrips() throws {
    let url = tempFile()
    let apps = remembering("com.x", "1.0")
    try apps.save(to: url)
    #expect(UngrabbableApps.load(from: url) == apps)
    #expect(UngrabbableApps.load(from: url.appendingPathExtension("missing")) == UngrabbableApps())
}

@Test func aCorruptFileLoadsAsEmptyAndIsOverwritten() throws {
    let url = tempFile()
    try Data("{".utf8).write(to: url)
    var apps = UngrabbableApps.load(from: url)
    #expect(apps.apps.isEmpty)
    apps.remember(bundleID: "com.x", version: "1.0", session: "login", now: dec20)
    try apps.save(to: url)
    #expect(UngrabbableApps.load(from: url).entry(bundleID: "com.x", version: "1.0", session: "login") != nil)
}

@Test func skippingTurnsMovesIntoOneRowPerApp() {
    let apps = remembering("com.cmux", "1.0")
    let live = [win(1, "com.cmux", "cmux"), win(2, "com.cmux", "cmux"), win(3, "com.apple.TextEdit", "TextEdit")]
    let out = apps.skipping([.moveToSpace(windowID: 1, displayUUID: "MAC", ordinal: 1),
                             .moveToSpace(windowID: 3, displayUUID: "MAC", ordinal: 1),
                             .moveToSpace(windowID: 2, displayUUID: "MAC", ordinal: 3)],
                            live: live, version: { _ in "1.0" }, session: "login", timeZone: utc)
    #expect(out == [.cannotGrab(message: "cmux (2 windows): not moved between desktops — \(stays); until then, drag them "
                                  + "across in Mission Control",
                                windowIDs: [1, 2]),
                    .moveToSpace(windowID: 3, displayUUID: "MAC", ordinal: 1)])
}

@Test func aRememberedAppWindowAlreadyHomeMakesNoRow() {
    let apps = remembering("com.cmux", "1.0")
    let live = [win(1, "com.cmux", "cmux"), win(2, "com.cmux", "cmux")]
    #expect(apps.skipping([], live: live, version: { _ in "1.0" }, session: "login", timeZone: utc) == [])
    let one = apps.skipping([.moveToSpace(windowID: 2, displayUUID: "MAC", ordinal: 1)],
                            live: live, version: { _ in "1.0" }, session: "login", timeZone: utc)
    #expect(one == [.cannotGrab(message: "cmux: not moved between desktops — \(stays); until then, drag it across in "
                                  + "Mission Control",
                                windowIDs: [2])])
}

@Test func skippingKeepsTheFrameWrite() {
    let apps = remembering("com.cmux", "1.0")
    let frame = RestoreAction.setFrame(windowID: 1, displayUUID: "IMAC", frameInDisplay: Rect(x: 1, y: 2, width: 3, height: 4))
    let out = apps.skipping([.moveToSpace(windowID: 1, displayUUID: "IMAC", ordinal: 2), frame],
                            live: [win(1, "com.cmux", "cmux")], version: { _ in "1.0" }, session: "login", timeZone: utc)
    #expect(out.contains(frame))
    #expect(!out.contains { if case .moveToSpace = $0 { return true } else { return false } })
}

@Test func aDifferentVersionIsNotSkipped() {
    let apps = remembering("com.cmux", "1.0")
    let actions: [RestoreAction] = [.moveToSpace(windowID: 1, displayUUID: "MAC", ordinal: 1)]
    #expect(apps.skipping(actions, live: [win(1, "com.cmux", "cmux")], version: { _ in "1.1" }, session: "login") == actions)
    #expect(apps.skipping(actions, live: [win(1, "com.cmux", "cmux")], version: { _ in nil }, session: "login") == actions)
}

// Chrome is an app like any other here: only the empty part beside its tabs is
// pressed (`TabStrip`), so a press cannot land on a tab.
@Test func chromeIsLeftOnlyWhileMacOSRefusesItsDrags() {
    let live = [win(1, "com.google.Chrome", "Google Chrome"), win(3, "com.google.Chrome", "Google Chrome")]
    let actions: [RestoreAction] = [.moveToSpace(windowID: 1, displayUUID: "MAC", ordinal: 1),
                                    .moveToSpace(windowID: 3, displayUUID: "MAC", ordinal: 4)]
    #expect(UngrabbableApps().skipping(actions, live: live, version: { _ in "159" }, session: "login") == actions)
    let refused = remembering("com.google.Chrome", "159")
        .skipping(actions, live: live, version: { _ in "159" }, session: "login", timeZone: utc)
    #expect(refused == [.cannotGrab(message: "Google Chrome (2 windows): not moved between desktops — \(stays); until then, "
                                    + "drag them across in Mission Control", windowIDs: [1, 3])])
}

// MARK: - Apps that can go as a whole

@Test func aRememberedAppThatGoesToOneDesktopKeepsItsMoves() {
    let apps = remembering("com.cmux", "1.0")
    let live = [win(1, "com.cmux", "cmux"), win(2, "com.cmux", "cmux")]   // both on desktop 2
    func skipping(_ actions: [RestoreAction], whole: Bool) -> [RestoreAction] {
        apps.skipping(actions, live: live, version: { _ in "1.0" }, session: "login", movesWhole: { _ in whole })
    }
    let together: [RestoreAction] = [.moveToSpace(windowID: 1, displayUUID: "MAC", ordinal: 3),
                                     .moveToSpace(windowID: 2, displayUUID: "MAC", ordinal: 3)]
    #expect(skipping(together, whole: true) == together)
    #expect(skipping(together, whole: false).count == 1, "the Mac cannot do it, or the Dock holds the app")
    let apart: [RestoreAction] = [.moveToSpace(windowID: 1, displayUUID: "MAC", ordinal: 3),
                                  .moveToSpace(windowID: 2, displayUUID: "MAC", ordinal: 4)]
    #expect(skipping(apart, whole: true).count == 1)
    #expect(skipping([together[0]], whole: true).first != together[0], "its other window stays on desktop 2")
}
