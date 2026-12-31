import Foundation

/// A saved layout as the screen-change offer sees it: which displays it was
/// recorded with, and how recent it is.
public struct LayoutCandidate: Equatable, Sendable {
    public var name: String
    public var fingerprint: DisplayFingerprint
    public var updatedAt: Date
    public init(name: String, fingerprint: DisplayFingerprint, updatedAt: Date) {
        self.name = name; self.fingerprint = fingerprint; self.updatedAt = updatedAt
    }
}

/// What to ask when a display connects or disconnects: "iMac (AirPlay)
/// connected — restore “desk”?". Decided here, without AppKit, so every rule
/// is testable: ask first, both ways, only the user's own layouts for exactly
/// these displays, newest first.
public struct ScreenChangeOffer: Equatable, Sendable {
    /// "iMac (AirPlay) connected", "… disconnected", or "Screens changed".
    public var headline: String
    /// Matching layout names, newest first. Never empty.
    public var layouts: [String]

    /// Restore and dismiss, global only while the popup shows. ⌃⌥ so neither
    /// can be typed by accident: the popup does not take focus, and a stray
    /// keystroke that started a restore would lock the keyboard for ~30s.
    public static let yes = Hotkey(keyCode: 16, modifiers: [.control, .option])   // Y
    public static let no = Hotkey(keyCode: 45, modifiers: [.control, .option])    // N
    public static let shortcutsLine = OfferShortcuts(yes: yes, no: no).line

    /// Registration keys for the two chords. They share `HotkeyCenter` with the
    /// layouts' own shortcuts (one Carbon handler; a second would swallow the
    /// first's events), so they need names no layout can have: layout names are
    /// file slugs and cannot hold a NUL.
    public static let yesKey = "\u{0}offer-yes"
    public static let noKey = "\u{0}offer-no"

    /// The app gets its offers from `make` and `afterRestart`, which hold the
    /// rules; this only builds one.
    public init(headline: String, layouts: [String]) {
        self.headline = headline; self.layouts = layouts
    }

    public func question(selected: String) -> String { "Restore “\(selected)”?" }

    /// Nil when there is nothing to ask: the same displays (a move or a
    /// resolution change only), or no layout of the user's for the new set.
    /// `names` maps display UUID to the name macOS shows; the one that left is
    /// looked up from the set as it was.
    public static func make(previous: DisplayFingerprint, now: DisplayFingerprint,
                            names: [String: String], layouts: [LayoutCandidate]) -> ScreenChangeOffer? {
        guard !now.sameDisplays(as: previous) else { return nil }
        let matching = layouts
            .filter { !AutoSave.allNames.contains($0.name) && $0.fingerprint.sameDisplays(as: now) }
            .sorted { ($0.updatedAt, $1.name) > ($1.updatedAt, $0.name) }
            .map(\.name)
        guard !matching.isEmpty else { return nil }

        let diff = now.difference(from: previous)
        func called(_ display: DisplayInfo) -> String { names[display.uuid] ?? "Display \(display.shortName)" }
        let headline: String
        switch (diff.added.isEmpty, diff.missing.isEmpty) {
        case (false, true): headline = diff.added.map(called).joined(separator: ", ") + " connected"
        case (true, false): headline = diff.missing.map(called).joined(separator: ", ") + " disconnected"
        default:            headline = "Screens changed"
        }
        return ScreenChangeOffer(headline: headline, layouts: matching)
    }

    /// Everything `HotkeyCenter` should hold: the layouts' own shortcuts, plus
    /// the two offer chords while the popup shows. A layout that uses one of
    /// those chords gives it up for as long as the popup is up.
    public static func hotkeyAssignments(layouts: [String: Hotkey], offerShowing: Bool,
                                         shortcuts: OfferShortcuts = .standard) -> [String: Hotkey] {
        guard offerShowing else { return layouts }
        var out = layouts.filter { $0.value != shortcuts.yes && $0.value != shortcuts.no }
        out[yesKey] = shortcuts.yes
        out[noKey] = shortcuts.no
        return out
    }
}

/// The popup's two shortcuts. ⌃⌥Y / ⌃⌥N unless the user changed them — which
/// they need to when another app already owns one.
public struct OfferShortcuts: Codable, Equatable, Sendable {
    public var yes: Hotkey
    public var no: Hotkey
    public init(yes: Hotkey, no: Hotkey) { self.yes = yes; self.no = no }

