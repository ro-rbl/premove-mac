import Foundation

/// Desktop numbers the way Mission Control shows them.
///
/// Premove stores a window's desktop per display ("the iMac's 2nd desktop"),
/// because that is what survives a restart and what a move needs. Mission
/// Control numbers desktops across all displays instead — the MacBook's 1–5,
/// then the iMac's 6, 7 — so without this "desktop 2" in Premove would be
/// "Desktop 7" on screen. Full-screen spaces are not numbered there and not here.
public struct DesktopNumbering: Codable, Equatable, Sendable {
    public struct Display: Codable, Equatable, Sendable {
        public var uuid: String
        public var desktops: Int
        public init(uuid: String, desktops: Int) { self.uuid = uuid; self.desktops = desktops }
    }

    /// In Mission Control's order: the order the window server lists displays.
    public var displays: [Display]

    public init(displays: [Display]) { self.displays = displays }

    /// The number Mission Control shows for `ordinal` on `display`. A display
    /// this numbering does not know keeps its own number rather than a guess.
    public func number(display: String, ordinal: Int) -> Int {
        var offset = 0
        for entry in displays {
            if entry.uuid == display { return offset + ordinal }
            offset += entry.desktops
        }
        return ordinal
    }
}

extension Optional where Wrapped == DesktopNumbering {
    /// Per-display number when there is no numbering (older layouts, tests).
    func number(display: String, ordinal: Int) -> Int {
        self?.number(display: display, ordinal: ordinal) ?? ordinal
    }
}
