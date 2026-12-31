import Foundation
import AppKit
import ApplicationServices
import PremoveKit

public struct WorkspaceLauncher: AppLauncher {
    public init() {}

    public func runningBundleIDs() -> Set<String> {
        Set(RunningApps.regular().compactMap(\.bundleIdentifier))
    }

    public func launch(bundleID: String) throws {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            throw LaunchError.notInstalled(bundleID)
        }
        let configuration = NSWorkspace.OpenConfiguration()
        // Launching without stealing focus: a restore that yanks the frontmost
        // app around while it works is worse than one that takes a moment.
        configuration.activates = false
        let semaphore = DispatchSemaphore(value: 0)
        let box = ErrorBox()
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            box.error = error
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + 20) == .timedOut {
            throw LaunchError.timedOut(bundleID)
        }
        if let error = box.error { throw error }

        // The completion handler firing without an error does NOT mean the app
        // is in `runningApplications` yet — measured: launching Chess returned
        // cleanly while `runningBundleIDs()` still did not contain it, so a
        // caller checking immediately saw a launch that had "failed". Poll for
        // it to actually appear.
        // The appearance check must NOT go through
        // `NSWorkspace.shared.runningApplications`.
        //
        // That collection is kept current by workspace notifications delivered
        // on the MAIN thread's run loop. Measured twice: Calculator, then
        // Dictionary, each launched cleanly and was genuinely running — visible
        // in `ps`, and a freshly spawned process saw it as `.regular` in
        // `runningApplications` immediately — while the launching process still
        // did not see it after ten seconds, first with `usleep` polling and
        // then with `RunLoop.current` pumping (useless off the main thread).
        // `NSRunningApplication.runningApplications(withBundleIdentifier:)`
        // queries afresh and does not depend on that delivery.
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if !RunningApps.matching(bundleID: bundleID).isEmpty { return }
            usleep(150_000)
        }
        throw LaunchError.didNotAppear(bundleID)
    }

    public func openNewWindow(bundleID: String, folder: String?, title: String? = nil) throws {
        if bundleID == FinderFolders.bundleID, let folder, let url = URL(string: folder), url.isFileURL,
           FileManager.default.fileExists(atPath: url.path) {
            try openFinderWindow(folder: url.path)
            return
        }
        // File → Open Recent first when the title names one of its items: it
        // reopens THAT vault or document. Measured: Obsidian's New
        // Window (shown only while a vault window is focused) opened a new tab
        // of the vault in front, not the recorded one. No Open Recent, or no
        // item named in the title: New Window, as before.
        if let title, !title.isEmpty {
            do {
                _ = try NewWindowOpener.openRecent(bundleID: bundleID, title: title)
                return
            } catch let recent as NewWindowOpener.Failure where recent.noMenuItem || recent.noMatch {
                // fall through to New Window
            }
        }
        do {
            _ = try NewWindowOpener.open(bundleID: bundleID, timeout: 3)
        } catch let failure as NewWindowOpener.Failure where failure.noMenuItem {
            throw NewWindowUnavailable(appName: failure.appName)
        }
    }

    /// A new Finder window on `folder`, confirmed by its window appearing.
    func openFinderWindow(folder: String) throws {
        guard let finder = RunningApps.matching(bundleID: FinderFolders.bundleID).first else {
            throw ReopenError("Finder is not running")
        }
        let output = try AppleScriptRunner.run(FinderFolders.newWindowScript(path: folder), timeout: 6)
        guard let id = UInt32(output) else { throw ReopenError("Finder did not say which window it opened (\(output))") }
        for _ in 0..<40 {
            if NewWindowOpener.windowIDs(pid: finder.processIdentifier).contains(id) { return }
            usleep(50_000)
        }
        throw ReopenError("Finder reported window \(id) for \(folder) but it never appeared")
    }

    /// Hide, never quit. Quitting an app can destroy unsaved work, and a
    /// layout tool that can do that is not one people will run.
    public func hide(bundleID: String) throws {
        try setHidden(true, bundleID: bundleID)
    }

    public func unhide(bundleID: String) throws {
        try setHidden(false, bundleID: bundleID)
    }

    /// Asks, then CHECKS — because the answer these calls return is not about
    /// whether they worked.
    ///
    /// Measured: `NSRunningApplication.hide()` returned false and the app hid;
    /// `unhide()` returned false and the app unhid. The rule for void-returning
    /// SPI — confirm by reading state back — applies to these too.
    ///
    /// `isHidden` is the only thing trusted here, and it is read from a fresh
    /// query: `NSWorkspace.shared.runningApplications` is refreshed by main
    /// thread notifications this process may never pump, which is already
    /// documented above for launching.
    private func setHidden(_ wanted: Bool, bundleID: String) throws {
        let apps = RunningApps.matching(bundleID: bundleID)
        guard !apps.isEmpty else { throw HideError.notRunning(bundleID) }

        for app in apps { _ = wanted ? app.hide() : app.unhide() }
        if settled(wanted, bundleID: bundleID) { return }

        // Accessibility is what System Events uses, and it unhid all four apps
        // in the live failure. Tried second because it needs the permission and
        // the AppKit call usually works.
        for app in apps {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetAttributeValue(element, kAXHiddenAttribute as CFString,
                                         (wanted ? kCFBooleanTrue : kCFBooleanFalse))
        }
        if settled(wanted, bundleID: bundleID) { return }

        throw HideError.refused(bundleID: bundleID, wantedHidden: wanted)
    }

    /// Polls rather than sleeping a fixed time: hiding is animated, and a fixed
    /// wait is either a wrong answer or wasted seconds.
    private func settled(_ wanted: Bool, bundleID: String) -> Bool {
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
            let apps = RunningApps.matching(bundleID: bundleID)
            if !apps.isEmpty, apps.allSatisfy({ $0.isHidden == wanted }) { return true }
            usleep(100_000)
        }
        return false
    }

    public enum HideError: Error, CustomStringConvertible {
        case notRunning(String)
        case refused(bundleID: String, wantedHidden: Bool)
        public var description: String {
            switch self {
            case .notRunning(let id): return "\(id) is not running."
            case .refused(let id, let wantedHidden):
                return "\(id) is still \(wantedHidden ? "visible" : "hidden") after both "
                     + "AppKit and Accessibility were asked to change it."
            }
        }
    }

    private final class ErrorBox: @unchecked Sendable { var error: Error? }

    public enum LaunchError: Error, CustomStringConvertible {
        case notInstalled(String)
        case timedOut(String)
        case didNotAppear(String)
        public var description: String {
            switch self {
            case .notInstalled(let id): return "\(id) is not installed."
            case .timedOut(let id): return "\(id) did not finish launching within 20s."
            case .didNotAppear(let id): return "\(id) launched without error but never appeared in the running application list."
            }
        }
    }
}

