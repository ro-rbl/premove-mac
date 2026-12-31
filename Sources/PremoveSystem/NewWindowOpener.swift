import Foundation
import AppKit
import ApplicationServices
import PremoveKit

/// Opens one more ordinary window of a running app by pressing its own New
/// Window menu item through Accessibility, and confirms it by a new window
/// appearing — never by the press succeeding.
public enum NewWindowOpener {
    public struct Opened: Sendable {
        public let windowID: UInt32
        public let seconds: Double
        public let menuItem: String
    }

    public struct Failure: Error, CustomStringConvertible {
        public let description: String
        public var noMenuItem = false
        /// Open Recent exists but no item is named in the window's title.
        public var noMatch = false
        public var appName = ""
        init(_ description: String) { self.description = description }
    }

    /// The app's New Window item and its title, if it has one. An item with a
    /// submenu resolves to that submenu's first enabled item.
    public static func menuItem(pid: pid_t) -> (element: AXUIElement, title: String)? {
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 1.0)
        guard let bar = element(root, kAXMenuBarAttribute) else { return nil }
        var candidates: [(AXUIElement, NewWindowMenu.Item, AXUIElement?)] = []
        // Top-level menus (File, Shell, Window…) → their menu → its items.
        for top in children(bar) {
            for menu in children(top) {
                for item in children(menu) {
                    guard let title = AXWindowSource.stringAttribute(item, kAXTitleAttribute as String),
                          !title.isEmpty else { continue }
                    let enabled = AXWindowSource.boolAttribute(item, kAXEnabledAttribute as String) ?? false
                    let sub = children(item).first.flatMap { submenu in
                        children(submenu).first {
                            AXWindowSource.boolAttribute($0, kAXEnabledAttribute as String) == true
                        }
                    }
                    candidates.append((item, NewWindowMenu.Item(title: title, enabled: enabled,
                                                                 hasSubmenu: !children(item).isEmpty), sub))
                }
            }
        }
        guard let index = NewWindowMenu.choose(candidates.map(\.1)) else { return nil }
        let (item, info, sub) = candidates[index]
        if info.hasSubmenu {
            guard let sub else { return nil }
            let subTitle = AXWindowSource.stringAttribute(sub, kAXTitleAttribute as String) ?? "?"
            return (sub, "\(info.title) → \(subTitle)")
        }
        return (item, info.title)
    }

    /// Presses New Window in the running app and waits for the new window.
    public static func open(bundleID: String, timeout: Double = 3) throws -> Opened {
        guard let app = RunningApps.matching(bundleID: bundleID).first else {
            throw Failure("\(bundleID) is not running")
        }
        let pid = app.processIdentifier
        guard let (item, title) = menuItem(pid: pid) else {
            var failure = Failure("\(app.localizedName ?? bundleID) has no New Window menu item")
            failure.noMenuItem = true
            failure.appName = app.localizedName ?? bundleID
            throw failure
        }
        let before = windowIDs(pid: pid)
        let start = Date()
        let pressed = AXUIElementPerformAction(item, kAXPressAction as CFString)
        guard pressed == .success else {
            throw Failure("\(app.localizedName ?? bundleID) refused “\(title)” (AX \(pressed.rawValue))")
        }
        while Date().timeIntervalSince(start) < timeout {
            if let id = windowIDs(pid: pid).subtracting(before).min() {
                return Opened(windowID: id, seconds: Date().timeIntervalSince(start), menuItem: title)
            }
            usleep(50_000)
        }
        throw Failure("pressed “\(title)” in \(app.localizedName ?? bundleID) but no new window "
                    + "appeared within \(Int(timeout))s")
    }

    /// Reopens a window from File → Open Recent: the item `OpenRecentMenu`
    /// picks from the window's title, pressed, then confirmed by a new window
    /// appearing. Throws with `noMenuItem` when the app has no Open Recent,
    /// `noMatch` when no item is named in the title. Measured: Obsidian's vault
    /// window appeared 2.6s after its item was chosen.
    public static func openRecent(bundleID: String, title: String, timeout: Double = 6) throws -> Opened {
        guard let app = RunningApps.matching(bundleID: bundleID).first else {
            throw Failure("\(bundleID) is not running")
        }
        let pid = app.processIdentifier
        let name = app.localizedName ?? bundleID
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 1.0)
        var recent: [(element: AXUIElement, title: String)]?
        if let bar = element(root, kAXMenuBarAttribute) {
            search: for top in children(bar) {
                for menu in children(top) {
                    for item in children(menu)
                    where AXWindowSource.stringAttribute(item, kAXTitleAttribute as String) == "Open Recent" {
                        recent = children(item).first.map { submenu in
                            children(submenu).compactMap { entry in
                                AXWindowSource.stringAttribute(entry, kAXTitleAttribute as String).map { (entry, $0) }
                            }
                        } ?? []
                        break search
                    }
                }
            }
        }
        guard let recent else {
            var failure = Failure("\(name) has no New Window or Open Recent menu item")
            failure.noMenuItem = true
            failure.appName = name
            throw failure
        }
        guard let index = OpenRecentMenu.choose(title: title, items: recent.map(\.title)) else {
            var failure = Failure("no item in \(name)'s Open Recent is named in “\(title)”")
            failure.noMatch = true
            throw failure
        }
        let before = windowIDs(pid: pid)
        let start = Date()
        let pressed = AXUIElementPerformAction(recent[index].element, kAXPressAction as CFString)
        guard pressed == .success else {
            throw Failure("\(name) refused Open Recent → “\(recent[index].title)” (AX \(pressed.rawValue))")
        }
        while Date().timeIntervalSince(start) < timeout {
            if let id = windowIDs(pid: pid).subtracting(before).min() {
                return Opened(windowID: id, seconds: Date().timeIntervalSince(start),
                              menuItem: "Open Recent → \(recent[index].title)")
            }
            usleep(50_000)
        }
        throw Failure("chose Open Recent → “\(recent[index].title)” in \(name) but no new window appeared "
                    + "within \(Int(timeout))s (is that vault's window already open?)")
    }

    /// Window-sized, normal-layer windows of `pid` on every desktop.
    public static func windowIDs(pid: pid_t) -> Set<UInt32> {
        let all = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                   as? [[String: Any]]) ?? []
        return Set(all.compactMap { window -> UInt32? in
            guard (window[kCGWindowOwnerPID as String] as? Int32) == pid,
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let b = window[kCGWindowBounds as String] as? [String: Double],
                  TearOff.isWindowSized(width: b["Width"] ?? 0, height: b["Height"] ?? 0) else { return nil }
            return (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        })
    }

    private static func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(parent, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func children(_ parent: AXUIElement) -> [AXUIElement] {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(parent, kAXChildrenAttribute as CFString, &value) == .success else {
            return []
        }
        return (value as? [AXUIElement]) ?? []
    }
}
