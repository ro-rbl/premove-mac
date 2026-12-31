import Testing
import Foundation
@testable import PremoveKit

@Test func fingerprintIsStableRegardlessOfDisplayOrder() {
    let a = DisplayInfo(uuid: "AAA", widthPx: 3456, heightPx: 2234, originX: 0, originY: 0, scale: 2, isMain: true)
    let b = DisplayInfo(uuid: "BBB", widthPx: 2560, heightPx: 1440, originX: 3456, originY: 0, scale: 1, isMain: false)
    #expect(DisplayFingerprint(displays: [a, b]).id == DisplayFingerprint(displays: [b, a]).id)
}

@Test func fingerprintChangesWhenADisplayIsRemoved() {
    let a = DisplayInfo(uuid: "AAA", widthPx: 3456, heightPx: 2234, originX: 0, originY: 0, scale: 2, isMain: true)
    let b = DisplayInfo(uuid: "BBB", widthPx: 2560, heightPx: 1440, originX: 3456, originY: 0, scale: 1, isMain: false)
    #expect(DisplayFingerprint(displays: [a, b]).id != DisplayFingerprint(displays: [a]).id)
}

@Test func profileRoundTripsThroughJSON() throws {
    let record = WindowRecord(bundleID: "com.apple.Safari", appName: "Safari", title: "Apple",
                              indexInApp: 0, displayUUID: "AAA",
                              frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600),
                              spaceOrdinalOnDisplay: 2, isMinimized: false, isFullScreen: false,
                              isHidden: false, isOnAllSpaces: false)
    let profile = Profile(name: "Work",
                          displayFingerprint: DisplayFingerprint(displays: []),
                          windows: [record])
    let data = try JSONEncoder().encode(profile)
    let decoded = try JSONDecoder().decode(Profile.self, from: data)
    #expect(decoded.windows == profile.windows)
    #expect(decoded.schemaVersion == 1)
}

// MARK: - Decoding

@Test func fingerprintDecodedWithUnsortedDisplaysStillMatches() throws {
    // The sort that makes `id` order-independent lives in init(displays:),
    // which synthesized Decodable conformance bypasses entirely. A profile
    // whose JSON happens to list displays in a different order must still
    // fingerprint identically, or `premove` reports "no matching profile"
    // for a display set that is in fact identical.
    let json = """
    {"displays":[
      {"uuid":"BBB","widthPx":2560,"heightPx":1440,"originX":3456,"originY":0,"scale":1,"isMain":false},
      {"uuid":"AAA","widthPx":3456,"heightPx":2234,"originX":0,"originY":0,"scale":2,"isMain":true}
    ]}
    """
    let decoded = try JSONDecoder().decode(DisplayFingerprint.self, from: Data(json.utf8))

    let a = DisplayInfo(uuid: "AAA", widthPx: 3456, heightPx: 2234, originX: 0, originY: 0, scale: 2, isMain: true)
    let b = DisplayInfo(uuid: "BBB", widthPx: 2560, heightPx: 1440, originX: 3456, originY: 0, scale: 1, isMain: false)
    #expect(decoded.id == DisplayFingerprint(displays: [a, b]).id)
}

@Test func profileRejectsAnUnknownSchemaVersion() {
    // A profile written by a future version must not decode as if it were
    // this version. Overlapping keys would otherwise produce a Profile that
    // reports schemaVersion 2 while every field is read under v1 rules -- a
    // corrupted read presented as a clean success.
    let json = """
    {"schemaVersion":2,"id":"00000000-0000-0000-0000-000000000000","name":"Work",
     "createdAt":0,"updatedAt":0,"displayFingerprint":{"displays":[]},"windows":[]}
    """
    #expect(throws: (any Error).self) {
        try JSONDecoder().decode(Profile.self, from: Data(json.utf8))
    }
}

@Test func profileRoundTripsEveryField() throws {
    let a = DisplayInfo(uuid: "AAA", widthPx: 3456, heightPx: 2234, originX: 0, originY: 0, scale: 2, isMain: true)
    let b = DisplayInfo(uuid: "BBB", widthPx: 2560, heightPx: 1440, originX: 3456, originY: 0, scale: 1, isMain: false)
    let record = WindowRecord(bundleID: "com.apple.Safari", appName: "Safari", title: "Apple",
                              indexInApp: 0, displayUUID: "AAA",
                              frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600),
                              spaceOrdinalOnDisplay: 2, isMinimized: false, isFullScreen: false,
                              isHidden: false, isOnAllSpaces: true)
    // Displays deliberately passed out of sorted order.
    let profile = Profile(name: "Work",
                          displayFingerprint: DisplayFingerprint(displays: [b, a]),
                          windows: [record])
    let data = try JSONEncoder().encode(profile)
    let decoded = try JSONDecoder().decode(Profile.self, from: data)
    // Whole-struct equality: id, createdAt, updatedAt and fingerprint included.
    #expect(decoded == profile)
    #expect(decoded.displayFingerprint.id == profile.displayFingerprint.id)
}

@Test func liveWindowCarriesAllSpacesStateIntoTheRecord() {
    let window = LiveWindow(id: 1, bundleID: "com.apple.Stickies", appName: "Stickies",
                            title: "Note", indexInApp: 0, displayUUID: "AAA",
                            frameInDisplay: Rect(x: 0, y: 0, width: 100, height: 100),
                            spaceOrdinalOnDisplay: 1, isMinimized: false,
                            isFullScreen: false, isHidden: false, isOnAllSpaces: true)
    // Hardcoding false here would silently misrecord every window the user
    // has pinned to all desktops.
    #expect(window.asRecord().isOnAllSpaces == true)
}

// MARK: - Minimized state the window list could not see

@Test func aWindowListWindowCarriesItsUnknownMinimizedStateIntoTheRecord() {
    var window = LiveWindow(id: 1, bundleID: "com.a", appName: "A", title: "T", indexInApp: 0,
                            displayUUID: "AAA", frameInDisplay: Rect(x: 0, y: 0, width: 100, height: 100),
                            spaceOrdinalOnDisplay: 3, isMinimized: false,
                            isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    #expect(window.asRecord().minimizedUnknown == nil, "an Accessibility reading knows")
    window.minimizedUnknown = true
    #expect(window.asRecord().minimizedUnknown == true)
}

@Test func aRecordSavedBeforeMinimizedUnknownExistedStillLoads() throws {
    let json = """
    {"bundleID":"com.a","appName":"A","title":"T","indexInApp":0,"displayUUID":"AAA",
     "frameInDisplay":{"x":0,"y":0,"width":100,"height":100},"spaceOrdinalOnDisplay":1,
     "isMinimized":false,"isFullScreen":false,"isHidden":false,"isOnAllSpaces":false}
    """
    let record = try JSONDecoder().decode(WindowRecord.self, from: Data(json.utf8))
    #expect(record.minimizedUnknown == nil)
    var flagged = record
    flagged.minimizedUnknown = true
    let back = try JSONDecoder().decode(WindowRecord.self, from: try JSONEncoder().encode(flagged))
    #expect(back.minimizedUnknown == true)
}
