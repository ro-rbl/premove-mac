import Foundation

/// Which menu item opens a new, ordinary window of an app. Pure, so the
/// choice is testable without pressing anything.
///
/// Pressing an app's own New Window item is what a person does, and the only
/// generic way to get a second Finder, Terminal or Notes window: those windows
/// carry no file Premove could reopen.
public enum NewWindowMenu {
    public struct Item: Equatable, Sendable {
        public let title: String
        public let enabled: Bool
        public let hasSubmenu: Bool
        public init(title: String, enabled: Bool, hasSubmenu: Bool) {
            self.title = title; self.enabled = enabled; self.hasSubmenu = hasSubmenu
        }
    }

    /// Windows that are not the ordinary kind: pressing these would open a
    /// private browser, a guest session or a tab, not the window that was lost.
    static let excluded = ["private", "incognito", "guest", "tab", "tabs"]

    /// The index of the item to press, or nil when the app has none.
    ///
    /// Ranked: exactly "New Window" first, then any other "New … Window"
    /// ("New Finder Window"), and an item with a submenu last — the caller
    /// presses that submenu's first item (Terminal's Shell → New Window →
    /// "New Window with Profile – Basic").
    public static func choose(_ items: [Item]) -> Int? {
        func rank(_ item: Item) -> Int? {
            let title = item.title.trimmingCharacters(in: .whitespaces).lowercased()
                .replacingOccurrences(of: "…", with: "")
            guard item.enabled, title.hasPrefix("new "), title.hasSuffix("window") else { return nil }
            let words = Set(title.split(separator: " ").map(String.init))
            guard words.isDisjoint(with: excluded) else { return nil }
            if title == "new window" { return item.hasSubmenu ? 2 : 0 }
            return item.hasSubmenu ? 3 : 1
        }
        return items.indices
            .compactMap { index in rank(items[index]).map { (index, $0) } }
            .min { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 < $1.0 }?.0
    }
}

/// Which File → Open Recent item reopens a missing window; tried before New
/// Window, which opens a generic window. Read from Obsidian 1.15.1:
/// Open Recent lists the vaults, and a window's title names its vault just
/// before the app's name ("Graph view - vault - Obsidian 1.15.1"); choosing a
/// vault opened its window in 2.6s. Pure, so the choice is testable.
public enum OpenRecentMenu {
    /// The index of the item to press, or nil.
    ///
    /// The title is split at " - "; walking its parts from the end, the first
    /// that equals an item wins, so the vault beats a note named like another
    /// vault. Whole parts only. Never a "Clear …" item.
    public static func choose(title: String, items: [String]) -> Int? {
        let parts = title.components(separatedBy: " - ")
        for part in parts.reversed() where !part.isEmpty {
            if let index = items.firstIndex(where: { $0 == part && !$0.lowercased().hasPrefix("clear ") }) {
                return index
            }
        }
        return nil
    }
}
