import ApplicationServices
import Darwin
import CoreGraphics
import PremoveKit

/// Handle for the HIServices framework, opened lazily and cached.
///
/// `_AXUIElementGetWindow` does not resolve through `dlsym(RTLD_DEFAULT, ...)`
/// on macOS 26.5.1 (verified independently), even with `ApplicationServices`
/// imported. It IS found when HIServices is `dlopen`'d explicitly and queried
/// by that handle. This is a top-level `let`: Swift initializes global lets
/// lazily and exactly once (thread-safe), and `UnsafeMutableRawPointer?` is
/// already `Sendable`, so this needs no additional synchronization under
/// Swift 6 strict concurrency. If the open fails, the handle is `nil` and
/// every lookup through it returns `nil` — it never crashes.
nonisolated(unsafe) private let hiServicesHandle: UnsafeMutableRawPointer? = dlopen(
    "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices",
    RTLD_LAZY
)

/// The only file in the project that names a private symbol.
/// Every lookup is at runtime; nothing here is linked.
public enum CGSSPI {

    /// Where a given symbol name must be looked up. Not every private symbol
    /// resolves through the same handle (see `hiServicesHandle` above), so
    /// each name carries its own source rather than every call site special
    /// casing its own lookup.
    public enum SymbolSource: Sendable {
        /// `dlsym(RTLD_DEFAULT, name)` — where the CGS symbols resolve.
        case cgsDefault
        /// `dlsym(hiServicesHandle, name)` — where `_AXUIElementGetWindow` resolves.
        case hiServices
    }

