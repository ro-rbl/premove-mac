import Foundation

/// Tidy: every window back to its home desktop and screen,
/// keeping its current size and position. Applied to a plan already narrowed
/// by `Narrowing.gentle`.
public enum Tidy {
    public static func actions(_ placement: [RestoreAction], live: [LiveWindow],
                               displays: [DisplayInfo]) -> [RestoreAction] {
        let byID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // A minimized, hidden or full-screen window stays exactly as it is:
        // not dragged, not framed.
        func untouchable(_ id: UInt32) -> Bool {
            guard let window = byID[id] else { return false }
            return window.isMinimized || window.isHidden || window.isFullScreen
        }
        // A same-screen move is followed by the window's own frame: the drag
        // leaves it a few points off (1pt measured).
        let crossScreen = Set(placement.compactMap { action -> UInt32? in
            guard case .setFrame(let id, let target, _) = action, let window = byID[id],
                  window.displayUUID != target else { return nil }
            return id
        })
        return placement.flatMap { action -> [RestoreAction] in
            switch action {
            case .moveToSpace(let id, _, _) where untouchable(id), .setFrame(let id, _, _) where untouchable(id):
                return []
            case .moveToSpace(let id, let target, _):
                guard let window = byID[id], window.displayUUID == target, !crossScreen.contains(id) else { return [action] }
                return [action, .setFrame(windowID: id, displayUUID: target, frameInDisplay: window.frameInDisplay)]
            case .limitation:
                return [action]
            case .setFrame(let id, let target, let recorded):
                // Only a move onto another screen needs a frame; there it keeps
                // the window's size.
                guard let window = byID[id], window.displayUUID != target,
                      let display = displays.first(where: { $0.uuid == target }) else { return [] }
                let size = (width: Double(display.widthPx) / display.scale,
                            height: Double(display.heightPx) / display.scale)
                return [.setFrame(windowID: id, displayUUID: target,
                                  frameInDisplay: frame(live: window.frameInDisplay, recorded: recorded, targetSize: size))]
            default:
                // Full screen, minimized and hidden windows stay as they are.
                // Dropped without a word: layout windows that are not open
                // (Tidy is about the open ones), and open ones whose desktop
                // is gone (a known gap: that should be said, and is not).
                return []
            }
        }
    }

    /// The live size; the live position if the window fits there on the
    /// target screen, else the recorded position, pulled back on if needed.
    public static func frame(live: Rect, recorded: Rect, targetSize: (width: Double, height: Double)) -> Rect {
        if live.x >= 0, live.y >= 0, live.x + live.width <= targetSize.width, live.y + live.height <= targetSize.height {
            return live
        }
        let x = min(max(recorded.x, 0), max(targetSize.width - live.width, 0))
        let y = min(max(recorded.y, 0), max(targetSize.height - live.height, 0))
        return Rect(x: x, y: y, width: live.width, height: live.height)
    }
}
