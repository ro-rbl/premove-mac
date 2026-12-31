import AppKit
import PremoveKit

/// The corner note that says how an action went, in place
/// of a box to click away. Looks like `OfferPanel`, sits on the screen the
/// pointer is on, and never takes focus. It fades by itself unless something
/// was left undone; the pointer on it holds it.
@MainActor
public final class NotePanel: NSObject {
    /// What the note uses of the outside world. Tests replace it, so they show
    /// nothing and wait for nothing.
    struct World {
        var reveal: @MainActor (NSPanel) -> Void = { $0.orderFrontRegardless() }
        var pointer: @MainActor () -> NSPoint = { NSEvent.mouseLocation }
        /// Runs the work after that many seconds; what it returns calls it off.
        var after: @MainActor (Double, @escaping @MainActor () -> Void) -> @MainActor () -> Void = { seconds, work in
            let timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in
                MainActor.assumeIsolated { work() }
            }
            return { timer.invalidate() }
        }
        var fadeOut: @MainActor (NSPanel, @escaping @MainActor () -> Void) -> Void = { panel, done in
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.4
                panel.animator().alphaValue = 0
            }, completionHandler: { MainActor.assumeIsolated { done() } })
        }
    }

    private let world: World
    private var panel: NSPanel?
    private var details: String?
    private var onDetails: ((String) -> Void)?
    private var callOffWait: (@MainActor () -> Void)?

    public override convenience init() { self.init(world: World()) }
    init(world: World) { self.world = world }

    var isShowing: Bool { panel != nil }
    var frame: NSRect? { panel?.frame }
    var detailsButton: NSButton? {
        panel?.contentView?.subviews.compactMap { $0 as? NSButton }.first { $0.action == #selector(detailsClicked) }
    }

    /// `below`: the offer popup already has the corner.
    public func show(_ note: ResultNote, below offer: Bool = false, onDetails: @escaping (String) -> Void) {
        close()
        let content = Self.content(note, target: self)
        // Deferred: nothing exists on screen until it is revealed.
        let panel = NSPanel(contentRect: content.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = content
        self.panel = panel
        details = note.details
        self.onDetails = onDetails
        place(belowOffer: offer)
        world.reveal(panel)
        if let seconds = note.secondsShown { wait(seconds) }
    }

    /// The offer popup takes the corner. The note makes room rather than
    /// closing: one that stays says something was left undone.
    public func moveBelowOffer() { place(belowOffer: true) }

    public func close() {
        callOffWait?()
        callOffWait = nil
        panel?.orderOut(nil)
        panel = nil
        details = nil
        onDetails = nil
    }

    private func place(belowOffer: Bool) {
        guard let panel else { return }
        func rect(_ r: NSRect) -> Rect { Rect(x: r.origin.x, y: r.origin.y, width: r.width, height: r.height) }
        let pointer = world.pointer()
        let spot = ScreenChangeOffer.popupOrigin(size: (panel.frame.width, panel.frame.height),
                                                 screens: NSScreen.screens.map { (rect($0.frame), rect($0.visibleFrame)) },
                                                 pointer: (pointer.x, pointer.y))
        panel.setFrameOrigin(NSPoint(x: spot.x, y: spot.y - (belowOffer ? OfferPanel.size.height + 8 : 0)))
    }

    private func wait(_ seconds: Double) {
        callOffWait?()
        callOffWait = world.after(seconds) { [weak self] in self?.timeIsUp() }
    }

    /// Looks where the pointer is when the time is up and again when the fade
    /// ends, instead of listening for it: AppKit reports no "entered" for a
    /// pointer that was there before the note, as after a click in the menu bar.
    private func timeIsUp() {
        callOffWait = nil
        guard let panel else { return }
        guard !holds(panel) else { return wait(1) }
        world.fadeOut(panel) { [weak self] in
            // A newer note may have taken its place meanwhile.
            guard let self, self.panel === panel else { return }
            guard self.holds(panel) else { return self.close() }
            panel.alphaValue = 1
            self.wait(1)
        }
    }

    private func holds(_ panel: NSPanel) -> Bool { panel.frame.contains(world.pointer()) }

    @objc private func closeClicked() { close() }

    @objc private func detailsClicked() {
        guard let details, let onDetails else { return }
        close()
        onDetails(details)
    }

    // MARK: - Drawing

    static let width: CGFloat = 320

    /// As tall as its text needs.
    static func content(_ note: ResultNote, target: NotePanel?) -> NSView {
        let margin: CGFloat = 14
        let closeSize: CGFloat = 18
        func label(_ text: String, _ font: NSFont, _ color: NSColor, width: CGFloat) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: text)
            field.font = font
            field.textColor = color
            field.isSelectable = false
            let fit = field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 400)) ?? .zero
            field.frame.size = NSSize(width: width, height: ceil(fit.height))
            return field
        }
        let full = width - 2 * margin
        var stack = [label(note.headline, .systemFont(ofSize: 13, weight: .semibold), .labelColor,
                           width: full - closeSize - 6) as NSView]
        if let line = note.line {
            stack.append(label(line, .systemFont(ofSize: 12), .secondaryLabelColor, width: full))
        }
        if note.details != nil {
            let details = NSButton(title: "Details", target: target, action: #selector(detailsClicked))
            details.controlSize = .small
            details.frame.size = NSSize(width: 72, height: 24)
            stack.append(details)
        }
        let gap: CGFloat = 6
        let height = stack.map(\.frame.height).reduce(0, +) + gap * CGFloat(stack.count - 1) + 24
        let view = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.material = .hudWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = 12
        view.layer?.masksToBounds = true
        var top = height - 12
        for item in stack {
            top -= item.frame.height
            item.frame.origin = NSPoint(x: item is NSButton ? width - margin - item.frame.width : margin, y: top)
            view.addSubview(item)
            top -= gap
        }
        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close") ?? NSImage(),
                             target: target, action: #selector(closeClicked))
        close.isBordered = false
        close.contentTintColor = .secondaryLabelColor
        close.frame = NSRect(x: width - margin - closeSize + 4, y: height - 11 - closeSize, width: closeSize, height: closeSize)
        view.addSubview(close)
        return view
    }
}
