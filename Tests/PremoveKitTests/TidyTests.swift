import Testing
@testable import PremoveKit

// Tidy: back to the home desktop and screen, keeping
// each window's current size and position.

private func win(_ id: UInt32, display: String, frame: Rect) -> LiveWindow {
    LiveWindow(id: id, bundleID: "a", appName: "A", title: "t", indexInApp: 0, displayUUID: display,
               frameInDisplay: frame, spaceOrdinalOnDisplay: 1,
               isMinimized: false, isFullScreen: false, isHidden: false, isOnAllSpaces: false)
}

private let mac = DisplayInfo(uuid: "MAC", widthPx: 3420, heightPx: 2224, originX: 0, originY: 0, scale: 2, isMain: false)
private let imac = DisplayInfo(uuid: "IMAC", widthPx: 3840, heightPx: 2160, originX: 0, originY: 0, scale: 2, isMain: true)

@Test func tidyKeepsSizeAndPositionOnTheSameScreen() {
    let live = [win(1, display: "MAC", frame: Rect(x: 100, y: 100, width: 600, height: 400))]
    let out = Tidy.actions([.moveToSpace(windowID: 1, displayUUID: "MAC", ordinal: 3),
                            .setFrame(windowID: 1, displayUUID: "MAC", frameInDisplay: Rect(x: 5, y: 5, width: 9, height: 9))],
                           live: live, displays: [mac, imac])
    // The drag leaves a window a few points off, so its own frame is
    // written back after the move.
    #expect(out == [.moveToSpace(windowID: 1, displayUUID: "MAC", ordinal: 3),
                    .setFrame(windowID: 1, displayUUID: "MAC", frameInDisplay: Rect(x: 100, y: 100, width: 600, height: 400))])
}

@Test func tidyWritesNoFrameForAWindowThatDoesNotMove() {
    let live = [win(1, display: "MAC", frame: Rect(x: 100, y: 100, width: 600, height: 400))]
    #expect(Tidy.actions([.setFrame(windowID: 1, displayUUID: "MAC", frameInDisplay: Rect(x: 5, y: 5, width: 9, height: 9))],
                         live: live, displays: [mac]).isEmpty)
}

@Test func tidyMovesAcrossScreensKeepingSize() {
    let live = [win(1, display: "IMAC", frame: Rect(x: 100, y: 100, width: 600, height: 400))]
    let out = Tidy.actions([.setFrame(windowID: 1, displayUUID: "MAC", frameInDisplay: Rect(x: 5, y: 5, width: 9, height: 9))],
                           live: live, displays: [mac, imac])
    #expect(out == [.setFrame(windowID: 1, displayUUID: "MAC", frameInDisplay: Rect(x: 100, y: 100, width: 600, height: 400))])
}

@Test func tidyNeverLeavesAWindowOffTheSmallerScreen() {
    // The MacBook is 1710x1112 points. At (1500,800) a 600x400 window would
    // hang off it: the recorded position is used instead.
    let f = Tidy.frame(live: Rect(x: 1500, y: 800, width: 600, height: 400),
                       recorded: Rect(x: 50, y: 60, width: 9, height: 9),
                       targetSize: (width: 1710, height: 1112))
    #expect(f == Rect(x: 50, y: 60, width: 600, height: 400))
    // A recorded position that would also hang off is pulled back on.
    let g = Tidy.frame(live: Rect(x: 1500, y: 800, width: 600, height: 400),
                       recorded: Rect(x: 1600, y: 1000, width: 9, height: 9),
                       targetSize: (width: 1710, height: 1112))
    #expect(g.x + g.width <= 1710 && g.y + g.height <= 1112 && g.x >= 0 && g.y >= 0)
}

@Test func tidyDoesNotTouchFullScreenMinimizedOrHidden() {
    let live = [win(1, display: "MAC", frame: Rect(x: 0, y: 0, width: 600, height: 400))]
    let out = Tidy.actions([.exitFullScreen(windowID: 1), .enterFullScreen(windowID: 1), .unminimize(windowID: 1),
                            .unhideApp(bundleID: "a"), .limitation(message: "x")],
                           live: live, displays: [mac])
    #expect(out == [.limitation(message: "x")])
}

// A minimized, hidden or full-screen window is not dragged
// or framed either, not only left minimized/hidden/full screen.
@Test func tidyDoesNotMoveMinimizedHiddenOrFullScreenWindows() {
    var minimized = win(1, display: "MAC", frame: Rect(x: 0, y: 0, width: 600, height: 400)); minimized.isMinimized = true
    var hidden = win(2, display: "MAC", frame: Rect(x: 0, y: 0, width: 600, height: 400)); hidden.isHidden = true
    var full = win(3, display: "IMAC", frame: Rect(x: 0, y: 0, width: 1920, height: 1080)); full.isFullScreen = true
    let out = Tidy.actions([.moveToSpace(windowID: 1, displayUUID: "MAC", ordinal: 3),
                            .moveToSpace(windowID: 2, displayUUID: "MAC", ordinal: 3),
                            .setFrame(windowID: 3, displayUUID: "MAC", frameInDisplay: Rect(x: 5, y: 5, width: 9, height: 9))],
                           live: [minimized, hidden, full], displays: [mac, imac])
    #expect(out.isEmpty)
}
