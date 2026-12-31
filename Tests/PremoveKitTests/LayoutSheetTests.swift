import Testing
@testable import PremoveKit

private func sheetProfile() -> Profile {
    let d = DisplayInfo(uuid: "AAA", widthPx: 1440, heightPx: 900, originX: 0, originY: 0, scale: 1, isMain: true)
    func w(_ bundle: String, _ app: String, _ title: String, _ desktop: Int?, minimized: Bool = false) -> WindowRecord {
        WindowRecord(bundleID: bundle, appName: app, title: title, indexInApp: 0, displayUUID: "AAA",
                     frameInDisplay: Rect(x: 10, y: 20, width: 800, height: 600), spaceOrdinalOnDisplay: desktop,
                     isMinimized: minimized, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    }
    return Profile(name: "before-update", displayFingerprint: DisplayFingerprint(displays: [d]),
                   windows: [w("com.google.Chrome", "Google Chrome", "Mail, inbox - Google Chrome - Alex (example.org)", 2),
                             w("com.anthropic.claude", "Claude", "Claude", 1, minimized: true)])
}

@Test func theSheetListsEveryWindowByDesktopWithItsFrameAndChromeProfile() {
    let rows = LayoutSheet.rows(sheetProfile())
    #expect(rows.count == 2)
    #expect(rows[0] == ["Claude", "Claude", "", "1", "10", "20", "800", "600", "minimized"])
    #expect(rows[1][1] == "Mail, inbox")
    #expect(rows[1][2] == "Alex (example.org)")
}

@Test func csvQuotesTitlesWithCommas() {
    let csv = LayoutSheet.csv(sheetProfile())
    #expect(csv.hasPrefix("App,Title,Chrome profile,Desktop"))
    #expect(csv.contains("\"Mail, inbox\""))
}

@Test func markdownEscapesPipesInTitles() {
    var p = sheetProfile()
    p.windows[1] = WindowRecord(bundleID: "x", appName: "A", title: "a | b", indexInApp: 0, displayUUID: "AAA",
                                frameInDisplay: Rect(x: 0, y: 0, width: 1, height: 1), spaceOrdinalOnDisplay: 1,
                                isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
    #expect(LayoutSheet.markdown(p).contains("a \\| b"))
}
