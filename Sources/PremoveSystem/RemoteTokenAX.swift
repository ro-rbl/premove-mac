import Foundation
import ApplicationServices
import PremoveKit

/// Accessibility for windows on desktops that are not on screen, without
/// switching to them.
///
/// Accessibility lists only the desktop on screen, which is why record,
/// verify and restore walk every desktop (~0.47s a switch, 7.6–15s a walk).
/// An element built from a remote token — pid, 0, 'coco', element id; the
/// private `_AXUIElementCreateWithRemoteToken`, the route AltTab uses —
/// reaches a window on any desktop. Measured: against one
/// walk of 43 windows it found all 43 with the same titles and frames in
/// 2.85s read one app after another, and moving, resizing, minimizing and
/// unminimizing through it worked from another desktop.
public enum RemoteTokenAX {
    /// 'coco', the third field of every token.
    static let marker: Int32 = 0x636f636f
    /// Element ids are tried from 0 up to this. The highest a window needed
    /// in the measurement was 269 (Xcode); 3000 ids cost ~0.2s for one app.
    static let maxElementID: UInt64 = 3000

    public static var isAvailable: Bool {
        CGSSPI.symbol("_AXUIElementCreateWithRemoteToken", from: .hiServices) != nil
    }

    /// The 20 bytes: pid, 0, 'coco', element id, each little-endian.
    static func token(pid: pid_t, element: UInt64) -> Data {
        var data = Data(count: 20)
        data.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: pid.littleEndian, toByteOffset: 0, as: Int32.self)
            raw.storeBytes(of: Int32(0), toByteOffset: 4, as: Int32.self)
            raw.storeBytes(of: marker.littleEndian, toByteOffset: 8, as: Int32.self)
            raw.storeBytes(of: element.littleEndian, toByteOffset: 12, as: UInt64.self)
        }
        return data
    }

    /// Per app (pid), the windows to read: exactly the window list's own
    /// selection on desktops not on screen (`QuickSnapshot.onDesktopsNotShowing`,
    /// the filter measured against walks), so this only upgrades windows the
    /// restore would consider anyway to a real Accessibility reading. Chrome's
    /// 1x1 helpers and a 300x25 Fusion strip, which tokens also reach
    /// (measured), are never read, so never moved as leftovers.
    static func wanted(_ rows: [QuickSnapshot.Row], userSpaces: Set<UInt64>,
                       visibleSpaces: Set<UInt64>) -> [pid_t: Set<UInt32>] {
        var out: [pid_t: Set<UInt32>] = [:]
        for row in QuickSnapshot.onDesktopsNotShowing(rows, userSpaces: userSpaces, visibleSpaces: visibleSpaces) {
            out[row.pid, default: []].insert(row.id)
        }
        return out
    }

    typealias CreateFn = @convention(c) (CFData) -> Unmanaged<AXUIElement>?

    /// One app's read: the windows found, and whether every element id was
    /// tried in time with the app answering at least once.
    struct Sweep {
        var found: [UInt32: AXUIElement]
        var complete: Bool
    }

    /// Tries element ids of `pid` from 0 until every window in `wanted` is
    /// found, `maxElementID` is reached or `seconds` pass. Only windows in
    /// `wanted`, and only ones `isRecordable` would keep. Reads only.
    static func find(pid: pid_t, wanted: Set<UInt32>, seconds: TimeInterval) -> Sweep {
        guard !wanted.isEmpty, let raw = CGSSPI.symbol("_AXUIElementCreateWithRemoteToken", from: .hiServices)
        else { return Sweep(found: [:], complete: false) }
        let create = unsafeBitCast(raw, to: CreateFn.self)
        let deadline = Date().addingTimeInterval(seconds)
        var found: [UInt32: AXUIElement] = [:]
        var answered = false
        var elementID: UInt64 = 0
        while elementID < maxElementID, found.count < wanted.count, Date() < deadline {
            defer { elementID += 1 }
            guard let element = create(token(pid: pid, element: elementID) as CFData)?.takeRetainedValue() else { continue }
            // A hung app must not hold the whole read; the deadline bounds the rest.
            AXUIElementSetMessagingTimeout(element, 0.25)
            guard let role = AXWindowSource.stringAttribute(element, kAXRoleAttribute as String) else { continue }
            answered = true
            guard role == (kAXWindowRole as String), AXWindowSource.isRecordableWindow(element),
                  let id = CGSSPI.windowID(for: element), wanted.contains(id), found[id] == nil else { continue }
            found[id] = element
        }
        return Sweep(found: found, complete: answered && elementID >= maxElementID)
    }

    /// Windows Accessibility does not show at all: the app answered for every
    /// element id in time and none was this window. A walk never lists them
    /// either — Wispr Flow's main window (measured: absent from a
    /// 43-window walk, absent from a full 3000-id sweep) — so they must not
    /// count as windows the restore could not read. A sweep cut short by the
    /// deadline, or one the app never answered, says nothing.
    static func notShownToAccessibility(wanted: Set<UInt32>, sweep: Sweep) -> Set<UInt32> {
        sweep.complete ? wanted.subtracting(sweep.found.keys) : []
    }
}
