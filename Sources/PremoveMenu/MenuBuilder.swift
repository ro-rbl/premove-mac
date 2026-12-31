import PremoveKit

/// What the menu bar menu should contain, decided without AppKit.
///
/// The menu is where every one of this app's failure states becomes visible or
/// stays hidden, so the decisions live here rather than in the click handlers:
/// whether the user can tell Accessibility is missing, whether a second walk can
/// be started on top of the first, and whether there is always a way out.
/// All of that is testable; none of it needs a window server.

public struct ProfileSummary: Equatable, Sendable {
    public var name: String
    public var windows: Int
    public var desktops: Int
    /// The shortcut's display string, or nil when none is assigned. A shortcut
    /// the user cannot discover is one they will not use, and the menu is the
    /// only place it is written down.
    public var hotkey: String?
    /// What Restore Only can pick from this layout.
    public var parts: LayoutParts

    public init(name: String, windows: Int, desktops: Int, hotkey: String? = nil, parts: LayoutParts = LayoutParts()) {
        self.name = name; self.windows = windows; self.desktops = desktops
        self.hotkey = hotkey; self.parts = parts
    }

    /// What the menu row reads. A bare name does not tell the user which layout
    /// they want; the counts are the cheapest thing that does.
    public var subtitle: String {
        var parts = ["\(windows) window\(windows == 1 ? "" : "s")"]
        if desktops > 1 { parts[0] += " on \(desktops) desktops" }
        // Only when set. An empty slot would be something to read past on every
        // open, for every profile that has no shortcut.
        if let hotkey { parts.append(hotkey) }
        return parts.joined(separator: "  ·  ")
    }
}

/// What a row does. An action on a layout carries its name, so clicking it
/// never asks "which layout?".
public enum MenuAction: Equatable, Sendable {
    case record
    case tidy
    case undo
    case update(String)
    case restoreOnly(String, RestoreSelection)
    case setHotkey(String)
    case useAsTidyHome(String)
    case verify(String)
    case deleteLayout(String)
    case setTidyHotkey
    case toggleAutoSave
    case toggleOfferOnScreenChange
    case setOfferShortcuts
    case openScreenRecordingSettings
    case openAccessibilitySettings
    case revealProfiles
    case toggleLaunchAtLogin
    case openLoginItemsSettings
    case quit
}

/// What launchd currently thinks about starting Premove at login.
///
/// Four states, not a Bool, because two of them are indistinguishable from
/// "off" to a Bool and both need different words. `requiresApproval` means the
/// registration exists and the USER switched it off in Login Items — clicking a
/// plain unticked row there changes nothing observable. `unavailable` is a
/// binary run straight out of `.build`, which has no login item to register at
/// all, and offering a row that cannot work is worse than offering none.
public enum LaunchAtLoginState: Equatable, Sendable {
    case on
    case off
    case requiresApproval
    case unavailable

    /// `SMAppService.Status`, mirrored so the mapping can be tested without
    /// AppKit and without an app bundle. The app converts the real status into
    /// this in one exhaustive switch the compiler checks.
    public enum Status: Equatable, Sendable {
        case enabled, notRegistered, requiresApproval, notFound
    }

    /// Measured before trusting it: on this build a never-registered app reads
    /// as `notFound`, NOT `notRegistered`, and registering from there succeeds.
    /// So `notFound` is "no record yet", not "impossible here" — reading it as
    /// impossible removed the menu row from an app that could register fine.
    public init(status: Status) {
        switch status {
        case .enabled: self = .on
        case .notRegistered, .notFound: self = .off
        case .requiresApproval: self = .requiresApproval
        }
    }
}

public enum MenuItem: Equatable, Sendable {
    /// A line that states something and cannot be clicked.
    case info(String)
    case separator
    case profile(ProfileSummary, enabled: Bool)
    case action(MenuAction, title: String, enabled: Bool)
    /// An action that carries state the user can see before clicking it.
    case toggle(MenuAction, title: String, isOn: Bool, enabled: Bool)
    /// A row that opens a nested menu.
    indirect case submenu(String, [MenuItem])
}

