import Testing
@testable import PremoveSystem
import PremoveKit

// Where a Chrome window can be pressed without touching a tab.

/// Chrome's title strip the way Accessibility shows it, read from a real window
/// (twelve tabs, a tab group). Strip coordinates; the window is
/// at (`x`, `y`).
private struct Strip {
    /// Left and right edge of each tab, overlapping by 18pt as Chrome's do.
    var tabs: [(Double, Double)]
    /// The empty part, or none.
    var empty: (Double, Double)?
    /// A button at the right end (Gemini's).
    var button: (Double, Double)?
    var width = 1710.0, x = 0.0, y = 38.0

    var window: Rect { Rect(x: x, y: y, width: width, height: 1007) }

    private func item(_ role: String, _ from: Double, _ to: Double, _ top: Double = 0, _ bottom: Double = 41,
                      children: Bool = false) -> TabStrip.Item {
        .init(role: role, frame: Rect(x: x + from, y: y + top, width: to - from, height: bottom - top), hasChildren: children)
    }

    var items: [TabStrip.Item] {
        let end = tabs.map(\.1).max() ?? 114
        var out = [item("AXGroup", 0, width, 0, 1007, children: true),
                   item("AXGroup", 0, width, 40, 120, children: true),
                   item("AXToolbar", 0, width, 40, 86, children: true),        // 1pt into the strip
                   item("AXGroup", 86, width, children: true),
                   item("AXGroup", 92, 120, children: true), item("AXPopUpButton", 92, 120, 6, 34),
                   item("AXGroup", 114, end, children: true), item("AXTabGroup", 114, end, children: true)]
        for (from, to) in tabs {
            out.append(item("AXRadioButton", from, to, children: true))
            out.append(item("AXButton", to - 40, to - 14, 7, 33))              // its close button
        }
        out += [item("AXGroup", 114, end),                                     // childless, right over the tabs
                item("AXButton", end - 6, end + 22)]                           // New Tab
        if let empty { out.append(item("AXGroup", empty.0, empty.1)) }
        if let button { out.append(item("AXButton", button.0, button.1)) }
        return out + [item("AXButton", 12, 28, 12, 28), item("AXButton", 35, 51, 12, 28),
                      item("AXButton", 58, 74, 12, 28, children: true), item("AXGroup", 59, 73, 13, 27)]
    }

    var points: [Point] { TabStrip.freePoints(items, window: window) }
}

private func tabs(_ count: Int, wide: Double) -> [(Double, Double)] {
    (0..<count).map { (114 + Double($0) * (wide - 18), 114 + Double($0) * (wide - 18) + wide) }
}

@Test func aStripFullOfTabsIsPressedOnlyInTheLittleThatIsLeft() {
    // 1668 to 1710 is empty: 42pt, and the last 30 are too near the screen's edge.
    let strip = Strip(tabs: [(114, 178), (160, 224), (206, 270), (252, 316), (298, 388), (370, 566), (548, 744), (726, 922),
                             (904, 1100), (1082, 1278), (1260, 1456), (1438, 1634)], empty: (1668, 1710))
    #expect(strip.points == [Point(x: 1676, y: 50), Point(x: 1676, y: 58), Point(x: 1676, y: 66)])
}

@Test func aStripWithFewTabsIsPressedInItsWideEmptyPart() {
    // Measured: tabs to 462, New Tab, empty from 496, Gemini from 1586.
    let strip = Strip(tabs: [(114, 297), (279, 462)], empty: (496, 1586), button: (1586, 1710))
    #expect(strip.points == [Point(x: 1041, y: 50), Point(x: 770.5, y: 50), Point(x: 1311.5, y: 50)])
}

// The two groups look alike to a hit test. A press on this one switches a tab.
@Test func theGroupThatLiesOverTheTabsIsNeverPressed() {
    #expect(Strip(tabs: tabs(7, wide: 196), empty: nil).points.isEmpty)
}

@Test func aStripWhoseTabsWereNotReadIsNotPressed() {
    // An app slow to answer: the tabs are missing, the group over them is not.
    let strip = Strip(tabs: tabs(7, wide: 196), empty: (1500, 1710))
    #expect(!strip.points.isEmpty)
    let unread = strip.items.filter { $0.role != "AXTabGroup" && $0.role != "AXRadioButton" }
    #expect(TabStrip.freePoints(unread, window: strip.window).isEmpty)
}

@Test func aButtonInsideTheEmptyPartIsKeptClearOf() {
    var strip = Strip(tabs: tabs(2, wide: 183), empty: (496, 1710), button: (1000, 1100))
    #expect(strip.points.allSatisfy { $0.x < 996 || $0.x > 1104 })
    #expect(strip.points.first == Point(x: 1392, y: 50), "the wider side")
    strip.button = (500, 1690)
    #expect(strip.points.isEmpty, "nothing left on either side")
}

@Test func noPointIsEverOnATabOrAButton() {
    for count in 1...40 {
        for (x, y, width) in [(0.0, 38.0, 1710.0), (240, 120, 900), (-1710, 200, 1200)] {
            let end = min(width - 76, 114 + Double(count) * 178 + 18)
            let wide = (end - 114 + 18 * Double(count - 1)) / Double(count)
            var strip = Strip(tabs: tabs(count, wide: wide), empty: (end + 34, width), width: width)
            strip.x = x
            strip.y = y
            let points = strip.points, solid = strip.items.filter { $0.role != "AXGroup" }.map(\.frame)
            #expect(points.count == 3, "\(count) tabs, \(width) wide")
            for p in points {
                #expect(!solid.contains { p.x > $0.x && p.x < $0.x + $0.width && p.y > $0.y && p.y < $0.y + $0.height },
                        "\(count) tabs: \(p)")
                #expect(p.x >= x + 70 && p.x <= x + width - 30 && p.y > y && p.y < y + 41)
            }
        }
    }
}

@Test func aWindowWithNoTabStripOffersNoPoint() {
    // A popup window: groups with children, its toolbar, and what lies about it.
    let window = Rect(x: 135, y: 63, width: 1054, height: 298)
    #expect(TabStrip.freePoints([.init(role: "AXGroup", frame: window, hasChildren: true),
                                 .init(role: "AXTabGroup", frame: Rect(x: 0, y: 0, width: 1, height: 1), hasChildren: false),
                                 .init(role: "AXToolbar", frame: Rect(x: 135, y: 150, width: 1054, height: 40), hasChildren: true),
                                 // Below the strip, above the window, and too flat to press.
                                 .init(role: "AXGroup", frame: Rect(x: 135, y: 110, width: 1054, height: 41), hasChildren: false),
                                 .init(role: "AXGroup", frame: Rect(x: 135, y: 20, width: 1054, height: 41), hasChildren: false),
                                 .init(role: "AXGroup", frame: Rect(x: 135, y: 63, width: 1054, height: 20), hasChildren: false)],
                                window: window).isEmpty)
    #expect(TabStrip.freePoints([], window: window).isEmpty)
}
