import Testing
@testable import PremoveKit

private func item(_ title: String, enabled: Bool = true, submenu: Bool = false) -> NewWindowMenu.Item {
    NewWindowMenu.Item(title: title, enabled: enabled, hasSubmenu: submenu)
}

// Titles below were read from the menus of Finder, Terminal, ChatGPT and cmux.

@Test func finderPicksNewFinderWindowNotNewFolderOrTab() {
    let items = [item("New Finder Window"), item("New Folder"), item("New Tab"), item("New Smart Folder")]
    #expect(NewWindowMenu.choose(items) == 0)
}

@Test func plainNewWindowBeatsAnyOtherNewSomethingWindow() {
    let items = [item("New Document Window"), item("New Window")]
    #expect(NewWindowMenu.choose(items) == 1)
}

@Test func terminalsNewWindowSubmenuIsUsedWhenThereIsNothingElse() {
    // Terminal: Shell → New Window ▸ "New Window with Profile – …".
    let items = [item("New Tab", submenu: true), item("New Window", submenu: true), item("New Command…")]
    #expect(NewWindowMenu.choose(items) == 1)
}

@Test func privateIncognitoAndDisabledWindowsAreNeverChosen() {
    let items = [item("New Private Window"), item("New Incognito Window"),
                 item("New Window", enabled: false), item("New Guest Window")]
    #expect(NewWindowMenu.choose(items) == nil)
}

@Test func anAppWithNoNewWindowItemGetsNil() {
    // Notes, Reminders, Messages, Xcode: no such item.
    #expect(NewWindowMenu.choose([item("New Note"), item("New Folder"), item("Open in New Window")]) == nil)
}

// MARK: - Open Recent, for an app with no New Window

/// Read from Obsidian 1.15.1: File → Open Recent lists the
/// vaults, and a window's title names its vault before the app's name.
private let obsidianRecent = ["vault", "Roadmap", "Atlas", "Obsidian Vault", "Clear Recent"]

@Test func anObsidianWindowIsReopenedFromTheVaultItsTitleNames() {
    #expect(OpenRecentMenu.choose(title: "Graph view - vault - Obsidian 1.15.1", items: obsidianRecent) == 0)
    #expect(OpenRecentMenu.choose(title: "Roadmap - Obsidian 1.15.1", items: obsidianRecent) == 1)
    // The part nearest the app's name wins: a note named like another vault
    // is not that vault.
    #expect(OpenRecentMenu.choose(title: "Atlas - vault - Obsidian 1.15.1", items: obsidianRecent) == 0)
    // A whole part, never a piece of one: "Obsidian Vault", not "vault".
    #expect(OpenRecentMenu.choose(title: "Ideas - Obsidian Vault - Obsidian 1.15.1", items: obsidianRecent) == 3)
}

@Test func noRecentItemIsChosenWithoutAMatchAndClearIsNeverPressed() {
    #expect(OpenRecentMenu.choose(title: "Graph view - other - Obsidian 1.15.1", items: obsidianRecent) == nil)
    #expect(OpenRecentMenu.choose(title: "Graph view - vaultbackup - Obsidian 1.15.1", items: obsidianRecent) == nil,
            "a vault whose name only contains another's is not it")
    #expect(OpenRecentMenu.choose(title: "", items: obsidianRecent) == nil)
    #expect(OpenRecentMenu.choose(title: "Clear Recent", items: obsidianRecent) == nil)
    #expect(OpenRecentMenu.choose(title: "Clear Menu", items: ["Clear Menu"]) == nil)
}
