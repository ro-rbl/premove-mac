import Testing
import PremoveKit
@testable import PremoveMenu

private let twoProfiles = [ProfileSummary(name: "work", windows: 12, desktops: 2),
                           ProfileSummary(name: "home", windows: 4, desktops: 1)]

private func titles(_ model: MenuModel) -> [String] {
    model.items.compactMap {
        switch $0 {
        case .separator: return nil
        case .info(let text): return text
        case .profile(let summary, _): return summary.name
        case .action(_, let title, _): return title
        case .toggle(_, let title, _, _): return title
        case .submenu(let title, _): return title
        }
    }
}

/// Every row, submenus opened.
private func everyRow(_ items: [MenuItem]) -> [MenuItem] {
    items.flatMap { item -> [MenuItem] in
        if case .submenu(_, let inside) = item { return [item] + everyRow(inside) }
        return [item]
    }
}

/// The rows of the submenu reached by `path`: submenu(m, "Edit Layouts", "work").
private func submenu(_ model: MenuModel, _ path: String...) -> [MenuItem]? {
    var items = model.items
    for wanted in path {
        guard let inside = items.lazy.compactMap({ item -> [MenuItem]? in
            if case .submenu(wanted, let inside) = item { return inside } else { return nil }
        }).first else { return nil }
        items = inside
    }
    return items
}

// MARK: - Automatic saves

private let withAutoSaves = [ProfileSummary(name: "work", windows: 12, desktops: 2),
                             ProfileSummary(name: "before-restart", windows: 45, desktops: 5),
                             ProfileSummary(name: "before-restart-partial", windows: 5, desktops: 1),
                             ProfileSummary(name: "before-restart-previous", windows: 45, desktops: 5)]

@Test func automaticSavesGoInTheirOwnSubmenuNotTheLayoutList() {
    // They come back every 10 minutes, so deleting them is pointless — and
    // three rows the user never made push their own layouts down the menu.
    let model = MenuBuilder.build(profiles: withAutoSaves, hasAccessibility: true, busy: nil)
    #expect(profileEntries(model).map(\.0.name) == ["work"])
    let inside = submenu(model, "Settings", "Automatic Saves") ?? []
    let names = inside.compactMap { if case .profile(let s, _) = $0 { return s.name } else { return nil } }
    #expect(names == ["before-restart", "before-restart-previous", "before-restart-partial"])
}

@Test func noAutomaticSavesMeansNoSubmenu() {
    let model = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: nil)
    #expect(submenu(model, "Settings") != nil)
    #expect(submenu(model, "Settings", "Automatic Saves") == nil)
}

@Test func automaticSavesAreDisabledWhileBusyLikeEveryOtherLayout() {
    let model = MenuBuilder.build(profiles: withAutoSaves, hasAccessibility: true, busy: "Restoring…")
    let inside = submenu(model, "Settings", "Automatic Saves") ?? []
    #expect(!inside.isEmpty)
    #expect(inside.allSatisfy { if case .profile(_, let enabled) = $0 { return !enabled } else { return false } })
}

@Test func withOnlyAutomaticSavesTheMenuStillSaysNoLayoutsWereSaved() {
    // The user saved nothing; the snapshots are not theirs to count.
    let model = MenuBuilder.build(profiles: Array(withAutoSaves.dropFirst()), hasAccessibility: true, busy: nil)
    #expect(titles(model).contains("No layouts saved yet"))
    #expect(submenu(model, "Settings", "Automatic Saves")?.count == 3)
}

private func action(_ model: MenuModel, _ wanted: MenuAction) -> (title: String, enabled: Bool)? {
    for case .action(let kind, let title, let enabled) in everyRow(model.items) where kind == wanted {
        return (title, enabled)
    }
    return nil
}

private func profileEntries(_ model: MenuModel) -> [(ProfileSummary, Bool)] {
    model.items.compactMap { if case .profile(let s, let e) = $0 { return (s, e) } else { return nil } }
}

// MARK: - Accessibility permission

