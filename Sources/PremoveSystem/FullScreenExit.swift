import Foundation
import AppKit
import ApplicationServices
import PremoveKit

/// Takes windows out of full screen so the desktop walk can see them.
///
/// A full-screen window lives on a space of its own (type 4) that the walk
/// never visits (visiting them would change what a desktop number means).
/// Measured: a TextEdit window put into full screen vanished
/// from the next record. So before a scan, each full-screen space is visited
/// and its windows brought out — by Accessibility's own AXFullScreen first,
/// then Esc (many apps leave full screen on it), then
/// control-command-F. Every key carries Premove's marker, so its own Esc is
/// never taken for the user's.
enum FullScreenExit {
    /// Which windows sit on each full-screen space, over plain values.
    /// Exactly that space: a window on every desktop is not a full-screen one.
    static func plan(fullScreenSpaces: [UInt64], membership: [UInt32: [UInt64]]) -> [UInt64: [UInt32]] {
        var out: [UInt64: [UInt32]] = [:]
        for space in fullScreenSpaces {
            let ids = membership.filter { $0.value == [space] }.map(\.key).sorted()
            if !ids.isEmpty { out[space] = ids }
        }
        return out
    }

    /// Which of the planned windows to take out: only those on screen once
    /// their full-screen space is showing. Read AFTER the jump: from the user's
    /// own desktop a real full-screen window reports off screen too.
    ///
    /// Fusion keeps hidden 250pt-wide panels
    /// (`onscreen false`) that CGS can list on its full-screen space. Without
    /// this they were "taken out" with the main window, forced a walk, and
    /// could not be put back ("no handle"). A hidden window is not shown in full screen, so it
    /// is neither taken out nor a failure.
    static func visible(_ ids: [UInt32], onScreen: Set<UInt32>) -> [UInt32] {
        ids.filter { onScreen.contains($0) }
    }

    /// Where a window stands after an attempt to take it out of `space`.
    enum Verdict: Equatable {
        /// Off the full-screen space and on a desktop of any display.
        case exited
        /// On no space at all (hidden or closed): neither out nor a failure.
        case gone
        /// Still on the full-screen space, or somewhere that is not a desktop.
        case stuck
    }

    /// Pure. `now` is the window's spaces; `desktops` every display's ordinary
    /// desktops (type 0, `landingDesktops`). Landing on another full-screen space is not out.
    static func verdict(now: [UInt64], fullScreenSpace space: UInt64, desktops: Set<UInt64>) -> Verdict {
        if now.isEmpty { return .gone }
        if now.contains(space) { return .stuck }
        return now.contains(where: desktops.contains) ? .exited : .stuck
    }

    /// The desktops a window counts as out on: every display's ordinary
    /// desktops (type 0), not only the full-screen space's own display.
    /// Measured on one display only; with two, macOS may put the window on
    /// the other one, and calling that stuck sent keys that could put it
    /// back into full screen.
    static func landingDesktops(byDisplay: [String: [UInt64]]) -> Set<UInt64> {
        Set(byDisplay.values.joined())
    }

