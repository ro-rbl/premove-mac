import Testing
@testable import PremoveKit

private let frame = Rect(x: 0, y: 0, width: 400, height: 300)

@Test func everyActionOnAWindowNeedsItsHandle() {
    let readFromWindowList: Set<UInt32> = [1, 2, 3, 4, 5]
    let actions: [RestoreAction] = [
        .setFrame(windowID: 1, displayUUID: "AAA", frameInDisplay: frame),
        .unminimize(windowID: 2),
        .exitFullScreen(windowID: 3),
        .enterFullScreen(windowID: 4),
        .moveToSpace(windowID: 5, displayUUID: "AAA", ordinal: 2),
    ]
    for action in actions {
        #expect(!SkippedWalk.windowsNeedingAHandle([action], readFromWindowListOnly: readFromWindowList).isEmpty,
                "\(action) acts on a window it cannot reach")
    }
    #expect(SkippedWalk.windowsNeedingAHandle(actions, readFromWindowListOnly: readFromWindowList) == [1, 2, 3, 4, 5])
}

@Test func actionsOnWindowsReadOnScreenOrOnAppsNeedNoWalk() {
    let actions: [RestoreAction] = [
        .setFrame(windowID: 9, displayUUID: "AAA", frameInDisplay: frame),   // read over Accessibility
        .moveToSpace(windowID: 9, displayUUID: "AAA", ordinal: 3),
        .hideApp(bundleID: "com.a"), .unhideApp(bundleID: "com.b"),
        .createDesktop(displayUUID: "AAA"), .note(message: "n"),
        .wrongDesktop(message: "w", windowID: 1), .missingDesktop(message: "m", windowID: 1),
        .cannotGrab(message: "c", windowIDs: [1]), .notFound(message: "f"), .limitation(message: "l"),
        .launch(bundleID: "com.c"), .awaitWindows(bundleID: "com.c", timeout: 15),
    ]
    #expect(SkippedWalk.windowsNeedingAHandle(actions, readFromWindowListOnly: [1, 2]).isEmpty)
}

@Test func aWindowActedOnTwiceIsNamedOnce() {
    let actions: [RestoreAction] = [
        .moveToSpace(windowID: 7, displayUUID: "AAA", ordinal: 2),
        .setFrame(windowID: 7, displayUUID: "AAA", frameInDisplay: frame),
    ]
    #expect(SkippedWalk.windowsNeedingAHandle(actions, readFromWindowListOnly: [7]) == [7])
}

// MARK: - Titles the layout does not know (measured)

private func listed(_ bundle: String, _ title: String) -> LiveWindow {
    LiveWindow(id: 1, bundleID: bundle, appName: bundle, title: title, indexInApp: 0, displayUUID: "AAA",
               frameInDisplay: frame, spaceOrdinalOnDisplay: 3, isMinimized: false, isFullScreen: false,
               isHidden: false, isOnAllSpaces: false)
}

private func recorded(_ bundle: String, _ title: String) -> WindowRecord {
    WindowRecord(bundleID: bundle, appName: bundle, title: title, indexInApp: 0, displayUUID: "AAA",
                 frameInDisplay: frame, spaceOrdinalOnDisplay: 3, isMinimized: false, isFullScreen: false,
                 isHidden: false, isOnAllSpaces: false)
}

@Test func aChromeWindowListTitleWithoutItsProfileIsNotOneTheLayoutKnows() {
    // The window list says "Sketches"; Accessibility recorded
    // "Sketches - Google Chrome - Alex (Alex_example)". Without the tail the
    // profile is unknown and the matcher cannot pair it by title.
    let layout = [recorded("com.google.Chrome", "Sketches - Google Chrome - Alex (Alex_example)")]
    #expect(SkippedWalk.titlesTheLayoutDoesNotKnow([listed("com.google.Chrome", "Sketches")], layout: layout).count == 1)
}

@Test func aTitleTheLayoutRecordedIsKnown() {
    let layout = [recorded("com.apple.Terminal", "me — zsh"), recorded("com.apple.Notes", "")]
    #expect(SkippedWalk.titlesTheLayoutDoesNotKnow([listed("com.apple.Terminal", "me — zsh"),
                                                    listed("com.apple.Notes", "")], layout: layout).isEmpty)
}

@Test func onlyAppsInTheLayoutAreAsked() {
    // Not in the layout: a stray or a leftover, decided by app, not title.
    let layout = [recorded("com.apple.Terminal", "me — zsh")]
    #expect(SkippedWalk.titlesTheLayoutDoesNotKnow([listed("com.other", "anything")], layout: layout).isEmpty)
    #expect(SkippedWalk.titlesTheLayoutDoesNotKnow([listed("com.apple.Terminal", "")], layout: layout).count == 1,
            "an empty title the layout did not record is not known either")
}
