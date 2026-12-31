import Foundation
import PremoveKit

/// Reads which desktop a window is on. Cannot move one, and says so.
///
/// The two were measured separately: enumerating a display's user spaces works,
/// while `CGSMoveWindowsToManagedSpace` and its siblings execute and leave space
/// membership unchanged. So `isAvailable == false` (no moving) must not suppress
/// reading: `spaceOrdinalOnDisplay` would never be recorded, and `premove
/// verify`'s Desktop column would always be empty.
public struct ReadOnlySpacesProvider: SpacesProvider {

    /// The display -> user-space map, read ONCE at construction.
    ///
    /// Recomputing it on every access would mean a CGS call for the
    /// limitation check plus one more for every window in the scan — and worse,
    /// the answer could change part-way through a scan, yielding a profile where
    /// some windows carry a desktop ordinal and others do not for no reason the
    /// user could see. Reading it once makes a scan internally consistent.
    ///
    /// The trade is staleness: a long-lived process (the menu bar app) must
    /// construct a fresh provider per scan rather than hold one, or it will keep
    /// answering with the desktop layout as it was at launch.
    private let spaceMap: [String: [UInt64]]

    public init() { spaceMap = CGSSPI.userSpaceOrdinals() }

    /// This provider only reads. Moving is `DragSpacesProvider`'s job.
    public var isAvailable: Bool { false }

    /// Reading is, and is only claimed when the symbols actually resolved.
    public var canReadSpaces: Bool { !spaceMap.isEmpty }

    public func userSpaceOrdinals() -> [String: [UInt64]] { spaceMap }

    public func spaceOrdinal(forWindow id: UInt32, displayUUID: String) -> Int? {
        guard let displaySpaces = spaceMap[displayUUID] else { return nil }
        return Self.desktopOrdinal(forMembership: CGSSPI.spaces(for: [id]), displaySpaces: displaySpaces)
    }

    /// The decision, over plain values so it can be tested without CGS.
    ///
    /// A window pinned to every desktop reports all of them. Naming one would
    /// invent a specific desktop for a window that is on all of them, and
    /// `premove verify` would then report it as being on the wrong desktop
    /// forever. Nothing downstream can tell the difference, because
    /// `isOnAllSpaces` is not observable and is recorded as false — so answer
    /// nil rather than guess. A window on a full-screen space matches none of
    /// the display's user spaces and is also nil, correctly.
    /// Named `desktopOrdinal` rather than `ordinal` so it does not shadow
    /// PremoveKit's free `ordinal(of:in:)` that it calls.
    static func desktopOrdinal(forMembership membership: [UInt64], displaySpaces: [UInt64]) -> Int? {
        let onThisDisplay = membership.filter(displaySpaces.contains)
        guard onThisDisplay.count == 1, let space = onThisDisplay.first else { return nil }
        return PremoveKit.ordinal(of: space, in: displaySpaces)  // free function in PremoveKit
    }

    public func windowsOnVisibleSpaces(among ids: [UInt32]) -> Set<UInt32>? {
        guard !spaceMap.isEmpty else { return nil }
        let visible = Set(spaceMap.keys.compactMap { CGSSPI.currentSpace(onDisplay: $0) })
        guard !visible.isEmpty else { return nil }
        // Per window rather than batched: CGSCopySpacesForWindows returns the
        // UNION of the spaces its argument windows occupy, not one answer each,
        // so a batched call cannot say which window is where.
        return Set(ids.filter {
            Self.isOnAVisibleSpace(membership: CGSSPI.spaces(for: [$0]), visibleSpaces: visible)
        })
    }

    /// The decision, over plain values so it can be tested without CGS.
    ///
    /// Unreadable membership counts as visible. This narrowing only ever lowers
    /// the expected window count in the AX cross-check, so an over-count costs a
    /// noisy false report while an under-count turns a genuine Accessibility
    /// shortfall into apparent agreement — and that loses a window silently,
    /// which is the failure this project is built to refuse.
    static func isOnAVisibleSpace(membership: [UInt64], visibleSpaces: Set<UInt64>) -> Bool {
        membership.isEmpty || !Set(membership).isDisjoint(with: visibleSpaces)
    }

    /// Refuses rather than pretending. The planner emits no move while
    /// `isAvailable` is false, so this is a backstop, not a path.
    public func move(windowID: UInt32, toOrdinal ordinal: Int, onDisplay displayUUID: String) throws {
        throw SpacesMoveUnsupported()
    }

    public struct SpacesMoveUnsupported: Error, CustomStringConvertible {
        public var description: String {
            "Moving a window between desktops is not available here: this provider only reads desktops "
          + "(the private CGS move calls do nothing). Drag it across in Mission Control."
        }
    }
}

/// macOS's "Automatically rearrange Spaces based on most recent use".
///
/// Layouts store a window's desktop by POSITION — "desktop 3" — because space
/// ids do not survive a restart, and surviving a restart (an OS update) is the
/// point of a layout. With this setting on, macOS reorders desktops as they are
/// used: measured, desktops 3 and 4 swapped during one session, and
/// then desktops 2 and 3. A layout recorded before a swap puts windows on the
/// "right" number and the wrong desktop. Premove does not change the setting —
/// it is the user's — it says so.
public enum SpacesSettings {
    public static let rearrangeWarning =
        "macOS is set to rearrange desktops by most recent use, so desktop numbers drift and windows can "
      + "land on the wrong desktop. Turn off System Settings > Desktop & Dock > Mission Control > "
      + "\"Automatically rearrange Spaces based on most recent use\", then record your layouts again."

    public static func rearrangesByRecentUse() -> Bool {
        rearranges(CFPreferencesCopyAppValue("mru-spaces" as CFString, "com.apple.dock" as CFString))
    }

    /// Absent means the macOS default, which is ON.
    static func rearranges(_ value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        return true
    }
}
