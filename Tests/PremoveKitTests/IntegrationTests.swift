import Testing
@testable import PremoveKit

private let display = DisplayInfo(uuid: "AAA", widthPx: 1440, heightPx: 900,
                                  originX: 0, originY: 0, scale: 1, isMain: true)

@Test func unavailableSpacesProviderNeverEmitsSpaceWork() {
    let spaces = UnavailableSpacesProvider()
    #expect(spaces.isAvailable == false)
    #expect(spaces.userSpaceOrdinals().isEmpty)
    #expect(spaces.spaceOrdinal(forWindow: 1, displayUUID: "AAA") == nil)
}

// Many tests rest on the test doubles, so they are exercised here rather than
// first being trusted inside a planner test that would fail ambiguously if a
// double misbehaved.

@Test func fakeLauncherRecordsLaunchesAndMarksAppRunning() throws {
    let launcher = FakeLauncher(running: ["com.already"])
    #expect(launcher.runningBundleIDs() == ["com.already"])

    try launcher.launch(bundleID: "com.slack")
    #expect(launcher.launched == ["com.slack"])
    #expect(launcher.runningBundleIDs().contains("com.slack"))

    try launcher.hide(bundleID: "com.already")
    #expect(launcher.hidden == ["com.already"])
}

@Test func fakeWindowSourceAndTopologyReturnWhatTheyWereGiven() throws {
    let window = LiveWindow(id: 7, bundleID: "com.slack", appName: "Slack", title: "general",
                            indexInApp: 0, displayUUID: "AAA",
                            frameInDisplay: Rect(x: 0, y: 0, width: 400, height: 300),
                            spaceOrdinalOnDisplay: 1, isMinimized: false,
                            isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    #expect(try FakeWindowSource([window]).liveWindows() == [window])

    let fingerprint = DisplayFingerprint(displays: [display])
    #expect(try FakeTopology(fingerprint: fingerprint).currentFingerprint().id == fingerprint.id)
}

// The end-to-end pass:
// fake window source plus the unavailable-spaces stand-in, driving both
// planner passes.
@Test func fullPassLaunchesMissingAppsThenPlacesWhatAppears() throws {
    let saved = WindowRecord(bundleID: "com.slack", appName: "Slack", title: "general",
                             indexInApp: 0, displayUUID: "AAA",
                             frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600),
                             spaceOrdinalOnDisplay: 1, isMinimized: false, isFullScreen: false,
                             isHidden: false, isOnAllSpaces: false)
    let profile = Profile(name: "Work",
                          displayFingerprint: DisplayFingerprint(displays: [display]),
                          windows: [saved])

    let launcher = FakeLauncher(running: [])
    let launches = RestorePlanner.planLaunches(profile: profile,
                                               runningBundleIDs: launcher.runningBundleIDs())
    #expect(launches == [.launch(bundleID: "com.slack"),
                         .awaitWindows(bundleID: "com.slack", timeout: 15)])

    // Perform the launch pass against the fake.
    for action in launches {
        if case .launch(let bundleID) = action { try launcher.launch(bundleID: bundleID) }
    }
    #expect(launcher.launched == ["com.slack"])

    // The app is now "running" and its window has appeared in the wrong place.
    let source = FakeWindowSource([
        LiveWindow(id: 7, bundleID: "com.slack", appName: "Slack", title: "general",
                   indexInApp: 0, displayUUID: "AAA",
                   frameInDisplay: Rect(x: 0, y: 0, width: 400, height: 300),
                   spaceOrdinalOnDisplay: 1, isMinimized: false, isFullScreen: false,
                   isHidden: false, isOnAllSpaces: false)
    ])
    let placement = RestorePlanner.planPlacement(profile: profile,
                                                 live: try source.liveWindows(),
                                                 capabilities: PlannerCapabilities(spacesAvailable: false))
    #expect(placement.contains(.setFrame(windowID: 7, displayUUID: "AAA",
                                         frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600))))
}
