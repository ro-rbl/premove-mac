import Testing
@testable import PremoveKit

// What Edit Layouts ▸ Restore Only offers.

private func record(_ app: String, _ bundle: String, desktop: Int?, display: String = "MAC") -> WindowRecord {
    WindowRecord(bundleID: bundle, appName: app, title: "t", indexInApp: 0, displayUUID: display,
                 frameInDisplay: Rect(x: 0, y: 0, width: 300, height: 200), spaceOrdinalOnDisplay: desktop,
                 isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
}

private func parts(_ windows: [WindowRecord], numbering: DesktopNumbering? = nil,
                   names: [String: String] = [:]) -> LayoutParts {
    LayoutParts(profile: Profile(name: "p", displayFingerprint: DisplayFingerprint(displays: []), windows: windows),
                numbering: numbering, screenNames: names)
}

@Test func appsAreListedOnceInAlphabeticalOrderWhateverTheirCase() {
    let p = parts([record("Xcode", "x", desktop: 1), record("cmux", "c", desktop: 1),
                   record("Finder", "f", desktop: 1), record("Finder", "f", desktop: 2)])
    #expect(p.apps.map(\.title) == ["cmux", "Finder", "Xcode"])
    #expect(p.apps[1].selection == RestoreSelection(apps: ["f"], desktop: nil, display: nil))
}

@Test func anAppNameSharedByTwoAppsPicksBoth() {
    // As `premove restore --app Name` does: one row, every app of that name.
    let p = parts([record("Code", "stable", desktop: 1), record("Code", "insiders", desktop: 1)])
    #expect(p.apps.map(\.title) == ["Code"])
    #expect(p.apps.first?.selection.apps == ["stable", "insiders"])
}

@Test func desktopsUseMissionControlsNumbersInOrder() {
    let numbering = DesktopNumbering(displays: [.init(uuid: "MAC", desktops: 5), .init(uuid: "IMAC", desktops: 2)])
    let p = parts([record("A", "a", desktop: 2, display: "IMAC"), record("B", "b", desktop: 3),
                   record("C", "c", desktop: 3), record("D", "d", desktop: nil)], numbering: numbering)
    #expect(p.desktops.map(\.title) == ["Desktop 3", "Desktop 7"])
    #expect(p.desktops.last?.selection == RestoreSelection(apps: nil, desktop: 7, display: nil))
}

@Test func twoScreensOfOneNameStayTwoChoices() {
    let p = parts([record("A", "a", desktop: 1, display: "BBBBBBBB-2"), record("B", "b", desktop: 1, display: "AAAAAAAA-1")],
                  names: ["AAAAAAAA-1": "LG", "BBBBBBBB-2": "LG"])
    #expect(p.screens.map(\.title) == ["LG (AAAAAAAA)", "LG (BBBBBBBB)"])
    #expect(p.screens.map(\.selection.display) == ["AAAAAAAA-1", "BBBBBBBB-2"])
}
