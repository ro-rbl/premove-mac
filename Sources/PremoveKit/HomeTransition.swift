import Foundation

/// How to arrive home through the Dock's real desktop transition.
///
/// A direct space switch (the SPI the desktop walk uses) skips that
/// transition and can leave other desktops' windows drawn on screen — the
/// "everything overlaps" look after a scan. One real transition clears it
/// (measured: one swipe is enough). So: jump
/// directly to the desktop NEXT to home, then press control-arrow toward home.
public enum HomeTransition {
    public struct Plan: Equatable, Sendable {
        /// Where to jump directly first.
        public let neighbour: UInt64
        /// Press control-right-arrow (true) or control-left-arrow (false).
        public let pressRight: Bool
    }

    /// `order`: every space on the display, in Mission Control's order (a
    /// control-arrow steps through full-screen spaces too). Nil when home is
    /// the only space or is not in the order: then there is no neighbour.
    public static func plan(order: [UInt64], home: UInt64) -> Plan? {
        guard order.count > 1, let index = order.firstIndex(of: home) else { return nil }
        // Prefer the right-hand neighbour, arriving with control-left.
        if index + 1 < order.count { return Plan(neighbour: order[index + 1], pressRight: false) }
        return Plan(neighbour: order[index - 1], pressRight: true)
    }
}
