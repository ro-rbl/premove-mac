import Testing
import Foundation
@testable import PremoveKit

private let macbook = DisplayInfo(uuid: "11111111-MAC", widthPx: 3420, heightPx: 2224,
                                  originX: 0, originY: 0, scale: 2, isMain: true)
private let imac = DisplayInfo(uuid: "22222222-IMAC", widthPx: 1920, heightPx: 1080,
                               originX: 1710, originY: 0, scale: 1, isMain: false)
private let alone = DisplayFingerprint(displays: [macbook])
private let docked = DisplayFingerprint(displays: [macbook, imac])
private let names = ["11111111-MAC": "Built-in Retina Display", "22222222-IMAC": "iMac (AirPlay)"]

private func layout(_ name: String, _ fingerprint: DisplayFingerprint, daysAgo: Double = 0) -> LayoutCandidate {
    LayoutCandidate(name: name, fingerprint: fingerprint,
                    updatedAt: Date(timeIntervalSince1970: 1_800_000_000 - daysAgo * 86_400))
}

@Test func connectNamesTheNewDisplayAndOffersItsLayout() {
    let offer = ScreenChangeOffer.make(previous: alone, now: docked, names: names,
                                       layouts: [layout("laptop", alone), layout("desk", docked)])
    #expect(offer?.headline == "iMac (AirPlay) connected")
    #expect(offer?.layouts == ["desk"])
    #expect(offer?.question(selected: "desk") == "Restore “desk”?")
}

@Test func disconnectNamesTheDisplayThatLeft() {
    // Its name comes from the set as it was: the display is gone now.
    let offer = ScreenChangeOffer.make(previous: docked, now: alone, names: names,
                                       layouts: [layout("laptop", alone), layout("desk", docked)])
    #expect(offer?.headline == "iMac (AirPlay) disconnected")
    #expect(offer?.layouts == ["laptop"])
}

@Test func noOfferWithoutAMatchingLayout() {
    #expect(ScreenChangeOffer.make(previous: alone, now: docked, names: names,
                                   layouts: [layout("laptop", alone)]) == nil)
}

@Test func noOfferWhenOnlyTheArrangementChanged() {
    // The iMac dragged to the other side: same screens, nothing to restore.
    var moved = imac
    moved.originX = -1920
    #expect(ScreenChangeOffer.make(previous: docked, now: DisplayFingerprint(displays: [macbook, moved]),
                                   names: names, layouts: [layout("desk", docked)]) == nil)
}

@Test func automaticSavesAreNeverOffered() {
    let auto = AutoSave.allNames.map { layout($0, docked) }
    #expect(ScreenChangeOffer.make(previous: alone, now: docked, names: names, layouts: auto) == nil)
}

@Test func newestMatchingLayoutComesFirst() {
    let offer = ScreenChangeOffer.make(previous: alone, now: docked, names: names,
                                       layouts: [layout("old", docked, daysAgo: 9),
                                                 layout("new", docked, daysAgo: 1),
                                                 layout("mid", docked, daysAgo: 4)])
    #expect(offer?.layouts == ["new", "mid", "old"])
}

@Test func anUnnamedDisplayIsCalledByItsUUID() {
    let offer = ScreenChangeOffer.make(previous: alone, now: docked, names: [:],
                                       layouts: [layout("desk", docked)])
    #expect(offer?.headline == "Display 22222222 connected")
}

@Test func aSwapNamesNeitherSide() {
    let tv = DisplayInfo(uuid: "TV", widthPx: 3840, heightPx: 2160, originX: 1710, originY: 0, scale: 2, isMain: false)
    let withTV = DisplayFingerprint(displays: [macbook, tv])
    let offer = ScreenChangeOffer.make(previous: docked, now: withTV, names: names,
                                       layouts: [layout("tv", withTV)])
    #expect(offer?.headline == "Screens changed")
}

@Test func theShortcutsAreControlOptionYAndN() {
    #expect(ScreenChangeOffer.yes.displayString == "⌃⌥Y")
    #expect(ScreenChangeOffer.no.displayString == "⌃⌥N")
    #expect(ScreenChangeOffer.shortcutsLine == "⌃⌥Y Restore  ·  ⌃⌥N Not now")
}

// MARK: - Hotkeys while the popup shows