    /// One full-screen space's windows: `attempt` takes each out and says how
    /// it went. Only `.exited` counts as out (and makes the caller walk);
    /// `.stuck` is a failure; `.gone` is neither. A window no longer on the
    /// space by its turn left with another one (an app's panels can follow
    /// its main window): it was not full screen itself, so it is skipped too.
    ///
    /// `landed` is the jump read back: the switch is a void SPI. If the space
    /// never showed, the on-screen list says nothing about it, so the space
    /// is one failure (`notShown`) instead of its windows dropping silently.
    ///
    /// `show` runs before each window and makes the space the one showing
    /// again. Seen with a TextEdit split view: once the first
    /// window left, the display showed that window's desktop, and nothing
    /// reached the second one, still full screen on its own space ("would not
    /// leave full screen", not recorded). A space that cannot be shown again
    /// is a failure for that window.
    ///
    /// A split view (`isSplitView` over the shown windows' `frame`s) is left
    /// alone: one failure (`splitLeft`), nothing pressed. Taking one apart
    /// worked in 1 try of 4 (the second window had no Accessibility handle, and keys
    /// meant for it reached the first), and macOS offers no call that pairs
    /// the windows again afterwards.
    static func takeOut(_ ids: [UInt32], landed: Bool, onScreen: Set<UInt32>, frame: (UInt32) -> Rect?,
                        show: () -> Bool, stillOn: (UInt32) -> Bool, attempt: (UInt32) -> Verdict,
                        failure: (UInt32) -> String, notShown: ([UInt32]) -> String,
                        splitLeft: ([UInt32]) -> String, into outcome: inout FullScreenOutcome) {
        guard landed else { outcome.failures.append(notShown(ids)); return }
        let shown = visible(ids, onScreen: onScreen)
        if isSplitView(shown.compactMap(frame)) { outcome.failures.append(splitLeft(shown)); return }
        for id in shown where stillOn(id) {
            guard show() else { outcome.failures.append(notShown([id])); continue }
            switch attempt(id) {
            case .exited: outcome.exited.append(id)
            case .stuck: outcome.failures.append(failure(id))
            case .gone: break
            }
        }
    }

    /// Whether the windows shown on a full-screen space are a split view: two
    /// or more near-full-height windows side by side, none overlapping
    /// another. Pure. One app in full screen with floating panels is not:
    /// its full-screen window spans the width, so every panel overlaps it
    /// (Fusion's 250–450pt panels). Measured: TextEdit's split
    /// view tiles are 853x1074 and 845x1074 on a 1710pt-wide display.
    static func isSplitView(_ frames: [Rect]) -> Bool {
        guard let tallest = frames.map(\.height).max(), tallest > 0 else { return false }
        let tall = frames.filter { $0.height >= tallest * 0.9 }.sorted { $0.x < $1.x }
        guard tall.count >= 2 else { return false }
        return zip(tall, tall.dropFirst()).allSatisfy { $0.x + $0.width <= $1.x + 1 }
    }

    /// Makes a full-screen space the one showing again: nothing if it already
    /// is, else up to `tries` jumps, each read back by `jumpAndCheck`.
    ///
    /// Seen in use: right after the first window of a split view
    /// left, one jump (0.8s settle, then 1s of reads) did not land, and the
    /// second window stayed in full screen, not recorded. The display was
    /// presumably still moving to the first window's desktop. It had landed in
    /// an earlier run.
    static func reshow(tries: Int = 3, isShowing: () -> Bool, jumpAndCheck: () -> Bool) -> Bool {
        if isShowing() { return true }
        for attempt in 1...max(1, tries) where jumpAndCheck() {
            PhaseTrace.line("  full-screen space showing again after \(attempt) jump(s)")
            return true
        }
        return false
    }

    /// Whether a key pressed now reaches `target`. Pure.
    ///
    /// Keys go to the app's key window, which can sit on another space.
    /// Suspected with a TextEdit split view: Esc and
    /// control-command-F meant for one window put the other, already out on a
    /// desktop, back INTO full screen, and neither was recorded. `focused` is
    /// the app's focused window over Accessibility; when the app shows none
    /// (Fusion), the front window-sized window on screen (`frontToBack`) decides.
    static func keyGoesTo(_ target: UInt32, focused: UInt32?, frontToBack: [UInt32]) -> Bool {
        if let focused { return focused == target }
        return frontToBack.first == target
    }

    /// Once every space is done, a window counted out must still be out:
    /// another window's keys can put it back (see `keyGoesTo`). One that is
    /// not moves from `exited` to `failures` (`lost`), so it is neither
    /// recorded as full screen nor "put back".
    static func recheck(_ outcome: inout FullScreenOutcome, stillOut: (UInt32) -> Bool,
                        lost: (UInt32) -> String) {
        let back = outcome.exited.filter { !stillOut($0) }
        outcome.exited.removeAll { back.contains($0) }
        outcome.failures += back.map(lost)
    }