// MARK: - Chrome profiles

extension WorkspaceLauncher {
    /// Opens a window in the Chrome profile called `name` by choosing it from
    /// Chrome's own Profiles menu — what a person does — through Accessibility.
    ///
    /// Not `--profile-directory`: that needs the profile's folder name, which
    /// lives in Chrome's Local State file, and macOS refuses access to another
    /// app's data ("Operation not permitted", measured). The menu lists profiles
    /// by the same name Chrome puts at the end of every window title.
    /// Signing in is never attempted: only profiles already set up are opened.
    public func openChromeProfile(_ name: String) throws {
        let bundleID = ChromeProfiles.bundleID
        if RunningApps.matching(bundleID: bundleID).isEmpty { try launch(bundleID: bundleID) }
        guard let app = RunningApps.matching(bundleID: bundleID).first else {
            throw ChromeProfileError("Chrome did not start")
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        // A just-launched Chrome builds its menu bar a moment after it appears.
        var item: AXUIElement?
        var names: [String] = []
        for _ in 0..<60 {
            (item, names) = Self.profileMenuItem(named: name, in: root)
            if item != nil || !names.isEmpty { break }
            usleep(250_000)
        }
        guard let item else {
            throw ChromeProfileError(names.isEmpty
                ? "Chrome's Profiles menu could not be read"
                : "no profile called “\(name)” in Chrome's Profiles menu (it has: \(names.joined(separator: ", ")))")
        }
        let before = Self.chromeWindowCount(pid: app.processIdentifier)
        guard AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else {
            throw ChromeProfileError("Chrome refused the Profiles menu choice")
        }
        // Confirmed by a new window appearing, not by the press succeeding.
        for _ in 0..<40 {
            usleep(250_000)
            if Self.chromeWindowCount(pid: app.processIdentifier) > before { return }
        }
        throw ChromeProfileError("chose “\(name)” but no new Chrome window appeared within 10s")
    }

    static func profileMenuItem(named name: String, in root: AXUIElement) -> (AXUIElement?, [String]) {
        func children(_ e: AXUIElement) -> [AXUIElement] {
            var value: AnyObject?
            guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
            return (value as? [AXUIElement]) ?? []
        }
        var barValue: AnyObject?
        guard AXUIElementCopyAttributeValue(root, kAXMenuBarAttribute as CFString, &barValue) == .success,
              let barValue, CFGetTypeID(barValue) == AXUIElementGetTypeID() else { return (nil, []) }
        let bar = barValue as! AXUIElement
        guard let profiles = children(bar).first(where: {
            AXWindowSource.stringAttribute($0, kAXTitleAttribute as String) == "Profiles"
        }) else { return (nil, []) }
        let items = children(profiles).flatMap(children)
        let named = items.compactMap { item -> (String, AXUIElement)? in
            guard let title = AXWindowSource.stringAttribute(item, kAXTitleAttribute as String),
                  !title.isEmpty, !title.hasSuffix("…") else { return nil }
            return (title, item)
        }
        return (named.first { $0.0 == name }?.1, named.map(\.0))
    }

    /// Window-sized Chrome windows on every desktop.
    /// Opens a recorded window's file in its app, without stealing focus, and
    /// returns once the app shows one more window than before. Throws, rather
    /// than reporting success, when the file is gone or no window appears.
    public func openDocument(_ url: URL, bundleID: String) throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ReopenError("\(url.lastPathComponent) was moved or deleted")
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            throw LaunchError.notInstalled(bundleID)
        }
        let before = RunningApps.matching(bundleID: bundleID).first
            .map { Self.chromeWindowCount(pid: $0.processIdentifier) } ?? 0
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        let semaphore = DispatchSemaphore(value: 0)
        let box = ErrorBox()
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration) { _, error in
            box.error = error
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + 20) == .timedOut { throw LaunchError.timedOut(bundleID) }
        if let error = box.error { throw error }
        // Xcode can take several seconds to open a project; confirmed by a
        // window appearing, never by the open call returning.
        for _ in 0..<80 {
            usleep(250_000)
            if let app = RunningApps.matching(bundleID: bundleID).first,
               Self.chromeWindowCount(pid: app.processIdentifier) > before { return }
        }
        throw ReopenError("opened \(url.lastPathComponent) but no new window appeared within 20s")
    }

    /// Window-sized, normal-layer windows of `pid` on every desktop. (Named
    /// for its first use; it counts any app's windows.)
    static func chromeWindowCount(pid: pid_t) -> Int {
        let all = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                   as? [[String: Any]]) ?? []
        return all.filter { window in
            guard (window[kCGWindowOwnerPID as String] as? Int32) == pid,
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let b = window[kCGWindowBounds as String] as? [String: Double] else { return false }
            return TearOff.isWindowSized(width: b["Width"] ?? 0, height: b["Height"] ?? 0)
        }.count
    }
}

public struct ReopenError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

public struct ChromeProfileError: Error, CustomStringConvertible {
    public let description: String
    init(_ description: String) { self.description = description }
}