    /// Resolves a private symbol from its correct source. Returns `nil` on
    /// any failure (unknown symbol, or a handle that failed to open) —
    /// never crashes.
    public static func symbol(_ name: String, from source: SymbolSource = .cgsDefault) -> UnsafeMutableRawPointer? {
        switch source {
        case .cgsDefault:
            // `RTLD_DEFAULT` is `(void *)-2` on Darwin. Computed inline
            // (rather than cached as a stored property) so this stays
            // Sendable-clean under Swift 6 strict concurrency.
            return dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)
        case .hiServices:
            guard let handle = hiServicesHandle else { return nil }
            return dlsym(handle, name)
        }
    }

    public typealias MainConnectionIDFn = @convention(c) () -> Int32

    public static var mainConnectionID: Int32? {
        guard let raw = symbol("CGSMainConnectionID") else { return nil }
        let fn = unsafeBitCast(raw, to: MainConnectionIDFn.self)
        return fn()
    }

    public typealias GetWindowFn =
        @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    /// Bridges an Accessibility window to its CoreGraphics window ID.
    public static func windowID(for element: AXUIElement) -> CGWindowID? {
        guard let raw = symbol("_AXUIElementGetWindow", from: .hiServices) else { return nil }
        let fn = unsafeBitCast(raw, to: GetWindowFn.self)
        var wid: CGWindowID = 0
        guard fn(element, &wid) == .success, wid != 0 else { return nil }
        return wid
    }

    public typealias CopyManagedDisplaySpacesFn =
        @convention(c) (Int32) -> Unmanaged<CFArray>?

    /// Display UUID string -> that display's user spaces, in on-screen order.
    /// Full-screen spaces (type 4) are excluded; only type 0 counts for ordinals.
    public static func userSpaceOrdinals() -> [String: [UInt64]] {
        guard let raw = symbol("CGSCopyManagedDisplaySpaces"),
              let cid = mainConnectionID else { return [:] }
        let fn = unsafeBitCast(raw, to: CopyManagedDisplaySpacesFn.self)
        guard let array = fn(cid)?.takeRetainedValue() as? [[String: Any]] else { return [:] }

        var out: [String: [UInt64]] = [:]
        for display in array {
            guard let identifier = display["Display Identifier"] as? String,
                  let spaces = display["Spaces"] as? [[String: Any]] else { continue }
            out[identifier] = spaces.compactMap { space in
                guard (space["type"] as? Int) == 0 else { return nil }
                return space["id64"] as? UInt64
            }
        }
        return out
    }

    /// Each display's user-desktop count, in the order the window server lists
    /// displays — the order Mission Control numbers them in (measured: a
    /// MacBook with 5 desktops first, so the iMac's 2nd desktop is "Desktop 7").
    public static func desktopNumbering() -> DesktopNumbering? {
        guard let raw = symbol("CGSCopyManagedDisplaySpaces"),
              let cid = mainConnectionID else { return nil }
        let fn = unsafeBitCast(raw, to: CopyManagedDisplaySpacesFn.self)
        guard let array = fn(cid)?.takeRetainedValue() as? [[String: Any]] else { return nil }
        let displays = array.compactMap { display -> DesktopNumbering.Display? in
            guard let identifier = display["Display Identifier"] as? String,
                  let spaces = display["Spaces"] as? [[String: Any]] else { return nil }
            return .init(uuid: identifier, desktops: spaces.filter { ($0["type"] as? Int) == 0 }.count)
        }
        return displays.isEmpty ? nil : DesktopNumbering(displays: displays)
    }

    /// Display UUID string -> EVERY space in Mission Control order, full-screen
    /// ones (type 4) included. Keystroke navigation steps through these.
    public static func allSpaces() -> [String: [UInt64]] {
        guard let raw = symbol("CGSCopyManagedDisplaySpaces"),
              let cid = mainConnectionID else { return [:] }
        let fn = unsafeBitCast(raw, to: CopyManagedDisplaySpacesFn.self)
        guard let array = fn(cid)?.takeRetainedValue() as? [[String: Any]] else { return [:] }
        var out: [String: [UInt64]] = [:]
        for display in array {
            guard let identifier = display["Display Identifier"] as? String,
                  let spaces = display["Spaces"] as? [[String: Any]] else { continue }
            out[identifier] = spaces.compactMap { $0["id64"] as? UInt64 }
        }
        return out
    }

    /// Brings one window's app to the front WITH that window on top.
    ///
    /// `NSRunningApplication.activate()` is cooperative on macOS 14+: from a
    /// background process it returned true while the other app stayed in
    /// front (measured: Terminal under 1Password), and setting AXFrontmost did
    /// nothing either. This is the call window switchers use; it needs no SIP.
    /// Measured: Terminal's title strip went from 1Password's to
    /// Terminal's own, with no desktop switch.
    @discardableResult
    public static func bringToFront(pid: pid_t, windowID: UInt32) -> Bool {
        typealias GetPSN = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> Int32
        typealias SetFront = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UInt32, UInt32) -> Int32
        guard let getRaw = symbol("GetProcessForPID", from: .hiServices) ?? symbol("GetProcessForPID"),
              let frontRaw = symbol("_SLPSSetFrontProcessWithOptions") else { return false }
        var psn = ProcessSerialNumber()
        guard unsafeBitCast(getRaw, to: GetPSN.self)(pid, &psn) == 0 else { return false }
        // 0x200: kCPSUserGenerated — as if the user clicked the window.
        return unsafeBitCast(frontRaw, to: SetFront.self)(&psn, windowID, 0x200) == 0
    }

    /// Whether `assignApp` can be called on this macOS.
    public static var canAssignApps: Bool { symbol("SLSProcessAssignToSpace") != nil && mainConnectionID != nil }

    /// Sends every window of a process, and those it opens from then on, to
    /// one space, with SIP on. 0 ends that and leaves them where
    /// they are. The return code says success whether or not anything moved,
    /// so it is not passed on: read the windows back (`WholeApp`).
    public static func assignApp(pid: pid_t, to space: UInt64) {
        typealias Assign = @convention(c) (Int32, pid_t, UInt64) -> Int32
        guard let raw = symbol("SLSProcessAssignToSpace"), let cid = mainConnectionID else { return }
        _ = unsafeBitCast(raw, to: Assign.self)(cid, pid, space)
    }

    /// Display UUID string -> its FULL-SCREEN spaces (type 4), in order.
    public static func fullScreenSpaces() -> [String: [UInt64]] {
        guard let raw = symbol("CGSCopyManagedDisplaySpaces"),
              let cid = mainConnectionID else { return [:] }
        let fn = unsafeBitCast(raw, to: CopyManagedDisplaySpacesFn.self)
        guard let array = fn(cid)?.takeRetainedValue() as? [[String: Any]] else { return [:] }
        var out: [String: [UInt64]] = [:]
        for display in array {
            guard let identifier = display["Display Identifier"] as? String,
                  let spaces = display["Spaces"] as? [[String: Any]] else { continue }
            out[identifier] = spaces.compactMap { ($0["type"] as? Int) == 4 ? $0["id64"] as? UInt64 : nil }
        }
        return out
    }

    /// Mask covering current + other + user spaces.
    private static let allSpacesMask: Int32 = 7

    public typealias CopySpacesForWindowsFn =
        @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

    /// Reads back the space(s) each window ID is currently reported to occupy.
    /// Reads the display's CURRENT space.
    ///
    /// The instrument that makes a switch verifiable. Inferring "the desktop
    /// changed" from the set of on-screen windows does NOT work: that set shifts
    /// on its own as windows open and close, so it reported a change on one run
    /// and none on the next for the same operation. This asks directly.
    public typealias GetCurrentSpaceFn =
        @convention(c) (Int32, CFString) -> UInt64

    public static func currentSpace(onDisplay displayUUID: String) -> UInt64? {
        guard let raw = symbol("CGSManagedDisplayGetCurrentSpace"),
              let cid = mainConnectionID else { return nil }
        let fn = unsafeBitCast(raw, to: GetCurrentSpaceFn.self)
        return fn(cid, displayUUID as CFString)
    }

    /// Switches the display's CURRENT space.
    ///
    /// A different call from the move family (`CGSMoveWindowsToManagedSpace` and
    /// its siblings), which executes and leaves every window where it was; this
    /// changes which space is showing, which is what a person does with
    /// control-arrow. Note this skips the Dock's transition, which is what
    /// leaves the walk's redraw artefact. A synthetic control-arrow DOES switch
    /// desktops through the real transition once the arrow carries the Fn and
    /// numeric-pad flags a hardware arrow has (measured on macOS 27.0; see
    /// `pressControlArrow`). With `.maskControl` alone nothing happens.
    public typealias SetCurrentSpaceFn =
        @convention(c) (Int32, CFString, UInt64) -> Void

    /// True when the call could be attempted at all. As ever, the caller must
    /// verify the effect rather than trust the return — this SPI returns void.
    @discardableResult
    public static func setCurrentSpace(_ space: UInt64, onDisplay displayUUID: String) -> Bool {
        guard let raw = symbol("CGSManagedDisplaySetCurrentSpace"),
              let cid = mainConnectionID else { return false }
        let fn = unsafeBitCast(raw, to: SetCurrentSpaceFn.self)
        fn(cid, displayUUID as CFString, space)
        return true
    }

    public static func spaces(for windowIDs: [CGWindowID]) -> [UInt64] {
        guard let raw = symbol("CGSCopySpacesForWindows"),
              let cid = mainConnectionID else { return [] }
        let fn = unsafeBitCast(raw, to: CopySpacesForWindowsFn.self)
        let ids = windowIDs.map { NSNumber(value: $0) } as CFArray
        guard let result = fn(cid, allSpacesMask, ids)?.takeRetainedValue() as? [NSNumber] else { return [] }
        return result.map { $0.uint64Value }
    }

}