@Test func withoutAccessibilityTheMenuSaysSoBeforeAnythingElse() {
    // The app is inert without it. A menu that looks normal and then silently
    // does nothing is the worst version of this: the user cannot tell the app
    // is broken from the app being useless.
    let model = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: false, busy: nil)
    #expect(model.items.first == .info("Accessibility permission needed"))
    #expect(action(model, .openAccessibilitySettings)?.enabled == true)
}

@Test func withoutAccessibilityEveryActionThatTouchesWindowsIsDisabled() {
    let model = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: false, busy: nil)
    #expect(action(model, .record)?.enabled == false)
    #expect(action(model, .undo)?.enabled == false)
    #expect(profileEntries(model).allSatisfy { !$0.1 })
    // Quitting and opening Settings must always work — they are how the user
    // escapes or fixes the situation.
    #expect(action(model, .quit)?.enabled == true)
    #expect(action(model, .openAccessibilitySettings)?.enabled == true)
}

@Test func withAccessibilityThereIsNoWarningAndNoSettingsShortcut() {
    let model = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: nil)
    #expect(!titles(model).contains("Accessibility permission needed"))
    #expect(action(model, .openAccessibilitySettings) == nil)
    #expect(action(model, .record)?.enabled == true)
}

// MARK: - Work in progress

@Test func whileBusyTheMenuSaysWhatItIsDoingAndRefusesToStartMore() {
    // A record walks every desktop and takes seconds, throwing the screen
    // around. A second one started on top of it would fight the first for which
    // desktop is showing, and both would record a machine mid-walk.
    let model = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true,
                                  busy: "Recording “work”…")
    #expect(model.items.first == .info("Recording “work”…"))
    #expect(action(model, .record)?.enabled == false)
    #expect(action(model, .undo)?.enabled == false)
    #expect(profileEntries(model).allSatisfy { !$0.1 })
    #expect(action(model, .quit)?.enabled == true)
}

@Test func busyOutranksTheAccessibilityWarning() {
    // Both cannot be the first line. Busy is the newer, more specific fact, and
    // the actions are disabled either way.
    let model = MenuBuilder.build(profiles: [], hasAccessibility: false, busy: "Restoring…")
    #expect(model.items.first == .info("Restoring…"))
}

// MARK: - Profiles

@Test func eachProfileIsListedWithWhatItHolds() {
    // A name alone does not tell the user which profile they want. The window
    // and desktop counts are the cheapest thing that does.
    let model = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: nil)
    let entries = profileEntries(model)
    #expect(entries.map(\.0.name) == ["work", "home"])
    #expect(entries.first?.0.windows == 12)
    #expect(entries.first?.0.desktops == 2)
}

@Test func withNoProfilesTheMenuExplainsRatherThanShowingAnEmptyGap() {
    let model = MenuBuilder.build(profiles: [], hasAccessibility: true, busy: nil)
    #expect(titles(model).contains("No layouts saved yet"))
    #expect(profileEntries(model).isEmpty)
    // Record is the one thing that gets them out of this state.
    #expect(action(model, .record)?.enabled == true)
}

@Test func undoIsOfferedEvenWithNoProfilesBecauseTheBufferIsIndependent() {
    // The undo buffer is written by a restore, not by a profile existing, and a
    // profile can be deleted after being restored. Gating undo on the profile
    // list would hide the user's only way back.
    let model = MenuBuilder.build(profiles: [], hasAccessibility: true, busy: nil)
    #expect(action(model, .undo)?.enabled == true)
}

@Test func everyMenuOffersAWayOut() {
    for permission in [true, false] {
        for busy in [nil, "Working…"] {
            let model = MenuBuilder.build(profiles: [], hasAccessibility: permission, busy: busy)
            #expect(action(model, .quit)?.enabled == true,
                    "quit must be reachable with permission=\(permission) busy=\(busy ?? "nil")")
        }
    }
}

// MARK: - Hotkeys

@Test func aProfileWithAHotkeyShowsItSoTheUserCanSeeWhatToPress() {
    // A shortcut the user cannot discover is one they will not use. The menu is
    // the only place it is written down.
    let withKey = ProfileSummary(name: "work", windows: 12, desktops: 2, hotkey: "⌃⌥⌘W")
    let model = MenuBuilder.build(profiles: [withKey], hasAccessibility: true, busy: nil)
    #expect(withKey.subtitle.contains("⌃⌥⌘W"))
    #expect(profileEntries(model).first?.0.hotkey == "⌃⌥⌘W")
}

