import Testing
@testable import PremoveKit

private func rec(_ title: String, desktop: Int = 1) -> WindowRecord {
    WindowRecord(bundleID: "com.google.Chrome", appName: "Google Chrome", title: title, indexInApp: 0,
                 displayUUID: "AAA", frameInDisplay: Rect(x: 0, y: 0, width: 800, height: 600),
                 spaceOrdinalOnDisplay: desktop, isMinimized: false, isFullScreen: false,
                 isHidden: false, isOnAllSpaces: false)
}
private func win(_ id: UInt32, _ title: String) -> LiveWindow {
    LiveWindow(id: id, bundleID: "com.google.Chrome", appName: "Google Chrome", title: title, indexInApp: 0,
               displayUUID: "AAA", frameInDisplay: Rect(x: 0, y: 0, width: 800, height: 600),
               spaceOrdinalOnDisplay: 1, isMinimized: false, isFullScreen: false,
               isHidden: false, isOnAllSpaces: false)
}

@Test func theProfileNameComesFromTheEndOfAChromeTitle() {
    // The forms Chrome's window titles take.
    #expect(ChromeProfiles.name(bundleID: "com.google.Chrome", title: "Inbox - Google Chrome - Alex (Alex_example)") == "Alex (Alex_example)")
    #expect(ChromeProfiles.name(bundleID: "com.google.Chrome", title: "A - B - Google Chrome - side project") == "side project")
    #expect(ChromeProfiles.name(bundleID: "com.google.Chrome", title: "Restore pages?") == nil)
    #expect(ChromeProfiles.name(bundleID: "com.google.Chrome", title: "Docs - Google Chrome") == nil)
    #expect(ChromeProfiles.name(bundleID: "com.apple.Safari", title: "x - Google Chrome - Alex") == nil)
}

@Test func aSchoolWindowIsNeverPlacedWhereThePersonalOneBelongs() {
    // One recorded personal window, one live work window with the SAME page
    // title. Without the profile rule, the exact-title score of 100 pairs them.
    let result = Matcher.match(records: [rec("Docs - Google Chrome - Alex")],
                               live: [win(1, "Docs - Google Chrome - Alex (example.org)")])
    #expect(result.matches.isEmpty)
    #expect(result.unmatchedRecords.count == 1)
    #expect(result.extras.map(\.id) == [1])
}

@Test func eachProfilesWindowGoesToItsOwnRecord() {
    let result = Matcher.match(records: [rec("Mail - Google Chrome - Alex", desktop: 1),
                                         rec("Standup - Google Chrome - Work", desktop: 2)],
                               live: [win(1, "News - Google Chrome - Work"),
                                      win(2, "Weather - Google Chrome - Alex")])
    let pairs = Dictionary(uniqueKeysWithValues: result.matches.map { ($0.window.id, $0.record.spaceOrdinalOnDisplay) })
    #expect(pairs[2] == 1)   // Alex's window -> Alex's record
    #expect(pairs[1] == 2)   // Work's window  -> Work's record
}

@Test func profilesWithNoWindowOpenAreTheOnesToOpen() {
    let missing = ChromeProfiles.missing(
        recorded: [rec("a - Google Chrome - Alex"), rec("b - Google Chrome - Work"), rec("c - Google Chrome - Work")],
        live: [win(1, "x - Google Chrome - Alex")])
    #expect(missing == ["Work"])
}