@Test func offerChordsAreRoutedApartFromLayoutHotkeys() {
    let mine = Hotkey(keyCode: 2, modifiers: [.control, .command])
    let shown = ScreenChangeOffer.hotkeyAssignments(layouts: ["desk": mine], offerShowing: true)
    #expect(shown["desk"] == mine)
    #expect(shown[ScreenChangeOffer.yesKey] == ScreenChangeOffer.yes)
    #expect(shown[ScreenChangeOffer.noKey] == ScreenChangeOffer.no)
    #expect(ScreenChangeOffer.hotkeyAssignments(layouts: ["desk": mine], offerShowing: false) == ["desk": mine])
    // A saved layout can never be called the reserved key: names are file slugs.
    #expect(ScreenChangeOffer.yesKey.contains("\u{0}"))
}

@Test func aLayoutWhoseShortcutIsTheOfferChordLosesItOnlyWhileThePopupShows() {
    // The offer is short-lived; the layout gets its chord back when it closes.
    let shown = ScreenChangeOffer.hotkeyAssignments(layouts: ["desk": ScreenChangeOffer.yes], offerShowing: true)
    #expect(shown["desk"] == nil)
    #expect(shown[ScreenChangeOffer.yesKey] == ScreenChangeOffer.yes)
}

// MARK: - Popup shortcuts the user can change

private let ctrlOptR = Hotkey(keyCode: 15, modifiers: [.control, .option])   // ⌃⌥R
private let ctrlOptX = Hotkey(keyCode: 7, modifiers: [.control, .option])    // ⌃⌥X

@Test func changedPopupShortcutsAreTheOnesRegisteredAndShown() {
    let mine = OfferShortcuts(yes: ctrlOptR, no: ctrlOptX)
    let shown = ScreenChangeOffer.hotkeyAssignments(layouts: [:], offerShowing: true, shortcuts: mine)
    #expect(shown[ScreenChangeOffer.yesKey] == ctrlOptR)
    #expect(shown[ScreenChangeOffer.noKey] == ctrlOptX)
    #expect(mine.line == "⌃⌥R Restore  ·  ⌃⌥X Not now")
    #expect(OfferShortcuts.standard.line == ScreenChangeOffer.shortcutsLine)
}

@Test func aShortcutAnotherAppOwnsIsNamedInThePopup() {
    let s = OfferShortcuts.standard
    #expect(s.conflictLine(refused: [ScreenChangeOffer.yesKey]) == "⌃⌥Y is used by another app")
    #expect(s.conflictLine(refused: [ScreenChangeOffer.yesKey, ScreenChangeOffer.noKey])
            == "⌃⌥Y and ⌃⌥N are used by another app")
    #expect(s.conflictLine(refused: ["desk"]) == nil)
    #expect(s.conflictLine(refused: []) == nil)
}

@Test func aNewPairOfShortcutsIsChecked() {
    let bare = Hotkey(keyCode: 16, modifiers: [])
    let layoutKey = Hotkey(keyCode: 2, modifiers: [.control, .command])
    #expect(OfferShortcuts(yes: ctrlOptR, no: ctrlOptX).problem(layoutHotkeys: ["desk": layoutKey]) == nil)
    #expect(OfferShortcuts(yes: ctrlOptR, no: ctrlOptR).problem(layoutHotkeys: [:])
            == "Restore and Not Now need different shortcuts.")
    #expect(OfferShortcuts(yes: bare, no: ctrlOptX).problem(layoutHotkeys: [:])
            == "Y has no ⌃, ⌥ or ⌘, so it would take that key from every app.")
    #expect(OfferShortcuts(yes: layoutKey, no: ctrlOptX).problem(layoutHotkeys: ["desk": layoutKey])
            == "⌃⌘D is already the shortcut for “desk”.")
}

@Test func popupShortcutsSurviveBeingSaved() throws {
    let mine = OfferShortcuts(yes: ctrlOptR, no: ctrlOptX)
    #expect(try JSONDecoder().decode(OfferShortcuts.self, from: JSONEncoder().encode(mine)) == mine)
}

// MARK: - After a restart

private let boot = Date(timeIntervalSince1970: 1_800_000_000)

private func save(_ name: String, _ fp: DisplayFingerprint, minutesBeforeBoot: Double) -> LayoutCandidate {
    LayoutCandidate(name: name, fingerprint: fp, updatedAt: boot.addingTimeInterval(-minutesBeforeBoot * 60))
}

