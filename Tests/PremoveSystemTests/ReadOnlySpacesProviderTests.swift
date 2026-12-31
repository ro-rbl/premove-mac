import Foundation
import Testing
@testable import PremoveSystem
@testable import PremoveKit

private let userSpaces: [UInt64] = [53, 47, 56, 42, 60]

@Test func aWindowOnOneUserSpaceGetsThatDesktopsOrdinal() {
    #expect(ReadOnlySpacesProvider.desktopOrdinal(forMembership: [53], displaySpaces: userSpaces) == 1)
    #expect(ReadOnlySpacesProvider.desktopOrdinal(forMembership: [47], displaySpaces: userSpaces) == 2)
    #expect(ReadOnlySpacesProvider.desktopOrdinal(forMembership: [60], displaySpaces: userSpaces) == 5)
}

@Test func aWindowOnAFullScreenSpaceHasNoDesktopOrdinal() {
    // Measured: the live windows reported space 481 while the
    // display's user spaces were [53, 47, 56, 42, 60]. A full-screen space is
    // not a desktop, so nil is the correct answer rather than a failed read.
    #expect(ReadOnlySpacesProvider.desktopOrdinal(forMembership: [481], displaySpaces: userSpaces) == nil)
    #expect(ReadOnlySpacesProvider.desktopOrdinal(forMembership: [], displaySpaces: userSpaces) == nil)
}

@Test func aWindowPinnedToEveryDesktopIsNotAssignedOneOfThem() {
    // Taking the first match would invent a specific desktop for a window that
    // is on all of them, and verify would then report it on the wrong desktop
    // forever. Nothing downstream can tell, because isOnAllSpaces is recorded
    // as false unconditionally.
    #expect(ReadOnlySpacesProvider.desktopOrdinal(forMembership: userSpaces, displaySpaces: userSpaces) == nil)
    #expect(ReadOnlySpacesProvider.desktopOrdinal(forMembership: [53, 47], displaySpaces: userSpaces) == nil)
}

@Test func spacesBelongingToAnotherDisplayAreIgnored() {
    // Membership can include spaces from other displays; only this display's
    // count decides, or a window would be given an ordinal from the wrong screen.
    #expect(ReadOnlySpacesProvider.desktopOrdinal(forMembership: [999, 53], displaySpaces: userSpaces) == 1)
    #expect(ReadOnlySpacesProvider.desktopOrdinal(forMembership: [999, 888], displaySpaces: userSpaces) == nil)
}

@Test func movingAWindowBetweenDesktopsIsRefusedRatherThanSilentlyIgnored() {
    let provider = ReadOnlySpacesProvider()
    #expect(provider.isAvailable == false)
    #expect(throws: (any Error).self) {
        try provider.move(windowID: 1, toOrdinal: 2, onDisplay: "AAA")
    }
}

// MARK: - Which windows the desktop on screen could actually show

@Test func aWindowOnTheDesktopShowingCountsAsVisible() {
    #expect(ReadOnlySpacesProvider.isOnAVisibleSpace(membership: [47], visibleSpaces: [47]))
}

@Test func aWindowOnAnotherDesktopDoesNotCountAsVisible() {
    // The whole point: CGWindowList keeps listing these as on screen, and
    // counting them makes Accessibility look like it lost them.
    #expect(!ReadOnlySpacesProvider.isOnAVisibleSpace(membership: [53], visibleSpaces: [47]))
}

@Test func aWindowPinnedToEveryDesktopIsVisibleFromWhicheverOneIsShowing() {
    #expect(ReadOnlySpacesProvider.isOnAVisibleSpace(membership: userSpaces, visibleSpaces: [42]))
}

@Test func aWindowWhoseDesktopCouldNotBeReadIsCountedRatherThanDiscarded() {
    // Fails open on purpose. This narrowing only lowers the expected count in
    // the Accessibility cross-check, so discarding an unreadable window would
    // turn a real shortfall into apparent agreement and lose it silently.
    #expect(ReadOnlySpacesProvider.isOnAVisibleSpace(membership: [], visibleSpaces: [47]))
}

@Test func rearrangingByRecentUseIsOnUnlessTurnedOff() {
    // Absent is the macOS default, which is on.
    #expect(SpacesSettings.rearranges(nil))
    #expect(SpacesSettings.rearranges(true))
    #expect(!SpacesSettings.rearranges(false))
    #expect(!SpacesSettings.rearranges(NSNumber(value: 0)))
}
