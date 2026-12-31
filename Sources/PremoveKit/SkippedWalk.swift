/// A restore that read only the desktop on screen over Accessibility, and the
/// other desktops from the window list.
///
/// The walk of every desktop before a restore was 7.6–8.7s of an 11.4s
/// restore, and most of it bought nothing: windows
/// already where the layout has them need no handle. The window list gives
/// every desktop's frames, titles and desktop numbers in ~0.1s; what it cannot
/// give is a handle to act through. So the walk runs only when an action needs
/// one for a window the window list alone saw.
public enum SkippedWalk {
    /// Window-list windows of apps in the layout whose title is not one the
    /// layout recorded. The layout's titles came from Accessibility, and the
    /// window list's can differ in form: measured against a layout recorded
    /// minutes earlier, 12 of 40 did — every Chrome window lacked its
    /// " - Google Chrome - <profile>" tail (some truncated with "…"), Notes
    /// said "All iCloud". The matcher then pairs those windows by position
    /// alone, so two swapped windows read as in place, and every Chrome
    /// profile looks missing. Any such window means walk. Apps not in the
    /// layout are strays or leftovers, decided by app, not title.
    public static func titlesTheLayoutDoesNotKnow(_ windowList: [LiveWindow],
                                                  layout: [WindowRecord]) -> [LiveWindow] {
        var titles: [String: Set<String>] = [:]
        for record in layout { titles[record.bundleID, default: []].insert(record.title) }
        return windowList.filter { window in
            guard let known = titles[window.bundleID] else { return false }
            return !known.contains(window.title)
        }
    }

    /// The windows `actions` act on that have no Accessibility handle — each
    /// once, in plan order. A move needs one too: the frame is set after it.
    public static func windowsNeedingAHandle(_ actions: [RestoreAction],
                                             readFromWindowListOnly: Set<UInt32>) -> [UInt32] {
        var seen = Set<UInt32>()
        return actions.compactMap { action -> UInt32? in
            let id: UInt32
            switch action {
            case .setFrame(let window, _, _), .unminimize(let window), .exitFullScreen(let window),
                 .enterFullScreen(let window), .moveToSpace(let window, _, _):
                id = window
            case .launch, .awaitWindows, .unhideApp, .hideApp, .createDesktop, .note, .wrongDesktop, .notFound,
                 .missingDesktop, .cannotGrab, .limitation:
                return nil
            }
            guard readFromWindowListOnly.contains(id), seen.insert(id).inserted else { return nil }
            return id
        }
    }
}
