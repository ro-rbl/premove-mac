import ApplicationServices
import Foundation
import PremoveKit

/// Where a Chrome window can be pressed without touching a tab: its tabs are
/// in its title bar, and only the empty part beside them moves the window.
///
/// Accessibility shows two plain, childless groups there. One lies exactly
/// over the tabs, the other is the empty part (measured: with twelve tabs,
/// 42pt at the right edge). A hit test says "group" for both, and a press on
/// the wrong one switches a tab, so they are told apart by
/// what else is in the same place.
enum TabStrip {
    struct Item: Equatable {
        let role: String
        let frame: Rect
        let hasChildren: Bool
    }

    /// The strip was 41pt tall; nothing that reaches further down is part of it.
    static let height = 45.0
    /// Kept clear on every side of anything that is not the empty part.
    static let margin = 4.0
    /// How far down the strip the presses land. The page's toolbar starts
    /// 1pt above the strip's lower edge, right across the window.
    static let depths = [12.0, 20, 28]

    /// Three points in the widest empty part, or none when there is no such part.
    static func freePoints(_ items: [Item], window: Rect) -> [Point] {
        // Not seen, whatever the reason: then the group over the tabs would
        // look as empty as the one beside them.
        guard items.contains(where: { $0.role == "AXTabGroup" }) else { return [] }
        let bottom = window.y + height
        let solid = items.filter { $0.role != "AXGroup" }.map(\.frame)
        var best: (from: Double, to: Double, top: Double)?
        for item in items where item.role == "AXGroup" && !item.hasChildren {
            let group = item.frame
            guard group.y >= window.y - 1, group.y + group.height <= bottom,
                  group.height >= depths[2] + margin else { continue }
            // Clear of the right edge by the 20pt pull and more: a pointer
            // held at the screen's edge makes macOS tile the window or switch
            // desktops.
            var gaps = [(from: group.x + margin,
                         to: min(group.x + group.width - margin, window.x + window.width - 30))].filter { $0.to >= $0.from }
            for other in solid where other.y < group.y + depths[2] + margin
                                  && other.y + other.height > group.y + depths[0] - margin {
                // Dropped as soon as they are empty: kept, they would double
                // with every tab (2^24 for twelve, and the search never ends).
                gaps = gaps.flatMap { gap in
                    [(from: gap.from, to: min(gap.to, other.x - margin)),
                     (from: max(gap.from, other.x + other.width + margin), to: gap.to)]
                }.filter { $0.to >= $0.from }
            }
            for gap in gaps where gap.to - gap.from > (best.map { $0.to - $0.from } ?? -1) {
                best = (gap.from, gap.to, group.y)
            }
        }
        guard let best else { return [] }
        let width = best.to - best.from, middle = best.from + width / 2
        // More than one, so that a single unlucky press is not the whole
        // evidence that the app cannot be dragged.
        guard width >= 80 else { return depths.map { Point(x: middle, y: best.top + $0) } }
        return [middle, best.from + width / 4, best.to - width / 4].map { Point(x: $0, y: best.top + depths[0]) }
    }

    /// Everything in the strip, read over Accessibility: ~0.05s with twelve tabs.
    static func items(of window: AXUIElement, frame: Rect) -> [Item] {
        var out: [Item] = [], read = 0
        func walk(_ element: AXUIElement, _ depth: Int) {
            guard depth < 16, read < 2000 else { return }
            read += 1
            let role = AXWindowSource.stringAttribute(element, kAXRoleAttribute as String) ?? ""
            guard role != "AXWebArea" else { return }
            var value: AnyObject?
            let children = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success
                ? (value as? [AXUIElement] ?? []) : []
            if depth > 0, let place = AXWindowSource.frame(of: element) {
                guard place.y < frame.y + height else { return }
                out.append(Item(role: role, frame: place, hasChildren: !children.isEmpty))
            }
            for child in children { walk(child, depth + 1) }
        }
        walk(window, 0)
        return out
    }
}
