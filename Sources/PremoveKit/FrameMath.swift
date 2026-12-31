/// Geometry that turns a global window frame into something worth storing.
///
/// Frames are recorded relative to their display's origin, not in global
/// coordinates, because global coordinates move when displays are rearranged,
/// added or removed — and a profile is read back precisely when the layout has
/// been disturbed. A display-relative frame survives the external monitor
/// coming back at a different origin; a global one silently lands the window
/// in the wrong place.
public enum FrameMath {

    /// The display this window sits on: the one it overlaps most.
    ///
    /// Deliberately not "the display containing the window's origin". A window
    /// dragged across a bezel has its origin on the display it is leaving, so
    /// origin-containment files it under the display showing the smaller
    /// sliver of it. Maximum overlap files it where the user sees it.
    ///
    /// Returns nil when the frame overlaps no display at all — an offscreen
    /// window is not silently assigned to the main display, because guessing
    /// here would restore it somewhere the user never put it.
    public static func display(containing frame: Rect, in displays: [DisplayInfo]) -> DisplayInfo? {
        var best: (display: DisplayInfo, area: Double)?
        for display in displays {
            let area = frame.intersectionArea(display.bounds)
            guard area > 0 else { continue }
            if best == nil || area > best!.area { best = (display, area) }
        }
        return best?.display
    }

    public static func toDisplayRelative(_ frame: Rect, display: DisplayInfo) -> Rect {
        Rect(x: frame.x - display.originX, y: frame.y - display.originY,
             width: frame.width, height: frame.height)
    }

    public static func toGlobal(_ frame: Rect, display: DisplayInfo) -> Rect {
        Rect(x: frame.x + display.originX, y: frame.y + display.originY,
             width: frame.width, height: frame.height)
    }
}