public struct MenuModel: Equatable, Sendable {
    public var items: [MenuItem]
    public init(items: [MenuItem]) { self.items = items }
}

public enum MenuBuilder {

    /// `busy` is the human-readable description of work already running, or nil.
    public static func build(profiles: [ProfileSummary],
                             hasAccessibility: Bool,
                             busy: String?,
                             launchAtLogin: LaunchAtLoginState = .unavailable,
                             autoSave: Bool = true,
                             screenRecording: Bool = true,
                             offerOnScreenChange: Bool = true,
                             tidyHome: String? = nil) -> MenuModel {
        var items: [MenuItem] = []

        // One leading status line at most. Busy wins when both apply: it is the
        // newer and more specific fact, and it disables the same things the
        // permission warning would.
        if let busy {
            items.append(.info(busy))
            items.append(.separator)
        } else if !hasAccessibility {
            items.append(.info("Accessibility permission needed"))
            items.append(.action(.openAccessibilitySettings,
                                 title: "Open Privacy & Security…", enabled: true))
            items.append(.separator)
        }

        // Anything that reads or moves a window needs both the permission and a
        // free turn. Disabled rather than hidden: a menu whose shape changes
        // under the user is harder to trust than one with greyed-out rows.
        let canAct = hasAccessibility && busy == nil

        // The automatic snapshots come back every 10 minutes, so they are not
        // the user's to tidy away — and three rows they never made pushed their
        // own layouts down the menu. They sit under Settings.
        let automatic = AutoSave.allNames.compactMap { name in profiles.first { $0.name == name } }
        let own = profiles.filter { !AutoSave.allNames.contains($0.name) }
        if own.isEmpty {
            items.append(.info("No layouts saved yet"))
        } else {
            for profile in own {
                items.append(.profile(profile, enabled: canAct))
            }
        }
        items.append(.separator)

        // The home file outlives the layout it names: a deleted
        // home is flagged and Tidy greyed, not offered to fail. The file is
        // kept, so re-recording a layout of that name brings it back.
        let homeExists = tidyHome.map { home in own.contains { $0.name == home } } ?? false
        items.append(.action(.tidy, title: tidyTitle(home: tidyHome, homeExists: homeExists, anyLayouts: !own.isEmpty),
                             enabled: canAct && homeExists))
        // Deliberately NOT gated on the profile list. The undo buffer is written
        // by a restore, not by a profile existing, and a profile can be deleted
        // after being restored — gating it here would hide the user's only way
        // back.
        items.append(.action(.undo, title: "Undo Last Restore", enabled: canAct))
        items.append(.separator)

        items.append(.action(.record, title: "Save New Layout…", enabled: canAct))
        // Only the user's own: the next snapshot would overwrite any change to
        // an automatic save.
        if !own.isEmpty {
            items.append(.submenu("Edit Layouts", own.map { layout in
                .submenu(layout.name, editRows(layout, canAct: canAct, idle: busy == nil,
                                               isTidyHome: layout.name == tidyHome))
            }))
        }
        items.append(.submenu("Settings", settingsRows(automatic: automatic, canAct: canAct, idle: busy == nil,
                                                       launchAtLogin: launchAtLogin, autoSave: autoSave,
                                                       screenRecording: screenRecording,
                                                       offerOnScreenChange: offerOnScreenChange)))
        items.append(.action(.quit, title: "Quit Premove", enabled: true))

        return MenuModel(items: items)
    }

    /// Says which layout Tidy goes by, or what a greyed Tidy is waiting for.
    /// Without it, a home that is no longer in use goes unnoticed, and Tidy
    /// moves windows that nobody touched.
    private static func tidyTitle(home: String?, homeExists: Bool, anyLayouts: Bool) -> String {
        guard let home else { return anyLayouts ? "Tidy Windows (choose a home in Edit Layouts)" : "Tidy Windows" }
        return homeExists ? "Tidy Windows to “\(home)”" : "Tidy Windows (its home “\(home)” was deleted)"
    }

