import Testing
import Foundation
@testable import PremoveKit

// As measured: the MacBook has 5 desktops, the iMac 2, and Mission
// Control calls the iMac's second desktop "Desktop 7".
private let numbering = DesktopNumbering(displays: [.init(uuid: "MAC", desktops: 5),
                                                    .init(uuid: "IMAC", desktops: 2)])

@Test func missionControlNumbersDesktopsAcrossDisplays() {
    #expect(numbering.number(display: "MAC", ordinal: 3) == 3)
    #expect(numbering.number(display: "IMAC", ordinal: 1) == 6)
    #expect(numbering.number(display: "IMAC", ordinal: 2) == 7)
}

@Test func anUnknownDisplayKeepsItsOwnNumber() {
    #expect(numbering.number(display: "TV", ordinal: 2) == 2)
}

@Test func theSheetUsesMissionControlNumbers() {
    let mac = DisplayInfo(uuid: "MAC", widthPx: 3420, heightPx: 2224, originX: 0, originY: 0, scale: 2, isMain: true)
    let imac = DisplayInfo(uuid: "IMAC", widthPx: 1920, heightPx: 1080, originX: 1710, originY: 0, scale: 1, isMain: false)
    let window = WindowRecord(bundleID: "com.apple.TextEdit", appName: "TextEdit", title: "Notes", indexInApp: 0,
                              displayUUID: "IMAC", frameInDisplay: Rect(x: 1, y: 2, width: 3, height: 4),
                              spaceOrdinalOnDisplay: 2, isMinimized: false, isFullScreen: false,
                              isHidden: false, isOnAllSpaces: false)
    var profile = Profile(name: "desk", displayFingerprint: DisplayFingerprint(displays: [mac, imac]), windows: [window])
    profile.desktopNumbering = numbering
    #expect(LayoutSheet.rows(profile)[0][3] == "7")
    profile.desktopNumbering = nil          // a layout recorded before this existed
    #expect(LayoutSheet.rows(profile)[0][3] == "2")
}

@Test func aProfileWithoutNumberingStillLoadsAndOneWithItRoundTrips() throws {
    var profile = Profile(name: "p", displayFingerprint: DisplayFingerprint(displays: []), windows: [])
    let old = try JSONEncoder().encode(profile)
    #expect(try JSONDecoder().decode(Profile.self, from: old).desktopNumbering == nil)
    profile.desktopNumbering = numbering
    let new = try JSONEncoder().encode(profile)
    #expect(try JSONDecoder().decode(Profile.self, from: new).desktopNumbering == numbering)
}

@Test func plannerMessagesUseMissionControlNumbers() {
    let mac = DisplayInfo(uuid: "MAC", widthPx: 3420, heightPx: 2224, originX: 0, originY: 0, scale: 2, isMain: true)
    let imac = DisplayInfo(uuid: "IMAC", widthPx: 1920, heightPx: 1080, originX: 1710, originY: 0, scale: 1, isMain: false)
    let missing = WindowRecord(bundleID: "com.a", appName: "A", title: "T", indexInApp: 0,
                               displayUUID: "IMAC", frameInDisplay: Rect(x: 1, y: 2, width: 3, height: 4),
                               spaceOrdinalOnDisplay: 2, isMinimized: false, isFullScreen: false,
                               isHidden: false, isOnAllSpaces: false)
    let caps = PlannerCapabilities(spacesAvailable: true, desktopNumbering: numbering)
    let plan = RestorePlanner.planPlacement(
        profile: Profile(name: "desk", displayFingerprint: DisplayFingerprint(displays: [mac, imac]), windows: [missing]),
        live: [], capabilities: caps)
    #expect(plan.contains(.notFound(message: "No window found for A (com.a), recorded on desktop 7; left unplaced.")))
}

@Test func verifyShowsMissionControlNumbers() {
    let record = WindowRecord(bundleID: "com.a", appName: "A", title: "T", indexInApp: 0,
                              displayUUID: "IMAC", frameInDisplay: Rect(x: 1, y: 2, width: 3, height: 4),
                              spaceOrdinalOnDisplay: 2, isMinimized: false, isFullScreen: false,
                              isHidden: false, isOnAllSpaces: false)
    let live = LiveWindow(id: 1, bundleID: "com.a", appName: "A", title: "T", indexInApp: 0,
                          displayUUID: "IMAC", frameInDisplay: Rect(x: 1, y: 2, width: 3, height: 4),
                          spaceOrdinalOnDisplay: 1, isMinimized: false, isFullScreen: false,
                          isHidden: false, isOnAllSpaces: false)
    let profile = Profile(name: "desk", displayFingerprint: DisplayFingerprint(displays: []), windows: [record])
    let rows = LayoutDiff.compare(profile: profile, live: [live], tolerance: 2, numbering: numbering)
    #expect(rows[0].verdict == .wrongDesktop)
    #expect(LayoutDiff.render(rows).contains("| 7 -> 6 |"))
}