    /// What a split view left in full screen says. Pure.
    static func splitViewLeft(windows: [UInt32], apps: [String]) -> String {
        var names: [String] = []
        for app in apps where !names.contains(app) { names.append(app) }
        let who = names.isEmpty ? "" : names.joined(separator: " and ") + " "
        return "\(windows.count) \(who)windows (\(windows.map(String.init).joined(separator: ", "))) "
             + "are in a split view, left in full screen: Premove cannot put a split view back together"
    }

    /// Whether a full-screen window of this app is taken out. Pure.
    static func shouldExit(bundleID: String?, onlyApps: Set<String>?) -> Bool {
        guard let onlyApps else { return true }
        guard let bundleID else { return false }
        return onlyApps.contains(bundleID)
    }

    static func exitAll(input: MacroDesktopInput, onlyApps: Set<String>? = nil,
                        cancelled: () -> Bool) -> FullScreenOutcome {
        var outcome = FullScreenOutcome()
        let byDisplay = CGSSPI.fullScreenSpaces().filter { !$0.value.isEmpty }
        guard !byDisplay.isEmpty else { return outcome }

        // Every window-sized normal window of every other app, and its spaces.
        let me = getpid()
        let all = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                   as? [[String: Any]]) ?? []
        var membership: [UInt32: [UInt64]] = [:]
        var owner: [UInt32: pid_t] = [:]
        for window in all {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? Int32, pid != me,
                  shouldExit(bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                             onlyApps: onlyApps),
                  let number = window[kCGWindowNumber as String] as? Int,
                  let b = window[kCGWindowBounds as String] as? [String: Double],
                  TearOff.isWindowSized(width: b["Width"] ?? 0, height: b["Height"] ?? 0) else { continue }
            let id = UInt32(number)
            membership[id] = CGSSPI.spaces(for: [id])
            owner[id] = pid
        }