    /// Everything that can be done to one layout, besides restoring it.
    private static func editRows(_ layout: ProfileSummary, canAct: Bool, idle: Bool, isTidyHome: Bool) -> [MenuItem] {
        let name = layout.name
        // Re-records it, keeping its shortcut.
        var rows: [MenuItem] = [.action(.update(name), title: "Update…", enabled: canAct)]
        func choices(_ title: String, _ parts: [LayoutParts.Choice]) -> [MenuItem] {
            guard !parts.isEmpty else { return [] }
            return [.submenu(title, parts.map { .action(.restoreOnly(name, $0.selection), title: $0.title, enabled: canAct) })]
        }
        // One screen is the whole layout, so it is no choice.
        let only = choices("An App", layout.parts.apps) + choices("A Desktop", layout.parts.desktops)
            + (layout.parts.screens.count > 1 ? choices("A Screen", layout.parts.screens) : [])
        if !only.isEmpty { rows.append(.submenu("Restore Only", only)) }
        // Not gated on Accessibility: a shortcut, a home and a deletion are
        // bookkeeping on files, and gating them would stop a user who has not
        // granted permission yet from setting anything up in advance. They ARE
        // gated on `busy`: re-registering shortcuts mid-restore tears down the
        // registration the running action reports against, and deleting the
        // layout a restore reads from would leave its undo pointing nowhere.
        rows.append(.action(.setHotkey(name), title: "Set Shortcut…", enabled: idle))
        rows.append(.toggle(.useAsTidyHome(name), title: "Use as Tidy Home", isOn: isTidyHome, enabled: idle))
        rows.append(.action(.verify(name), title: "Check for Differences", enabled: canAct))
        rows.append(.separator)
        rows.append(.action(.deleteLayout(name), title: "Delete…", enabled: idle))
        return rows
    }

    /// Set once and left alone. The ticks are never greyed out: each only
    /// decides what happens later, and touches no window now.
    private static func settingsRows(automatic: [ProfileSummary], canAct: Bool, idle: Bool,
                                     launchAtLogin: LaunchAtLoginState, autoSave: Bool, screenRecording: Bool,
                                     offerOnScreenChange: Bool) -> [MenuItem] {
        var rows: [MenuItem] = []
        switch launchAtLogin {
        case .unavailable:
            break
        case .on, .off:
            rows.append(.toggle(.toggleLaunchAtLogin, title: "Launch at Login",
                                isOn: launchAtLogin == .on, enabled: true))
        case .requiresApproval:
            rows.append(.toggle(.toggleLaunchAtLogin, title: "Launch at Login", isOn: false, enabled: true))
            rows.append(.action(.openLoginItemsSettings, title: "Turn Premove on in Login Items…", enabled: true))
        }
        rows.append(.toggle(.toggleAutoSave, title: "Save Layout Before Restart", isOn: autoSave, enabled: true))
        // Without Screen Recording the snapshot has every window and frame but
        // no titles (titles pair windows of one app and carry the Chrome
        // profile). Offered, never prompted: the user grants it themselves.
        if autoSave && !screenRecording {
            rows.append(.action(.openScreenRecordingSettings,
                                title: "Allow Window Titles (Screen Recording)…", enabled: true))
        }
        rows.append(.toggle(.toggleOfferOnScreenChange, title: "Offer Layout After Restart or Screen Change",
                            isOn: offerOnScreenChange, enabled: true))
        rows.append(.separator)
        rows.append(.action(.setTidyHotkey, title: "Tidy Shortcut…", enabled: idle))
        rows.append(.action(.setOfferShortcuts, title: "Popup Shortcuts…", enabled: idle))
        rows.append(.separator)
        if !automatic.isEmpty {
            rows.append(.submenu("Automatic Saves", automatic.map { .profile($0, enabled: canAct) }))
        }
        rows.append(.action(.revealProfiles, title: "Show Saved Layouts in Finder", enabled: true))
        return rows
    }
}