@Test func aProfileWithoutAHotkeySaysNothingAboutOne() {
    // Not "no shortcut" — an empty slot the user has to read past on every open.
    let plain = ProfileSummary(name: "home", windows: 4, desktops: 1)
    #expect(plain.subtitle == "4 windows")
    #expect(!plain.subtitle.contains("⌃"))
}

@Test func settingAHotkeyIsOfferedOnlyWhenThereIsAProfileToSetItOn() {
    let none = MenuBuilder.build(profiles: [], hasAccessibility: true, busy: nil)
    #expect(!everyRow(none.items).contains { if case .action(.setHotkey, _, _) = $0 { return true } else { return false } })
    #expect(submenu(none, "Edit Layouts") == nil)
    let some = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: nil)
    #expect(action(some, .setHotkey("work"))?.enabled == true)
    #expect(action(some, .setHotkey("home"))?.enabled == true)
}

@Test func settingAHotkeyDoesNotNeedAccessibilityPermission() {
    // Assigning a shortcut is bookkeeping on a JSON file. Disabling it with the
    // window-touching actions would leave a user who has not granted permission
    // yet unable to set anything up in advance — and the restore it eventually
    // triggers is gated on its own.
    let model = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: false, busy: nil)
    #expect(action(model, .setHotkey("work"))?.enabled == true)
    #expect(action(model, .setTidyHotkey)?.enabled == true)
}

@Test func settingAHotkeyIsStillRefusedWhileWorkIsRunning() {
    // Re-registering shortcuts mid-restore would tear down the registration the
    // running action is about to report against.
    let model = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: "Restoring…")
    #expect(action(model, .setHotkey("work"))?.enabled == false)
    #expect(action(model, .setTidyHotkey)?.enabled == false)
}

// MARK: - Launch at login

private func toggle(_ model: MenuModel, _ wanted: MenuAction) -> (title: String, isOn: Bool, enabled: Bool)? {
    for case .toggle(let kind, let title, let isOn, let enabled) in everyRow(model.items) where kind == wanted {
        return (title, isOn, enabled)
    }
    return nil
}

private func model(_ launchAtLogin: LaunchAtLoginState) -> MenuModel {
    MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: nil,
                      launchAtLogin: launchAtLogin)
}

@Test func launchAtLoginShowsATickWhenItIsRegistered() {
    #expect(toggle(model(.on), .toggleLaunchAtLogin)?.isOn == true)
}

@Test func launchAtLoginShowsNoTickWhenItIsNotRegistered() {
    #expect(toggle(model(.off), .toggleLaunchAtLogin)?.isOn == false)
}

@Test func aLoginItemTheUserSwitchedOffInSystemSettingsSaysSoRatherThanLyingAboutItsState() {
    // SMAppService reports `requiresApproval` when the registration exists but
    // the user has turned it off in Login Items. Rendering that as a plain
    // unticked row invites a click that changes nothing observable, because the
    // registration is already there and only the user can re-enable it.
    let built = model(.requiresApproval)
    #expect(toggle(built, .toggleLaunchAtLogin)?.isOn == false)
    #expect(action(built, .openLoginItemsSettings)?.title.lowercased().contains("login items") == true)
}

@Test func aBuildThatCannotRegisterALoginItemOffersNothingToClick() {
    // Running the binary straight out of .build, rather than from the app
    // bundle, has no login item to register. A row that cannot work is worse
    // than no row.
    #expect(toggle(model(.unavailable), .toggleLaunchAtLogin) == nil)
}

@Test func theLoginItemRowStaysUsableWithoutAccessibilityPermission() {
    // It is bookkeeping with launchd, not something that touches a window, and
    // gating it would strand a user who is still setting the app up.
    let built = MenuBuilder.build(profiles: [], hasAccessibility: false, busy: nil,
                                  launchAtLogin: .off)
    #expect(toggle(built, .toggleLaunchAtLogin)?.enabled == true)
}

