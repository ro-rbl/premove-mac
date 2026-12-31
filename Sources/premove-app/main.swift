import AppKit
import PremoveKit
import PremoveSystem
import PremoveCLI
import PremoveMenu
import Carbon.HIToolbox

// Premove's menu bar shell.
//
// Thin on purpose. Every decision about what the menu contains lives in
// `PremoveMenu.MenuBuilder`, which is pure and tested; this file turns that
// model into NSMenuItems and runs the work off the main thread.
//
// Two constraints this app inherits:
//
//   - A fresh `Environment` per action. `ReadOnlySpacesProvider` caches the
//     display -> spaces map at construction, and in a menu bar app that runs
//     for days a held one would go stale: desktops the user added after launch
//     would be invisible.
//
//   - Nothing that scans runs on the main thread. A walk sleeps through each
//     desktop transition, so on the main thread it would freeze the menu and
//     the app for the whole walk.

@MainActor
final class PremoveMenuBarApp: NSObject, NSApplicationDelegate, NSMenuDelegate {

    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    /// Non-nil while work is running. Also the menu's leading status line, and
    /// what stops a second walk being started on top of the first.
    private var busy: String?
    private var profiles: [ProfileSummary] = []
    private let hotkeys = HotkeyCenter()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu bar app: no Dock icon, no app switcher entry. Set in code rather
        // than only via LSUIElement so the binary behaves the same whether it is
        // run from the bundle or directly during development.
        NSApp.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "macwindow.on.rectangle",
                                   accessibilityDescription: "Premove")
            // Template so it inverts correctly in light and dark menu bars.
            button.image?.isTemplate = true
        }
        FileHandle.standardError.write(Data((LoginItem.diagnosis() + "\n").utf8))
        menu.delegate = self
        // Every row sets isEnabled itself (MenuBuilder decides, e.g. layouts
        // greyed while a restore runs). With AppKit's default auto-enabling,
        // a row whose target handles its action is enabled regardless.
        menu.autoenablesItems = false
        statusItem.menu = menu
        rebuildMenu()
        reregisterHotkeys()
        startAutoSave()
        startWatchingScreens()
        // After a restart, once macOS has had ~30s to reopen apps, offer the
        // save from just before it.
        let boot = SystemClock.bootTime()
        let lastSeen = UserDefaults.standard.object(forKey: Self.lastBootKey) as? Double
        if let boot { UserDefaults.standard.set(boot.timeIntervalSince1970, forKey: Self.lastBootKey) }
        if ScreenChangeOffer.isFirstLaunchSinceBoot(bootedAt: boot,
                                                    lastSeenBoot: lastSeen.map(Date.init(timeIntervalSince1970:))) {
            Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.offerAfterRestart() }
            }
        }
    }

    /// The boot time the previous launch saw, so the first launch after a
    /// restart can be told apart from a relaunch in the same boot.
    private static let lastBootKey = "lastSeenBootTime"

    private func savedLayouts() -> [LayoutCandidate] {
        let store = SnapshotStore()
        return ((try? store.listDetailed())?.names ?? []).compactMap { name -> LayoutCandidate? in
            guard let profile = try? store.load(name: name) else { return nil }
            return LayoutCandidate(name: name, fingerprint: profile.displayFingerprint, updatedAt: profile.updatedAt)
        }
    }

    private func offerAfterRestart() {
        guard offerEnabled, busy == nil, let boot = SystemClock.bootTime(),
              let now = try? DisplayTopology().currentFingerprint(),
              let offer = ScreenChangeOffer.afterRestart(now: now, bootedAt: boot, layouts: savedLayouts())
        else { return }
        present(offer)
    }

    /// Shows an offer in the corner popup with its chords live while it shows.
    private func present(_ offer: ScreenChangeOffer) {
        notePanel.moveBelowOffer()            // they share the corner
        offerPanel.setShortcuts(offerShortcuts.line)
        offerPanel.show(offer) { [weak self] chosen in
            guard let self else { return }
            self.reregisterHotkeys()          // the offer chords go away with the popup
            if let chosen { self.restore(named: chosen) }
        }
        reregisterHotkeys()                   // the offer chords while it shows
    }

    // MARK: - Offer a layout when screens change

    private static let offerKey = "offerLayoutOnScreenChange"
    private var offerEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.offerKey) as? Bool ?? true
    }
    private let offerPanel = OfferPanel()
    private let notePanel = NotePanel()
    private static let offerShortcutsKey = "offerShortcuts"
    /// The popup's two chords: ⌃⌥Y / ⌃⌥N unless changed in Popup Shortcuts….
    private var offerShortcuts: OfferShortcuts {
        get {
            guard let data = UserDefaults.standard.data(forKey: Self.offerShortcutsKey),
                  let saved = try? JSONDecoder().decode(OfferShortcuts.self, from: data) else { return .standard }
            return saved
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Self.offerShortcutsKey) }
    }
    /// The display set as last settled, and the names its displays had —
    /// the name of a display that just left is only known from here.
    private var settledDisplays: DisplayFingerprint?
    private var settledNames: [String: String] = [:]
    private var settleTimer: Timer?

    /// Not at launch: only a change from the set seen at launch asks anything.
    private func startWatchingScreens() {
        settledDisplays = try? DisplayTopology().currentFingerprint()
        settledNames = OfferPanel.screenNames()
        offerPanel.onChangeShortcuts = { [weak self] in self?.changeOfferShortcuts() }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification,
                                               object: nil)
    }

    /// AirPlay reports several changes while it settles, so wait for 3s of quiet.
    @objc private func screensChanged() {
        settleTimer?.invalidate()
        settleTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensSettled() }
        }
    }

    private func screensSettled() {
        guard let now = try? DisplayTopology().currentFingerprint() else {
            logScreens("screens changed: the display set could not be read")
            return
        }
        let names = settledNames.merging(OfferPanel.screenNames()) { _, new in new }
        let previous = settledDisplays
        settledDisplays = now
        settledNames = OfferPanel.screenNames()
        // Busy: a restore is running, and a second one cannot start on top of it.
        guard offerEnabled, busy == nil, let previous else {
            logScreens("screens changed: no offer (" + (!offerEnabled ? "offers are off" : busy != nil ? "busy" : "first look") + ")")
            return
        }
        // The same displays as last time: AirPlay keeps sending screen-change
        // notices after it connects. Measured: treating one as "no
        // offer" closed the popup a few seconds after it appeared. Leave it be.
        guard !now.sameDisplays(as: previous) else { return }
        guard let offer = ScreenChangeOffer.make(previous: previous, now: now, names: names,
                                                 layouts: savedLayouts()) else {
            logScreens("screens changed (\(now.displays.count) display(s)): no layout of yours for them")
            // A popup still up is about a set of screens that is gone.
            offerPanel.answer(restore: false)
            return
        }
        logScreens("\(offer.headline): offered \(offer.layouts.joined(separator: ", "))")
        present(offer)
    }

    /// One line per screen-change decision in `screens.log`, beside the
    /// layouts, so a popup nobody noticed can be told from one never shown.
    private func logScreens(_ text: String) {
        Self.logQueue.sync {
            let url = SnapshotStore.defaultRoot.appendingPathComponent("screens.log")
            var log = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            log += ISO8601DateFormatter().string(from: Date()) + " " + text + "\n"
            let lines = log.split(separator: "\n", omittingEmptySubsequences: true)
            if lines.count > 1000 { log = lines.suffix(800).joined(separator: "\n") + "\n" }
            try? log.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Asks for the popup's Restore chord, then its Not Now chord. Cancel on
    /// either keeps everything as it was; "Use Default" puts that one back.
    private func changeOfferShortcuts() {
        guard busy == nil else { return }
        // Every chord off while the capture box is up: pressing the current
        // ⌃⌥N there would otherwise answer the popup underneath it.
        hotkeys.unregisterAll()
        defer { reregisterHotkeys() }
        var new = offerShortcuts
        guard let yes = captureHotkey(title: "Popup shortcut: Restore", current: new.yes, clearTitle: "Use ⌃⌥Y"),
              let no = captureHotkey(title: "Popup shortcut: Not Now", current: new.no, clearTitle: "Use ⌃⌥N")
        else { return }
        if case .set(let key) = yes { new.yes = key } else { new.yes = OfferShortcuts.standard.yes }
        if case .set(let key) = no { new.no = key } else { new.no = OfferShortcuts.standard.no }
        if let problem = new.problem(layoutHotkeys: layoutHotkeys()) {
            report("Those popup shortcuts can't be used", problem, style: .warning)
            return
        }
        offerShortcuts = new
        offerPanel.setShortcuts(new.line)
    }

    private func toggleOfferOnScreenChange() {
        UserDefaults.standard.set(!offerEnabled, forKey: Self.offerKey)
        rebuildMenu()
    }

    // MARK: - Auto-save before restart

    private static let autoSaveKey = "autoSaveBeforeRestart"
    private var autoSaveEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.autoSaveKey) as? Bool ?? true
    }
    private var autoSaveTimer: Timer?
    /// Snapshots in a row judged partial; three in a row are believed.
    private var autoSaveLowRun = 0
    /// When the save at the start of a logout last succeeded.
    private var savedAsLogoutBegan: Date?
    private let autoSaveQueue = DispatchQueue(label: "premove.autosave")
    private let titleCache = TitleCache()

    /// A window-list snapshot (~100ms, no desktop switching, no Accessibility)
    /// on restart/shutdown/logout, and every 10 minutes as the safety net for a
    /// crash or a notice that never comes.
    ///
    /// Two notices, because a menu bar app is asked to quit last: by
    /// `willPowerOff` every other app and its windows are gone.
    /// It stays as the fallback, since the early notice is undocumented.
    /// `.deliverImmediately`: AppKit holds distributed notices back from an
    /// app that is not active, and Premove never is.
    private func startAutoSave() {
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(logoutBegins(_:)),
                                                            name: Notification.Name(AutoSave.logoutBeginsNotice),
                                                            object: nil, suspensionBehavior: .deliverImmediately)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(willPowerOff(_:)),
                                                          name: NSWorkspace.willPowerOffNotification, object: nil)
        autoSaveTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            self?.autoSave(periodic: true)
        }
        // Diagnostic: whether THIS app may read window titles. Without Screen
        // Recording the snapshot still has every window and frame, but titles
        // come back empty, which weakens matching and Chrome profiles.
        FileHandle.standardError.write(Data(("autosave: screen capture access "
            + "\(CGPreflightScreenCaptureAccess())\n").utf8))
        try? "screenCaptureAccess=\(CGPreflightScreenCaptureAccess()) at \(Date())\n".write(
            to: SnapshotStore.defaultRoot.appendingPathComponent("diagnostics.txt"), atomically: true, encoding: .utf8)
    }

    /// Synchronous on purpose and never delays the restart: no
    /// `.terminateLater`, because a stalled app can make macOS cancel the
    /// restart — which would block the update this exists for.
    @objc private func willPowerOff(_ note: Notification) {
        guard autoSaveEnabled else {
            logAutoSave(.powerOff, .skipped("Save Layout Before Restart is off"))
            return
        }
        guard !AutoSave.lateSaveIsRedundant(earlySavedAt: savedAsLogoutBegan, now: Date()) else {
            logAutoSave(.powerOff, .skipped("already saved as the logout began"))
            return
        }
        autoSaveQueue.sync { _ = self.saveSnapshot(.powerOff) }
    }

    /// Apps are about to be told to quit; their windows are still there.
    /// Synchronous for the same reasons as `willPowerOff`.
    @objc private func logoutBegins(_ note: Notification) {
        guard autoSaveEnabled else {
            logAutoSave(.logoutBegins, .skipped("Save Layout Before Restart is off"))
            return
        }
        let saved = autoSaveQueue.sync { self.saveSnapshot(.logoutBegins) }
        savedAsLogoutBegan = saved == nil ? nil : Date()
    }

    private func autoSave(periodic: Bool) {
        guard autoSaveEnabled else { return }
        guard busy == nil else {
            logAutoSave(.timer, .skipped("busy: \(busy ?? "")"))
            return
        }
        autoSaveQueue.async { _ = self.saveSnapshot(periodic ? .timer : .manual) }
    }

    /// Runs on `autoSaveQueue`.
    private func saveSnapshot(_ trigger: AutoSave.Trigger) -> AutoSaveOutcome? {
        let periodic = trigger == .timer
        let env = Environment()
        if periodic {
            let saved = (try? env.store.load(name: AutoSave.name))?.updatedAt
            let step = AutoSave.timerStep(
                asleepOrLocked: AutoSave.timerSkipReason(displayAsleep: SystemClock.displayAsleep(),
                                                         screenLocked: SystemClock.screenLocked()),
                protected: AutoSave.timerMustNotOverwrite(savedAt: saved, bootedAt: SystemClock.bootTime(), now: Date()))
            // Titles, files and Finder folders are read on the timer only,
            // never at shutdown: an app that is quitting can block the read.
            if step.refresh { titleCache.refreshFromVisibleDesktop() }
            if let why = step.skip {
                logAutoSave(trigger, .skipped(why))
                return nil
            }
        }
        // Every outcome is logged: without that, a `before-restart` that is
        // days old has no trace of why.
        let outcome: AutoSaveOutcome
        do {
            let snapshot = try QuickSnapshot.capture(topology: env.topology)
            outcome = try commandAutoSave(env: env, windows: titleCache.fill(snapshot.windows),
                                          fingerprint: snapshot.fingerprint,
                                          lowRunBefore: periodic ? autoSaveLowRun : 0)
        } catch {
            logAutoSave(trigger, .failed("\(error)"))
            return nil
        }
        logAutoSave(trigger, .saved(windows: outcome.windows, as: outcome.savedAs))
        if periodic { autoSaveLowRun = outcome.decision == .partial ? autoSaveLowRun + 1 : 0 }
        DispatchQueue.main.async { self.rebuildMenu() }
        return outcome
    }

    /// Appends to `autosave.log` next to the layouts; keeps the last ~2000 lines.
    nonisolated private static let logQueue = DispatchQueue(label: "premove.autosave-log")

    /// Serialised: the timer writes from `autoSaveQueue`, the power-off and
    /// busy paths from the main thread, and two read-modify-writes at once
    /// would lose a line — the very evidence the log exists for. Synchronous,
    /// so a power-off line is on disk before the app is told to quit.
    nonisolated private func logAutoSave(_ trigger: AutoSave.Trigger, _ result: AutoSave.LogResult) {
        Self.logQueue.sync { Self.appendLog(trigger, result) }
    }

    nonisolated private static func appendLog(_ trigger: AutoSave.Trigger, _ result: AutoSave.LogResult) {
        let url = SnapshotStore.defaultRoot.appendingPathComponent("autosave.log")
        let line = AutoSave.logLine(at: Date(), trigger: trigger, result: result) + "\n"
        var text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        text += line
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        if lines.count > 2000 { text = lines.suffix(1500).joined(separator: "\n") + "\n" }
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func toggleAutoSave() {
        UserDefaults.standard.set(!autoSaveEnabled, forKey: Self.autoSaveKey)
        rebuildMenu()
    }

    // MARK: - Menu construction

    /// Re-read on every open. Permission can be granted while the app is
    /// running, and profiles can be written by the CLI behind its back; a menu
    /// built once at launch would go quietly stale.
    func menuWillOpen(_ menu: NSMenu) { rebuildMenu() }

    private func loadProfiles() -> [ProfileSummary] {
        let store = SnapshotStore()
        guard let listing = try? store.listDetailed() else { return [] }
        let numbering = CGSSPI.desktopNumbering()
        let screenNames = OfferPanel.screenNames()
        return listing.names.compactMap { name in
            guard let profile = try? store.load(name: name) else { return nil }
            let desktops = Set(profile.windows.compactMap(\.spaceOrdinalOnDisplay)).count
            return ProfileSummary(name: name, windows: profile.windows.count, desktops: desktops,
                                  hotkey: profile.hotkey?.displayString,
                                  parts: LayoutParts(profile: profile, numbering: numbering, screenNames: screenNames))
        }
    }

    private func rebuildMenu() {
        if busy == nil { profiles = loadProfiles() }
        let model = MenuBuilder.build(profiles: profiles,
                                      hasAccessibility: AXWindowSource.hasAccessibilityPermission(prompt: false),
                                      busy: busy,
                                      launchAtLogin: LoginItem.state(),
                                      autoSave: autoSaveEnabled,
                                      screenRecording: CGPreflightScreenCaptureAccess(),
                                      offerOnScreenChange: offerEnabled,
                                      tidyHome: SnapshotStore().loadTidyHome())
        menu.removeAllItems()
        for item in model.items { menu.addItem(menuItem(for: item)) }
    }

    private func menuItem(for item: MenuItem) -> NSMenuItem {
        switch item {
        case .submenu(let title, let items):
            let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let nested = NSMenu(title: title)
            nested.autoenablesItems = false
            for child in items { nested.addItem(menuItem(for: child)) }
            entry.submenu = nested
            return entry

        case .separator:
            return .separator()

        case .info(let text):
            let entry = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            entry.isEnabled = false
            return entry

        case .profile(let summary, let enabled):
            let entry = NSMenuItem(title: summary.name,
                                   action: #selector(restoreProfile(_:)), keyEquivalent: "")
            entry.target = self
            entry.isEnabled = enabled
            entry.representedObject = summary.name
            entry.toolTip = "Restore \(summary.name) — \(summary.subtitle)"
            // The counts are what tell one layout from another; an attributed
            // subtitle keeps them visible without a second click.
            entry.attributedTitle = twoLineTitle(summary.name, summary.subtitle, enabled: enabled)
            return entry

        case .action(let kind, let title, let enabled):
            let entry = NSMenuItem(title: title, action: #selector(runAction(_:)),
                                   keyEquivalent: kind == .quit ? "q" : "")
            entry.target = self
            entry.representedObject = kind
            entry.isEnabled = enabled
            return entry

        case .toggle(let kind, let title, let isOn, let enabled):
            let entry = NSMenuItem(title: title, action: #selector(runAction(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = kind
            entry.isEnabled = enabled
            entry.state = isOn ? .on : .off
            return entry
        }
    }

    private func twoLineTitle(_ title: String, _ subtitle: String, enabled: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString(
            string: title,
            attributes: [.font: NSFont.menuFont(ofSize: 0),
                         .foregroundColor: enabled ? NSColor.labelColor : NSColor.disabledControlTextColor])
        result.append(NSAttributedString(
            string: "\n" + subtitle,
            attributes: [.font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
                         .foregroundColor: NSColor.secondaryLabelColor]))
        return result
    }

    @objc private func runAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? MenuAction else { return }
        switch action {
        case .record: recordLayout()
        case .tidy: tidyWindows()
        case .undo: undoRestore()
        case .update(let name): if confirmReplace(name) { record(name) }
        case .restoreOnly(let name, let selection): restoreOnly(name, selection)
        case .setHotkey(let name): setHotkey(name)
        case .useAsTidyHome(let name): useAsTidyHome(name)
        case .verify(let name): verifyLayout(name)
        case .deleteLayout(let name): deleteLayout(name)
        case .setTidyHotkey: setTidyHotkey()
        case .toggleAutoSave: toggleAutoSave()
        case .toggleOfferOnScreenChange: toggleOfferOnScreenChange()
        case .setOfferShortcuts: changeOfferShortcuts()
        case .openScreenRecordingSettings: openScreenRecordingSettings()
        case .openAccessibilitySettings: openAccessibilitySettings()
        case .revealProfiles: revealProfiles()
        case .toggleLaunchAtLogin: toggleLaunchAtLogin()
        case .openLoginItemsSettings: openLoginItemsSettings()
        case .quit: quit()
        }
    }

    // MARK: - Running work

    /// Runs `work` off the main thread with the menu showing `label`, then
    /// reports. Every path clears `busy` — a stuck busy flag would leave the app
    /// permanently refusing to do anything, with no way back but a relaunch.
    /// The result goes in a corner note, not a box to click away; the box opens
    /// only from its Details button.
    private func runWork(_ label: String, _ work: @escaping @Sendable () throws -> ResultNote) {
        guard busy == nil else { return }
        busy = label
        // Both sit in the top right corner, where a Chrome window full of
        // tabs is pressed: a press would land on one of their buttons.
        notePanel.close()
        offerPanel.answer(restore: false)
        rebuildMenu()
        DispatchQueue.global(qos: .userInitiated).async {
            let note: ResultNote
            do { note = try work() } catch { note = .failure(doing: label, error: "\(error)") }
            DispatchQueue.main.async {
                self.busy = nil
                self.rebuildMenu()
                self.notePanel.show(note, below: self.offerPanel.isShowing) { details in
                    self.report(note.headline, details, style: .informational)
                }
            }
        }
    }

    private func report(_ title: String, _ message: String, style: NSAlert.Style) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        // NSAlert grows with its text and never scrolls, so a long restore
        // report pushed the OK button off the bottom of the screen. Past a
        // few lines the detail goes in a fixed-height scroll view instead.
        let lines = message.split(separator: "\n", omittingEmptySubsequences: false).count
        if lines > 8 || message.count > 600 {
            alert.accessoryView = Self.scrollingText(message)
        } else {
            alert.informativeText = message
        }
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// Read-only, selectable text in a box capped at 300pt tall.
    private static func scrollingText(_ text: String) -> NSScrollView {
        let size = NSSize(width: 460, height: 300)
        let scroll = NSScrollView(frame: NSRect(origin: .zero, size: size))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let view = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        view.isEditable = false
        view.isSelectable = true
        view.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        view.textContainerInset = NSSize(width: 4, height: 4)
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.string = text
        scroll.documentView = view
        return scroll
    }

    // MARK: - Hotkeys

    /// Re-registers every profile's shortcut from scratch.
    ///
    /// Replace rather than patch: a profile renamed, deleted or re-assigned
    /// would otherwise leave its old chord live, and the user would keep
    /// triggering a layout they thought they had changed.
    private func layoutHotkeys() -> [String: Hotkey] {
        let store = SnapshotStore()
        var assignments: [String: Hotkey] = [:]
        if let listing = try? store.listDetailed() {
            for name in listing.names {
                if let profile = try? store.load(name: name), let hotkey = profile.hotkey {
                    assignments[name] = hotkey
                }
            }
        }
        return assignments
    }

    private func reregisterHotkeys() {
        var assignments = layoutHotkeys()
        if let tidy = tidyHotkey { assignments[Self.tidyHotkeyName] = tidy }
        let shortcuts = offerShortcuts
        let all = ScreenChangeOffer.hotkeyAssignments(layouts: assignments, offerShowing: offerPanel.isShowing,
                                                      shortcuts: shortcuts)
        let failures = hotkeys.register(all) { [weak self] name in
            guard let self else { return }
            switch name {
            case ScreenChangeOffer.yesKey: self.offerPanel.answer(restore: true)
            case ScreenChangeOffer.noKey: self.offerPanel.answer(restore: false)
            case Self.tidyHotkeyName: self.tidyWindows()
            default: self.restore(named: name)
            }
        }
        // The popup's own chords are reported IN the popup, with Change… —
        // never a center alert, which the popup is there to replace.
        let refused = Set(failures.map(\.profile))
        if offerPanel.isShowing {
            if let conflict = shortcuts.conflictLine(refused: refused) {
                offerPanel.showConflict(conflict)
            } else {
                offerPanel.setShortcuts(shortcuts.line)
            }
        }
        // Surfaced, not swallowed. A shortcut that silently never fires is
        // indistinguishable from a broken app, and the usual cause — another
        // app already owns the chord — is invisible from inside this one.
        let layoutFailures = failures.filter {
            $0.profile != ScreenChangeOffer.yesKey && $0.profile != ScreenChangeOffer.noKey
        }
        guard !layoutFailures.isEmpty else { return }
        report("Some shortcuts could not be registered",
               layoutFailures.map { failure in
                   let name = failure.profile == Self.tidyHotkeyName ? "Tidy Windows" : failure.profile
                   return "• \(name): \(failure.reason)"
               }.joined(separator: "\n"),
               style: .warning)
    }

    private func setHotkey(_ name: String) {
        let store = SnapshotStore()
        guard var profile = try? store.load(name: name) else { return }

        guard let outcome = captureHotkey(title: "Shortcut for “\(name)”", current: profile.hotkey,
                                          clearTitle: "Remove Shortcut") else { return }
        switch outcome {
        case .clear:
            profile.hotkey = nil
        case .set(let hotkey):
            guard hotkey.isValid else {
                report("Not a usable shortcut",
                       "\(hotkey.displayString) has no ⌃, ⌥ or ⌘. Without one it would take that "
                     + "key away from every app on the machine.", style: .warning)
                return
            }
            var existing: [String: Hotkey] = [:]
            if let listing = try? store.listDetailed() {
                for other in listing.names {
                    if let loaded = try? store.load(name: other), let key = loaded.hotkey {
                        existing[other] = key
                    }
                }
            }
            if let tidy = tidyHotkey { existing[Self.tidyHotkeyName] = tidy }
            if let clash = HotkeyAssignment.conflict(of: hotkey, assignedTo: name, existing: existing) {
                report("Shortcut already in use",
                       "\(hotkey.displayString) is assigned to “\(clash == Self.tidyHotkeyName ? "Tidy Windows" : clash)”. The system gives a chord to "
                     + "whoever registers it first, so one of them would silently never fire.",
                       style: .warning)
                return
            }
            profile.hotkey = hotkey
        }

        profile.updatedAt = Date()
        do { try store.save(profile) } catch {
            report("Could not save the shortcut", "\(error)", style: .warning)
            return
        }
        reregisterHotkeys()
        rebuildMenu()
    }

    private func setTidyHotkey() {
        guard let outcome = captureHotkey(title: "Shortcut for Tidy Windows", current: tidyHotkey,
                                          clearTitle: "Remove Shortcut") else { return }
        switch outcome {
        case .clear:
            tidyHotkey = nil
        case .set(let hotkey):
            guard hotkey.isValid else {
                report("Not a usable shortcut",
                       "\(hotkey.displayString) has no ⌃, ⌥ or ⌘. Without one it would take that "
                     + "key away from every app on the machine.", style: .warning)
                return
            }
            if let clash = HotkeyAssignment.conflict(of: hotkey, assignedTo: Self.tidyHotkeyName,
                                                     existing: layoutHotkeys()) {
                report("Shortcut already in use",
                       "\(hotkey.displayString) is assigned to “\(clash)”. The system gives a chord to "
                     + "whoever registers it first, so one of them would silently never fire.", style: .warning)
                return
            }
            tidyHotkey = hotkey
        }
        reregisterHotkeys()
        rebuildMenu()
    }

    private enum HotkeyOutcome { case set(Hotkey), clear }

    private func captureHotkey(title: String, current: Hotkey?, clearTitle: String) -> HotkeyOutcome? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "Press the key combination you want. It must include ⌃, ⌥ or ⌘."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: current == nil ? "Cancel" : clearTitle)
        if current != nil { alert.addButton(withTitle: "Cancel") }

        let capture = HotkeyCaptureView(frame: NSRect(x: 0, y: 0, width: 260, height: 44))
        capture.captured = current
        alert.accessoryView = capture
        alert.window.initialFirstResponder = capture
        NSApp.activate(ignoringOtherApps: true)

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            guard let captured = capture.captured else { return nil }
            return .set(captured)
        case .alertSecondButtonReturn:
            return current == nil ? nil : .clear
        default:
            return nil
        }
    }

    // MARK: - Actions

    private func recordLayout() {
        guard let name = askForText(title: "Save New Layout",
                                    message: "Every window on every desktop is saved. If one is in full "
                                           + "screen, Premove takes it out, switches through your desktops, "
                                           + "and puts it back.",
                                    placeholder: "Layout name") else { return }
        // Typing a name that is already saved must not replace it without a
        // word. Ask, the same way Update… does.
        if profiles.contains(where: { $0.name == name }) {
            guard confirmReplace(name) else { return }
        }
        record(name)
    }

    private func confirmReplace(_ name: String) -> Bool {
        let hotkey = (try? SnapshotStore().load(name: name))?.hotkey
        let confirm = NSAlert()
        confirm.messageText = "Replace “\(name)” with your windows as they are now?"
        confirm.informativeText = "Every desktop is captured again. "
            + (hotkey.map { "Its shortcut \($0.displayString) stays. " } ?? "")
            + "The old version can’t be brought back."
        confirm.addButton(withTitle: "Replace")
        confirm.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return confirm.runModal() == .alertFirstButtonReturn
    }

    private func record(_ name: String) {
        let existed = profiles.contains { $0.name == name }
        runWork("Recording “\(name)”…") {
            // A fresh Environment: see the top of this file.
            let env = Environment()
            try commandRecord(name: name, env: env)
            let profile = try env.store.load(name: name)
            let desktops = Set(profile.windows.compactMap(\.spaceOrdinalOnDisplay)).count
            return .recorded(name: name, replaced: existed, windows: profile.windows.count, desktops: desktops)
        }
    }

    @objc private func restoreProfile(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        restore(named: name)
    }

    /// Shared by the menu item and the global shortcut, so a hotkey restore is
    /// the same operation as a clicked one — including writing the undo buffer.
    private func restore(named name: String) {
        runWork("Restoring “\(name)”…") {
            .outcome(try commandRestore(name: name, env: Environment()), about: "Layout “\(name)”.")
        }
    }

    // MARK: - Restore Only and Tidy

    private func restoreOnly(_ name: String, _ selection: RestoreSelection) {
        runWork("Restoring part of “\(name)”…") {
            .outcome(try commandRestoreOnly(name: name, selection: selection, env: Environment()),
                     about: "Part of “\(name)”.")
        }
    }

    private func tidyWindows() {
        runWork("Tidying…") {
            let home = SnapshotStore().loadTidyHome().map { "Layout “\($0)”." }
            return .outcome(try commandTidy(env: Environment()), about: home)
        }
    }

    private func useAsTidyHome(_ name: String) {
        do { try SnapshotStore().saveTidyHome(name) } catch {
            report("Could not save the home layout", "\(error)", style: .warning)
            return
        }
        rebuildMenu()
    }

    /// The Tidy shortcut is not a layout's, so it lives in the defaults and is
    /// registered under a name no layout file can have.
    static let tidyHotkeyKey = "tidyHotkey"
    static let tidyHotkeyName = "\u{0}tidy"

    private var tidyHotkey: Hotkey? {
        get {
            guard let data = UserDefaults.standard.data(forKey: Self.tidyHotkeyKey) else { return nil }
            return try? JSONDecoder().decode(Hotkey.self, from: data)
        }
        set {
            UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.tidyHotkeyKey)
        }
    }

    private func undoRestore() {
        runWork("Undoing…") { .outcome(try commandUndo(env: Environment())) }
    }

    private func verifyLayout(_ name: String) {
        runWork("Checking “\(name)”…") {
            .check(name: name, rows: try commandVerify(name: name, env: Environment()))
        }
    }

    private func openAccessibilitySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    private func toggleLaunchAtLogin() {
        // What the user asked for is the OPPOSITE of what launchd currently
        // reports, not the opposite of a tick drawn earlier — the menu can have
        // been built before the user changed it in System Settings.
        let wanted = LoginItem.state() != .on
        let result = LoginItem.set(wanted)
        rebuildMenu()
        if let problem = result.problem {
            report("Launch at Login", problem, style: .warning)
        }
    }

    private func openLoginItemsSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!
        NSWorkspace.shared.open(url)
    }

    private func deleteLayout(_ name: String) {
        let store = SnapshotStore()
        let hotkey = (try? store.load(name: name))?.hotkey
        let confirm = NSAlert()
        confirm.messageText = "Move “\(name)” to the Trash?"
        confirm.informativeText = (hotkey.map { "Its shortcut \($0.displayString) will stop working. " } ?? "")
            + "You can get it back from the Trash."
        confirm.addButton(withTitle: "Move to Trash")
        confirm.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        do {
            try store.delete(name: name)
        } catch {
            report("Could not delete “\(name)”", "\(error)", style: .warning)
            return
        }
        // The shortcut lived in the file; without this it would stay live and
        // fire a restore of a layout that no longer exists.
        reregisterHotkeys()
        rebuildMenu()
    }

    private func revealProfiles() {
        let directory = SnapshotStore.defaultRoot.appendingPathComponent("profiles")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: directory.path)
    }

    private func quit() { NSApp.terminate(nil) }

    // MARK: - Small dialogs

    private func askForText(title: String, message: String, placeholder: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = placeholder
        alert.accessoryView = field
        // Without this the text field is not first responder and the user has to
        // click it before typing.
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}

let app = NSApplication.shared
let delegate = PremoveMenuBarApp()
app.delegate = delegate
app.run()
