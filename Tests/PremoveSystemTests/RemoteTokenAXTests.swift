import Testing
import Foundation
@testable import PremoveSystem
import PremoveKit

@Test func theTokenIsPidZeroCocoAndTheElementIdLittleEndian() {
    let token = RemoteTokenAX.token(pid: 0x01020304, element: 0x0A0B0C0D0E0F1011)
    #expect(token.count == 20)
    #expect(Array(token) == [0x04, 0x03, 0x02, 0x01,  0, 0, 0, 0,  0x6f, 0x63, 0x6f, 0x63,
                             0x11, 0x10, 0x0F, 0x0E, 0x0D, 0x0C, 0x0B, 0x0A])
}

private func row(_ id: UInt32, pid: Int32 = 7, w: Double = 800, h: Double = 600, spaces: [UInt64] = [20],
                 layer: Int = 0, regular: Bool = true, hidden: Bool = false, onscreen: Bool = false) -> QuickSnapshot.Row {
    QuickSnapshot.Row(id: id, pid: pid, bundleID: "com.a", appName: "A", appIsRegular: regular, appIsHidden: hidden,
                      title: "t", frame: Rect(x: 0, y: 0, width: w, height: h), alpha: 1,
                      isOnscreen: onscreen, spaces: spaces, layer: layer)
}

@Test func theWindowsToReadAreTheWindowListsOwnSelectionOnOtherDesktops() {
    let rows = [
        row(1),                              // another desktop: read
        row(2, w: 300, h: 25),               // a Fusion strip (measured): not, as the window list
        row(3, spaces: [10], onscreen: true), // on the desktop showing: Accessibility reads it there
        row(4, w: 1, h: 1),                  // Chrome's 1x1 helpers (measured): not
        row(5, layer: 3),                    // not a layer-0 window: not
        row(6, regular: false),              // not a regular app: not
        row(7, hidden: true),                // hidden app: a walk sees none of its windows
        row(8, spaces: [20, 30]),            // on two desktops: not
        row(9, spaces: []),                  // on no desktop: a helper
        row(10, pid: 9, spaces: [30]),       // another app: its own set
    ]
    let wanted = RemoteTokenAX.wanted(rows, userSpaces: [10, 20, 30], visibleSpaces: [10])
    #expect(wanted == [7: [1], 9: [10]])
    // Exactly what the window list would bring from those desktops.
    let listed = QuickSnapshot.onDesktopsNotShowing(rows, userSpaces: [10, 20, 30], visibleSpaces: [10])
    #expect(Set(wanted.values.joined()) == Set(listed.map(\.id)))
}

@Test func onlyACompleteSweepSaysAccessibilityDoesNotShowAWindow() {
    let complete = RemoteTokenAX.Sweep(found: [:], complete: true)
    #expect(RemoteTokenAX.notShownToAccessibility(wanted: [1, 2], sweep: complete) == [1, 2])
    let cutShort = RemoteTokenAX.Sweep(found: [:], complete: false)
    #expect(RemoteTokenAX.notShownToAccessibility(wanted: [1, 2], sweep: cutShort).isEmpty,
            "a deadline or an app that never answered says nothing")
}