// MARK: - Reading launchd's four statuses

@Test func anAppThatHasNeverRegisteredReadsAsOffRatherThanAsUnavailable() {
    // Measured: before any registration SMAppService reports
    // `notFound` — not `notRegistered` — and register() from that state
    // succeeds and flips it to `enabled`. Treating `notFound` as "this build
    // cannot do it" hid the menu row entirely, on an app that could register
    // perfectly well.
    #expect(LaunchAtLoginState(status: .notFound) == .off)
    #expect(LaunchAtLoginState(status: .notRegistered) == .off)
}

@Test func theTwoStatusesThatAreNotOffAreCarriedThroughDistinctly() {
    #expect(LaunchAtLoginState(status: .enabled) == .on)
    #expect(LaunchAtLoginState(status: .requiresApproval) == .requiresApproval)
}

// MARK: - Deleting and checking a layout

@Test func eachLayoutCanBeDeletedAndCheckedFromItsOwnSubmenu() {
    let model = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: nil)
    for name in ["work", "home"] {
        let rows = submenu(model, "Edit Layouts", name) ?? []
        #expect(rows.contains(.action(.deleteLayout(name), title: "Delete…", enabled: true)))
        #expect(rows.contains(.action(.verify(name), title: "Check for Differences", enabled: true)))
    }
}

@Test func withNoLayoutsThereIsNothingToEdit() {
    let model = MenuBuilder.build(profiles: [], hasAccessibility: true, busy: nil)
    #expect(submenu(model, "Edit Layouts") == nil)
    #expect(submenu(model, "Settings") != nil)
}

@Test func aLayoutCannotBeDeletedWhileARestoreIsRunning() {
    // Deleting the layout a restore is reading from, mid-restore, would leave
    // its report and its undo pointing at a file that is gone.
    let model = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: "Restoring “work”…")
    #expect(action(model, .deleteLayout("work"))?.enabled == false)
}

@Test func deletingNeedsNoAccessibilityButCheckingDoes() {
    // Deleting is file bookkeeping: gating it on the permission would stop a
    // user tidying up before granting it. A check reads windows.
    let model = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: false, busy: nil)
    #expect(action(model, .deleteLayout("work"))?.enabled == true)
    #expect(action(model, .verify("work"))?.enabled == false)
}

// MARK: - Auto-save before restart

private func autoSaveToggle(_ model: MenuModel, _ wanted: MenuAction) -> (title: String, isOn: Bool)? {
    for case .toggle(let kind, let title, let isOn, _) in everyRow(model.items) where kind == wanted { return (title, isOn) }
    return nil
}

@Test func autoSaveIsAVisibleToggleThatShowsItsState() {
    let on = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: nil, autoSave: true)
    #expect(autoSaveToggle(on, .toggleAutoSave)?.title == "Save Layout Before Restart")
    #expect(autoSaveToggle(on, .toggleAutoSave)?.isOn == true)
    let off = MenuBuilder.build(profiles: [], hasAccessibility: false, busy: "x", autoSave: false)
    #expect(autoSaveToggle(off, .toggleAutoSave)?.isOn == false)
}

@Test func withoutScreenRecordingTheMenuOffersToAllowWindowTitles() {
    let without = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: nil, screenRecording: false)
    #expect(action(without, .openScreenRecordingSettings)?.title == "Allow Window Titles (Screen Recording)…")
    let with = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: nil, screenRecording: true)
    #expect(action(with, .openScreenRecordingSettings) == nil)
}

@Test func screenChangeOfferIsAToggleThatShowsItsStateEvenWhileBusy() {
    // A setting, not an action on windows: never greyed out.
    let on = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: "x", offerOnScreenChange: true)
    #expect(autoSaveToggle(on, .toggleOfferOnScreenChange)?.title == "Offer Layout After Restart or Screen Change")
    #expect(autoSaveToggle(on, .toggleOfferOnScreenChange)?.isOn == true)
    #expect(toggle(on, .toggleOfferOnScreenChange)?.enabled == true)
    let off = MenuBuilder.build(profiles: [], hasAccessibility: true, busy: nil, offerOnScreenChange: false)
    #expect(autoSaveToggle(off, .toggleOfferOnScreenChange)?.isOn == false)
}