@Test func afterARestartTheSaveFromJustBeforeItIsOfferedFirst() {
    let offer = ScreenChangeOffer.afterRestart(now: alone, bootedAt: boot, layouts: [
        save("laptop", alone, minutesBeforeBoot: 600),
        save(AutoSave.name, alone, minutesBeforeBoot: 1),
        save("desk", docked, minutesBeforeBoot: 30),
        save(AutoSave.previousName, alone, minutesBeforeBoot: 20),
    ])
    #expect(offer?.headline == "Mac restarted")
    #expect(offer?.layouts == [AutoSave.name, "laptop"])
}

@Test func noAfterRestartOfferWithoutASaveFromBeforeThisRestart() {
    // Saved after the boot: it is not what was open before the restart.
    let after = LayoutCandidate(name: AutoSave.name, fingerprint: alone, updatedAt: boot.addingTimeInterval(60))
    #expect(ScreenChangeOffer.afterRestart(now: alone, bootedAt: boot, layouts: [after, save("laptop", alone, minutesBeforeBoot: 5)]) == nil)
    #expect(ScreenChangeOffer.afterRestart(now: alone, bootedAt: boot, layouts: [save("laptop", alone, minutesBeforeBoot: 5)]) == nil)
}

@Test func noAfterRestartOfferWhenThatSaveWasOnOtherScreens() {
    // Saved with the iMac attached; it would refuse to restore on the MacBook alone.
    #expect(ScreenChangeOffer.afterRestart(now: alone, bootedAt: boot,
                                           layouts: [save(AutoSave.name, docked, minutesBeforeBoot: 1)]) == nil)
}

@Test func theFirstLaunchAfterANewBootOffersEvenHoursLater() {
    // An overnight update restarts at 2am; the user logs in at 8am. Premove starts
    // at login, so "soon after boot" would miss exactly this case.
    #expect(ScreenChangeOffer.isFirstLaunchSinceBoot(bootedAt: boot, lastSeenBoot: boot.addingTimeInterval(-86_400)))
    #expect(ScreenChangeOffer.isFirstLaunchSinceBoot(bootedAt: boot, lastSeenBoot: nil))
}

@Test func aSecondLaunchInTheSameBootDoesNotOffer() {
    // A logout and login, a quit and reopen, a reinstall: same boot.
    #expect(!ScreenChangeOffer.isFirstLaunchSinceBoot(bootedAt: boot, lastSeenBoot: boot))
    #expect(!ScreenChangeOffer.isFirstLaunchSinceBoot(bootedAt: boot, lastSeenBoot: boot.addingTimeInterval(0.4)))
    #expect(!ScreenChangeOffer.isFirstLaunchSinceBoot(bootedAt: nil, lastSeenBoot: nil))
}

// MARK: - Which screen the popup goes on

// With an iMac connected as the MAIN display, the screen with the menu bar is
// the iMac, at x 1588–1908, while the pointer (and the user) can be on the
// MacBook at x −376. A popup on the iMac would close unseen after 30s.
// AppKit coordinates (origin bottom-left), as NSScreen and NSEvent give them.
private let imacFrame = Rect(x: 0, y: 0, width: 1920, height: 1080)
private let macbookFrame = Rect(x: -1710, y: -32, width: 1710, height: 1112)
private let macbookVisible = Rect(x: -1710, y: -32, width: 1710, height: 1077)

@Test func thePopupGoesOnTheScreenWithThePointer() {
    let origin = ScreenChangeOffer.popupOrigin(size: (320, 122),
                                               screens: [(frame: imacFrame, visible: imacFrame),
                                                         (frame: macbookFrame, visible: macbookVisible)],
                                               pointer: (x: -376, y: 682))
    // Top-right of the MacBook's visible area, 12pt in and 10pt down.
    #expect(origin.x == -1710 + 1710 - 320 - 12)
    #expect(origin.y == -32 + 1077 - 122 - 10)
}

@Test func withThePointerOffEveryScreenThePopupUsesTheFirstScreen() {
    let origin = ScreenChangeOffer.popupOrigin(size: (320, 122),
                                               screens: [(frame: imacFrame, visible: imacFrame),
                                                         (frame: macbookFrame, visible: macbookVisible)],
                                               pointer: (x: 99_999, y: 99_999))
    #expect(origin.x == 1920 - 320 - 12)
}
