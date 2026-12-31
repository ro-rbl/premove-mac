import Testing
@testable import PremoveSystem
import PremoveKit

private func row(_ id: UInt32, app: String = "Finder", bundle: String = "com.apple.finder",
                 w: Double = 920, h: Double = 492, onscreen: Bool = true, spaces: [UInt64] = [10],
                 layer: Int = 0, regular: Bool = true, hidden: Bool = false, title: String = "Docs") -> QuickSnapshot.Row {
    QuickSnapshot.Row(id: id, pid: 1, bundleID: bundle, appName: app, appIsRegular: regular, appIsHidden: hidden,
                      title: title, frame: Rect(x: 100, y: 100, width: w, height: h), alpha: 1,
                      isOnscreen: onscreen, spaces: spaces, layer: layer)
}

@Test func theFilterKeepsRealWindowsAndDropsTheKindsMeasuredAsJunk() {
    let rows = [
        row(1),                                                   // a Finder window AX missed: kept
        row(2, w: 500, h: 500, onscreen: false, spaces: []),      // off-screen helper, no desktop
        row(3, w: 64, h: 64, layer: 3),                           // cmux widget
        row(4, w: 120, h: 72, spaces: [10, 20, 30], layer: 1000), // Wispr Flow pill on every desktop
        row(5, w: 1018, h: 218, onscreen: false),                 // untitled off-screen Chrome bubble
        row(6, hidden: true),                                     // hidden app
        row(7, regular: false),                                   // not a regular app
        row(8, spaces: [10, 20]),                                 // on two desktops
    ]
    #expect(QuickSnapshot.select(rows, userSpaces: [10, 20, 30], visibleSpaces: [10]).map(\.id) == [1])
}

// Measured: the window list marks a window "on screen" only on the desktop being
// shown. Requiring it would keep 4 of 36 real windows. (Right after a desktop
// walk every visited desktop's windows are still marked on screen.)
@Test func windowsOnDesktopsNotShowingAreKept() {
    let rows = [row(1, onscreen: true, spaces: [10]), row(2, onscreen: false, spaces: [20]),
                row(3, onscreen: false, spaces: [30])]
    #expect(QuickSnapshot.select(rows, userSpaces: [10, 20, 30], visibleSpaces: [10]).map(\.id) == [1, 2, 3])
}

@Test func anOffScreenWindowOnTheDesktopShowingIsMinimizedAndLeftOut() {
    #expect(QuickSnapshot.select([row(1, onscreen: false, spaces: [10])], userSpaces: [10, 20],
                                 visibleSpaces: [10]).isEmpty)
}

@Test func untitledChromeWindowsOffScreenAreBubblesNotWindows() {
    // Chrome's real windows always carry a title; its bubbles do not.
    let bubble = row(2, app: "Google Chrome", bundle: "com.google.Chrome", w: 1404, h: 498,
                     onscreen: false, spaces: [20], title: "")
    let titled = row(1, title: "Docs")
    #expect(QuickSnapshot.select([titled, bubble], userSpaces: [10, 20], visibleSpaces: [10]).map(\.id) == [1])
    // Without Screen Recording no title is readable: keep it rather than lose every Chrome window.
    var untitled = titled; untitled.title = ""
    #expect(QuickSnapshot.select([untitled, bubble], userSpaces: [10, 20], visibleSpaces: [10]).map(\.id) == [1, 2])
}

@Test func snapshotWindowsComeOutLikeAScansWithDesktopNumbers() {
    let display = DisplayInfo(uuid: "AAA", widthPx: 1710, heightPx: 1112, originX: 0, originY: 0, scale: 1, isMain: true)
    let windows = QuickSnapshot.liveWindows([row(1, spaces: [20]), row(2, spaces: [10])], displays: [display],
                                            spaceMap: ["AAA": [10, 20]])
    #expect(windows.map(\.spaceOrdinalOnDisplay) == [2, 1])
    #expect(windows.map(\.indexInApp) == [0, 1])
    #expect(windows[0].frameInDisplay == Rect(x: 100, y: 100, width: 920, height: 492))
}

@Test func rememberedTitlesFillOnlyTheBlankOnes() {
    // Without Screen Recording the window list gives no titles;
    // titles read earlier over Accessibility fill them in by window id.
    let display = DisplayInfo(uuid: "AAA", widthPx: 1710, heightPx: 1112, originX: 0, originY: 0, scale: 1, isMain: true)
    let windows = QuickSnapshot.liveWindows([row(1, title: ""), row(2, title: "Fresh"), row(3, title: "")],
                                            displays: [display], spaceMap: ["AAA": [10]])
    let filled = TitleCache.fill(windows, from: [1: "Inbox - Google Chrome - Work", 2: "Stale", 99: "gone"])
    #expect(filled.map(\.title) == ["Inbox - Google Chrome - Work", "Fresh", ""])
}

@Test func anAutomaticSaveCarriesFinderFoldersButAnAXFileWins() {
    // Without folders, every Finder window would come back on Recents.
    let display = DisplayInfo(uuid: "AAA", widthPx: 1710, heightPx: 1112, originX: 0, originY: 0, scale: 1, isMain: true)
    let windows = QuickSnapshot.liveWindows([row(1, title: "output"), row(2, title: "x")],
                                            displays: [display], spaceMap: ["AAA": [10]])
    let cache = TitleCache()
    cache.absorbFinderFolders([1: "file:///Users/me/output/", 2: "file:///finder/"])
    var filled = cache.fill(windows)
    #expect(filled.map(\.documentURL) == ["file:///Users/me/output/", "file:///finder/"])
    // An AX file already known for a window is not replaced.
    let ax = TitleCache()
    ax.absorbFinderFolders([2: "file:///ax/"])
    ax.absorbFinderFolders([2: "file:///finder/"])
    filled = ax.fill(windows)
    #expect(filled[1].documentURL == "file:///ax/")
}

// MARK: - Other desktops for a restore's first look

@Test func onlyWindowsOnDesktopsNotShowingComeFromTheWindowList() {
    let rows = [row(1, onscreen: true, spaces: [10]),            // on screen: Accessibility reads it
                row(2, onscreen: false, spaces: [20]),           // another desktop: kept
                row(3, onscreen: false, spaces: [10]),           // minimized here: Accessibility reads it
                row(4, w: 64, h: 64, onscreen: false, spaces: [30])]  // the usual filter still applies
    #expect(QuickSnapshot.onDesktopsNotShowing(rows, userSpaces: [10, 20, 30], visibleSpaces: [10]).map(\.id) == [2])
}

@Test func theLooseCheckCountsEveryWindowOfTheAppOnADesktopNotShowing() {
    // Gate before opening windows: anything the window server has for the
    // app on another desktop, whatever its size, counts.
    let rows = [row(1, w: 64, h: 64, spaces: [20]),             // tiny, another desktop: counted
                row(2, spaces: [10]),                            // on the desktop showing: not
                row(3, spaces: [20], layer: 3),                  // not a layer-0 window: not
                row(4, bundle: "com.other", spaces: [20]),       // another app: not
                row(5, spaces: [])]                              // on no desktop: not
    #expect(QuickSnapshot.anyWindowOnDesktopsNotShowing(rows, of: ["com.apple.finder"],
                                                        userSpaces: [10, 20], visibleSpaces: [10]) == [1])
}