@Test func popupShortcutsCanBeChangedFromTheMenuButNotMidRestore() {
    // Re-registering mid-restore tears down the chords the running work reports
    // against — the same reason Set Hotkey is greyed out while busy.
    let idle = MenuBuilder.build(profiles: [], hasAccessibility: true, busy: nil)
    #expect(action(idle, .setOfferShortcuts)?.title == "Popup Shortcuts…")
    #expect(action(idle, .setOfferShortcuts)?.enabled == true)
    let busy = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: "x")
    #expect(action(busy, .setOfferShortcuts)?.enabled == false)
}

// MARK: - Updating a layout

@Test func updateComesFirstInEachLayoutsSubmenu() {
    let model = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: nil)
    #expect(submenu(model, "Edit Layouts", "work")?.first == .action(.update("work"), title: "Update…", enabled: true))
    #expect(submenu(model, "Edit Layouts", "home")?.first == .action(.update("home"), title: "Update…", enabled: true))
}

@Test func automaticSavesCannotBeEdited() {
    // They are rewritten every 10 minutes; "updating" one by hand would be
    // undone by the next snapshot.
    let model = MenuBuilder.build(profiles: withAutoSaves, hasAccessibility: true, busy: nil)
    #expect(submenu(model, "Edit Layouts")?.count == 1)
    #expect(submenu(model, "Edit Layouts", "work") != nil)
    let onlyAutomatic = MenuBuilder.build(profiles: Array(withAutoSaves.dropFirst()), hasAccessibility: true, busy: nil)
    #expect(submenu(onlyAutomatic, "Edit Layouts") == nil)
}

@Test func updateLayoutIsOffWhileBusyOrWithoutAccessibility() {
    #expect(action(MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: "Restoring…"),
                   .update("work"))?.enabled == false)
    #expect(action(MenuBuilder.build(profiles: twoProfiles, hasAccessibility: false, busy: nil),
                   .update("work"))?.enabled == false)
}

// MARK: - Restore Only and Tidy

private let finder = RestoreSelection(apps: ["com.apple.finder"], desktop: nil, display: nil)
private func withParts(screens: Int) -> [ProfileSummary] {
    let parts = LayoutParts(
        apps: [.init(title: "Finder", selection: finder)],
        desktops: [.init(title: "Desktop 2", selection: RestoreSelection(apps: nil, desktop: 2, display: nil))],
        screens: (0..<screens).map { .init(title: "Screen \($0)", selection: RestoreSelection(apps: nil, desktop: nil, display: "\($0)")) })
    return [ProfileSummary(name: "work", windows: 12, desktops: 2, parts: parts)]
}

@Test func restoreOnlyOffersTheLayoutsPartsWithNoQuestions() {
    let model = MenuBuilder.build(profiles: withParts(screens: 2), hasAccessibility: true, busy: nil)
    #expect(submenu(model, "Edit Layouts", "work", "Restore Only", "An App")
            == [.action(.restoreOnly("work", finder), title: "Finder", enabled: true)])
    #expect(submenu(model, "Edit Layouts", "work", "Restore Only", "A Desktop")
            == [.action(.restoreOnly("work", RestoreSelection(apps: nil, desktop: 2, display: nil)),
                        title: "Desktop 2", enabled: true)])
    #expect(submenu(model, "Edit Layouts", "work", "Restore Only", "A Screen")?.count == 2)
}

@Test func aLayoutOnOneScreenOffersNoScreenChoice() {
    let model = MenuBuilder.build(profiles: withParts(screens: 1), hasAccessibility: true, busy: nil)
    #expect(submenu(model, "Edit Layouts", "work", "Restore Only", "An App") != nil)
    #expect(submenu(model, "Edit Layouts", "work", "Restore Only", "A Screen") == nil)
}

@Test func aLayoutWithNoKnownPartsHasNoRestoreOnly() {
    let model = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: nil)
    #expect(submenu(model, "Edit Layouts", "work") != nil)
    #expect(submenu(model, "Edit Layouts", "work", "Restore Only") == nil)
}

