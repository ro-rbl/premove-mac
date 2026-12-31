import Foundation

/// Moving an app, with every window it has, to one desktop in a single call to
/// the window server: no drag, no mouse, no desktop switch. It is for windows
/// a drag cannot move, and only when all the app's windows belong together.
///
/// Measured on macOS 27.3 with SIP on: cmux was on the other
/// desktop at once, and stayed there when the call was ended. It has not been
/// seen while macOS refuses drags (`UngrabbableApp`).
public enum WholeApp {
    public struct Destination: Hashable, Sendable {
        public let displayUUID: String
        public let ordinal: Int
        public init(displayUUID: String, ordinal: Int) { self.displayUUID = displayUUID; self.ordinal = ordinal }
    }

    /// Where the plan sends each window it moves to another desktop.
    public static func moves(_ actions: [RestoreAction]) -> [UInt32: Destination] {
        var out: [UInt32: Destination] = [:]
        for case .moveToSpace(let id, let display, let ordinal) in actions {
            out[id] = Destination(displayUUID: display, ordinal: ordinal)
        }
        return out
    }

    /// The one desktop all of an app's windows are on once `actions` are done,
    /// nil when they end on several.
    ///
    /// A window whose desktop is not known does not count: cmux keeps a hidden
    /// one that is on none, and it would never go. It can also be
    /// one that is on every desktop, which would be taken along. A scan cannot
    /// tell the two apart; the window server can (`standSingly`).
    public static func destination(of bundleID: String, live: [LiveWindow], after actions: [RestoreAction]) -> Destination? {
        let going = moves(actions)
        var all = Set<Destination>()
        for window in live where window.bundleID == bundleID {
            guard !window.isFullScreen, !window.isOnAllSpaces else { return nil }
            guard let ordinal = window.spaceOrdinalOnDisplay else { continue }
            all.insert(going[window.id] ?? Destination(displayUUID: window.displayUUID, ordinal: ordinal))
        }
        return all.count == 1 ? all.first : nil
    }

    /// Whether each window of an app is on one desktop and no other place, as
    /// the window server has it. The Claude app keeps two hidden windows on
    /// every desktop; the call would pull them onto one.
    public static func standSingly(_ windows: [UInt32: [UInt64]], desktops: Set<UInt64>) -> Bool {
        !windows.isEmpty && windows.values.allSatisfy { $0.count == 1 && desktops.contains($0[0]) }
    }

    /// How long the windows may take to read as on the desktop. Others measured
    /// up to half a second; cmux took none.
    static let timeout = 1.5
    static let poll = 0.05

    /// Moves the app that owns `windowID`. `planned`: the windows the plan
    /// sends to that desktop. Any other one that is elsewhere would be taken
    /// along, so then nothing is moved and this throws.
    public static func move(windowID: UInt32, planned: Set<UInt32>, toOrdinal ordinal: Int, onDisplay displayUUID: String,
                            input: any WholeAppInput) throws {
        let spaces = input.userSpaces(display: displayUUID)
        guard ordinal >= 1, ordinal <= spaces.count else {
            throw DesktopMoveError("desktop \(ordinal) does not exist on this display (it has \(spaces.count))")
        }
        let target = spaces[ordinal - 1]
        guard let windows = input.desktopsOfAppWindows(owning: windowID), let own = windows[windowID] else {
            throw DesktopMoveError("the windows of its app could not be read")
        }
        if own == [target] { return }   // taken along by an earlier one
        for (id, on) in windows where on != [target] {
            guard planned.contains(id), on.count == 1, spaces.contains(on[0]) else {
                throw DesktopMoveError("its app has another window that belongs elsewhere and would be taken along")
            }
        }

        func arrived() -> Bool {
            input.desktopsOfAppWindows(owning: windowID)?.values.allSatisfy { $0 == [target] } ?? false
        }
        input.assignApp(owning: windowID, to: target)
        var waited = 0.0
        while !arrived(), waited < timeout {
            input.wait(poll)
            waited += poll
        }
        // Always ended, arrived or not: until then every window the app opens
        // would land on that desktop. Read again afterwards, because only
        // where the windows are now counts.
        input.assignApp(owning: windowID, to: 0)
        input.wait(poll)
        guard arrived() else { throw DesktopMoveError("macOS did not move its app to that desktop") }
    }
}

/// Everything `WholeApp.move` needs from the system.
public protocol WholeAppInput: AnyObject {
    func userSpaces(display: String) -> [UInt64]
    /// Every window-sized window of the app that owns `id`, that one included,
    /// and the spaces it is on. Windows on no space are left out: the app
    /// keeps those to itself. Nil when it cannot be read.
    func desktopsOfAppWindows(owning id: UInt32) -> [UInt32: [UInt64]]?
    /// Sends the app's windows, and those it opens from then on, to `space`.
    /// 0 ends that and leaves the windows where they are. Nothing is returned:
    /// the system says success whether or not anything moved.
    func assignApp(owning id: UInt32, to space: UInt64)
    func wait(_ seconds: Double)
}