        var origin: [UInt32: (space: UInt64, desktops: Set<UInt64>)] = [:]
        func appName(_ id: UInt32) -> String {
            owner[id].flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "an app"
        }
        for (display, spaces) in byDisplay {
            let home = CGSSPI.currentSpace(onDisplay: display)
            defer { if let home, CGSSPI.currentSpace(onDisplay: display) != home { input.jump(to: home, display: display) } }
            for (space, ids) in plan(fullScreenSpaces: spaces, membership: membership).sorted(by: { $0.key < $1.key }) {
                if cancelled() { return outcome }
                input.jump(to: space, display: display)
                let desktops = landingDesktops(byDisplay: CGSSPI.userSpaceOrdinals())
                let landed = showing(space, display: display, input: input)
                takeOut(ids, landed: landed,
                        onScreen: landed ? onScreen(waitingFor: ids, input: input) : [],
                        frame: { input.frame(ofWindow: $0) },
                        show: {
                            reshow(isShowing: { input.currentSpace(display: display) == space },
                                   jumpAndCheck: {
                                       input.jump(to: space, display: display)
                                       return showing(space, display: display, input: input)
                                   })
                        },
                        stillOn: { CGSSPI.spaces(for: [$0]).contains(space) },
                        attempt: { id in
                            origin[id] = (space, desktops)
                            return owner[id].map { out(id, pid: $0, from: space, desktops: desktops, input: input) } ?? .gone
                        },
                        failure: { id in
                            "\(appName(id)) window \(id) would not leave full screen "
                                + "(tried exit full screen, then Esc and control-command-F when they would reach it)"
                        },
                        notShown: { "could not show the full-screen space of window(s) "
                                    + $0.map(String.init).joined(separator: ", ") + "; left in full screen" },
                        splitLeft: { splitViewLeft(windows: $0, apps: $0.map(appName)) },
                        into: &outcome)
            }
        }
        recheck(&outcome,
                stillOut: { id in
                    guard let from = origin[id] else { return true }
                    return verdict(now: CGSSPI.spaces(for: [id]), fullScreenSpace: from.space,
                                   desktops: from.desktops) == .exited
                },
                lost: { "\(appName($0)) window \($0) went back into full screen while another window was being taken out" })
        return outcome
    }

    /// Whether the display shows `space`, polled for about a second after
    /// the jump's own settle.
    private static func showing(_ space: UInt64, display: String, input: MacroDesktopInput) -> Bool {
        for attempt in 0..<10 {
            if attempt > 0 { input.wait(0.1) }
            if input.currentSpace(display: display) == space { return true }
        }
        return false
    }

    /// Window ids on screen now. Polls briefly until at least one of `ids`
    /// shows, in case the jump has not settled; an empty answer means none.
    private static func onScreen(waitingFor ids: [UInt32], input: MacroDesktopInput) -> Set<UInt32> {
        var shown: Set<UInt32> = []
        for attempt in 0..<10 {
            if attempt > 0 { input.wait(0.1) }
            let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                        as? [[String: Any]]) ?? []
            shown = Set(list.compactMap { ($0[kCGWindowNumber as String] as? Int).map(UInt32.init) })
            if ids.contains(where: shown.contains) { break }
        }
        return shown
    }

    /// Tries each way out in turn until the window is on a desktop. A window
    /// that ends on no space is `.gone`, and no further keys are sent: with
    /// nothing in full screen, control-command-F would put the front window
    /// INTO full screen. Esc and control-command-F go only when they would
    /// reach this window (`keyGoesTo`). With `PREMOVE_TRACE_MOVES=1` each step
    /// prints a line: the handle, each verdict, any key not sent.
    private static func out(_ id: UInt32, pid: pid_t, from space: UInt64, desktops: Set<UInt64>,
                            input: MacroDesktopInput) -> Verdict {
        func trace(_ text: String) { PhaseTrace.line("    full screen \(id): \(text)") }
        func settle() -> Verdict {
            var last = Verdict.stuck
            for _ in 0..<25 {
                input.wait(0.1)
                last = verdict(now: CGSSPI.spaces(for: [id]), fullScreenSpace: space, desktops: desktops)
                if last == .exited { return last }
            }
            return last
        }
        CGSSPI.bringToFront(pid: pid, windowID: id)
        input.wait(0.3)
        let element = AXLookup.axWindow(id)
        trace("Accessibility handle \(element == nil ? "none" : "found")")
        if let element {
            let error = AXUIElementSetAttributeValue(element, "AXFullScreen" as CFString, kCFBooleanFalse)
            if error == .success {
                let after = settle()
                trace("after exit full screen: \(after)")
                if after != .stuck { return after }
            } else {
                trace("exit full screen refused (AX \(error.rawValue))")
            }
        }
        let keys: [(name: String, press: () -> Void)] = [
            ("Esc", { input.pressKey(53) }),
            ("control-command-F", { input.pressKey(3, flags: [.maskControl, .maskCommand]) }),
        ]
        for key in keys {
            let focused = focusedWindow(pid: pid), front = frontWindows()
            guard keyGoesTo(id, focused: focused, frontToBack: front) else {
                trace("\(key.name) not sent: it would reach window \(focused ?? front.first ?? 0)")
                return .stuck
            }
            key.press()
            let after = settle()
            trace("after \(key.name): \(after)")
            if after != .stuck { return after }
        }
        return .stuck
    }

    /// The app's focused window over Accessibility, or nil when it shows none.
    private static func focusedWindow(pid: pid_t) -> UInt32? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute as CFString,
                                            &value) == .success, let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return CGSSPI.windowID(for: value as! AXUIElement)
    }

    /// Window-sized normal windows on screen, front first.
    private static func frontWindows() -> [UInt32] {
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                    as? [[String: Any]]) ?? []
        return list.compactMap { window in
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let number = window[kCGWindowNumber as String] as? Int,
                  let b = window[kCGWindowBounds as String] as? [String: Double],
                  TearOff.isWindowSized(width: b["Width"] ?? 0, height: b["Height"] ?? 0) else { return nil }
            return UInt32(number)
        }
    }
}