    public static let standard = OfferShortcuts(yes: ScreenChangeOffer.yes, no: ScreenChangeOffer.no)

    /// "⌃⌥Y Restore  ·  ⌃⌥N Not now", the popup's hint line.
    public var line: String { "\(yes.displayString) Restore  ·  \(no.displayString) Not now" }

    /// What the popup says instead of the hint when the system refused one or
    /// both chords — usually because another app registered them first. Nil
    /// when neither of the popup's own chords was refused.
    public func conflictLine(refused: Set<String>) -> String? {
        let taken = [(ScreenChangeOffer.yesKey, yes), (ScreenChangeOffer.noKey, no)]
            .filter { refused.contains($0.0) }.map { $0.1.displayString }
        guard !taken.isEmpty else { return nil }
        return taken.joined(separator: " and ") + " " + (taken.count == 1 ? "is" : "are") + " used by another app"
    }

    /// Why a new pair cannot be used, or nil when it can.
    public func problem(layoutHotkeys: [String: Hotkey]) -> String? {
        for key in [yes, no] where !key.isValid {
            return "\(key.displayString) has no ⌃, ⌥ or ⌘, so it would take that key from every app."
        }
        if yes == no { return "Restore and Not Now need different shortcuts." }
        for key in [yes, no] {
            if let owner = layoutHotkeys.sorted(by: { $0.key < $1.key }).first(where: { $0.value == key })?.key {
                return "\(key.displayString) is already the shortcut for “\(owner)”."
            }
        }
        return nil
    }
}

extension ScreenChangeOffer {
    /// True on the first launch since the Mac booted: `lastSeenBoot` is the
    /// boot time the previous launch saw. Not "soon after boot" — Premove
    /// starts at login, which after an overnight update can be hours later.
    /// A logout, a relaunch or a reinstall within one boot sees the same boot
    /// time and does not count.
    public static func isFirstLaunchSinceBoot(bootedAt: Date?, lastSeenBoot: Date?) -> Bool {
        guard let bootedAt else { return false }
        guard let lastSeenBoot else { return true }
        return abs(bootedAt.timeIntervalSince(lastSeenBoot)) > 1
    }

    /// The popup after a restart: the automatic save from just
    /// before the restart first, then the user's own layouts for the displays
    /// attached now, newest first. Nil unless that save is from before this
    /// boot and fits these displays — anything else would offer a stale or
    /// unrestorable layout.
    public static func afterRestart(now: DisplayFingerprint, bootedAt: Date,
                                    layouts: [LayoutCandidate]) -> ScreenChangeOffer? {
        guard let saved = layouts.first(where: { $0.name == AutoSave.name }),
              saved.updatedAt < bootedAt, saved.fingerprint.sameDisplays(as: now) else { return nil }
        let own = layouts
            .filter { !AutoSave.allNames.contains($0.name) && $0.fingerprint.sameDisplays(as: now) }
            .sorted { ($0.updatedAt, $1.name) > ($1.updatedAt, $0.name) }
            .map(\.name)
        return ScreenChangeOffer(headline: "Mac restarted", layouts: [AutoSave.name] + own)
    }
}

extension ScreenChangeOffer {
    /// Where the popup's bottom-left corner goes: the top-right of the screen
    /// the pointer is on, inside its visible area (12pt in, 10pt down). The
    /// screen with the menu bar would be wrong whenever an external display is
    /// the main one: the popup would appear there, unseen, and time out.
    /// No screen under the pointer → the first screen.
    /// AppKit coordinates (origin bottom-left), as NSScreen and NSEvent use.
    public static func popupOrigin(size: (width: Double, height: Double),
                                   screens: [(frame: Rect, visible: Rect)],
                                   pointer: (x: Double, y: Double)) -> (x: Double, y: Double) {
        let under = screens.first { s in
            pointer.x >= s.frame.x && pointer.x < s.frame.x + s.frame.width
                && pointer.y >= s.frame.y && pointer.y < s.frame.y + s.frame.height
        } ?? screens.first
        guard let visible = under?.visible else { return (0, 0) }
        return (visible.x + visible.width - size.width - 12, visible.y + visible.height - size.height - 10)
    }
}