@Test func theHomeLayoutIsTickedAndTheOthersAreNot() {
    let model = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: nil, tidyHome: "work")
    #expect(toggle(model, .useAsTidyHome("work"))?.title == "Use as Tidy Home")
    #expect(toggle(model, .useAsTidyHome("work"))?.isOn == true)
    #expect(toggle(model, .useAsTidyHome("home"))?.isOn == false)
    #expect(action(model, .tidy)?.enabled == true)
}

@Test func tidySaysWhichLayoutItGoesBy() {
    // Otherwise a home that is no longer in use goes unnoticed, and Tidy moves
    // windows that nobody touched.
    for home in ["work", "home"] {
        let model = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: nil, tidyHome: home)
        #expect(action(model, .tidy)?.title == "Tidy Windows to “\(home)”")
    }
}

@Test func tidyWithoutAHomeIsDisabledAndSaysWhy() {
    let model = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: nil, tidyHome: nil)
    #expect(action(model, .tidy)?.enabled == false)
    #expect(action(model, .tidy)?.title == "Tidy Windows (choose a home in Edit Layouts)")
    #expect(toggle(model, .useAsTidyHome("work"))?.enabled == true)
}

@Test func tidyWithNoLayoutsDoesNotPointAtAMenuThatIsNotThere() {
    let model = MenuBuilder.build(profiles: [], hasAccessibility: true, busy: nil, tidyHome: nil)
    #expect(action(model, .tidy)?.title == "Tidy Windows")
    #expect(action(model, .tidy)?.enabled == false)
}

@Test func aDeletedHomeLayoutIsFlaggedAndTidyIsDisabled() {
    // The home file outlives the layout it names. The menu must
    // not offer a Tidy that can only fail with "no longer exists".
    let model = MenuBuilder.build(profiles: twoProfiles, hasAccessibility: true, busy: nil, tidyHome: "gone")
    #expect(action(model, .tidy)?.enabled == false)
    #expect(action(model, .tidy)?.title == "Tidy Windows (its home “gone” was deleted)")
    #expect(toggle(model, .useAsTidyHome("work"))?.isOn == false)
}

@Test func tidyAndRestoreOnlyWaitForPermissionAndAFreeTurn() {
    let noAX = MenuBuilder.build(profiles: withParts(screens: 1), hasAccessibility: false, busy: nil, tidyHome: "work")
    #expect(action(noAX, .tidy)?.enabled == false)
    #expect(action(noAX, .restoreOnly("work", finder))?.enabled == false)
    #expect(toggle(noAX, .useAsTidyHome("work"))?.enabled == true)
    let busy = MenuBuilder.build(profiles: withParts(screens: 1), hasAccessibility: true, busy: "Restoring…", tidyHome: "work")
    #expect(action(busy, .tidy)?.enabled == false)
    #expect(action(busy, .restoreOnly("work", finder))?.enabled == false)
    #expect(toggle(busy, .useAsTidyHome("work"))?.enabled == false)
}

// MARK: - The whole menu

@Test func threeLayoutsMakeANineRowMenuInThisOrder() {
    let three = ["desk", "laptop", "old-laptop"].map { ProfileSummary(name: $0, windows: 20, desktops: 5) }
    let model = MenuBuilder.build(profiles: three + withAutoSaves.dropFirst(), hasAccessibility: true, busy: nil,
                                  launchAtLogin: .on, tidyHome: "old-laptop")
    #expect(titles(model) == ["desk", "laptop", "old-laptop", "Tidy Windows to “old-laptop”", "Undo Last Restore",
                              "Save New Layout…", "Edit Layouts", "Settings", "Quit Premove"])
}

@Test func theSettingsAreInOnePlace() {
    let model = MenuBuilder.build(profiles: withAutoSaves, hasAccessibility: true, busy: nil, launchAtLogin: .on)
    let rows = titles(MenuModel(items: submenu(model, "Settings") ?? []))
    #expect(rows == ["Launch at Login", "Save Layout Before Restart", "Offer Layout After Restart or Screen Change",
                     "Tidy Shortcut…", "Popup Shortcuts…", "Automatic Saves", "Show Saved Layouts in Finder"])
}
