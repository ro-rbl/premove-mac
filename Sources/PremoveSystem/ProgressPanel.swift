import AppKit

/// The small "moving windows — about 30s left — Esc to cancel" panel in the
/// top-right corner while desktop moves run.
///
/// On every desktop (`canJoinAllSpaces`), because the moves switch desktops;
/// click-through, so it can never be grabbed or block a press; and it never
/// takes focus. Safe to call from any thread: AppKit work is sent to the main
/// thread, and in the CLI — where the moves run ON the main thread — the
/// mover's waits pump the run loop so it redraws.
public final class ProgressPanel: @unchecked Sendable {
    private var panel: NSPanel?
    private var title: NSTextField?
    private var detail: NSTextField?

    public init() {}

    public func show(moves: Int, secondsLeft: Double) {
        onMain { self.build(); self.render(done: 0, of: moves, secondsLeft: secondsLeft) }
    }

    /// A phase with no countdown of moves yet, e.g. "Scanning your desktops…".
    public func status(_ head: String, _ sub: String) {
        onMain {
            self.build()
            self.title?.stringValue = head
            self.detail?.stringValue = sub
            self.panel?.displayIfNeeded()
            // In the CLI the work that follows runs on this thread without
            // pumping the run loop; give the panel one turn to appear.
            if Bundle.main.bundleIdentifier == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
    }

    public func update(done: Int, of total: Int, secondsLeft: Double) {
        onMain { self.render(done: done, of: total, secondsLeft: secondsLeft) }
    }

    public func close() {
        onMain {
            self.panel?.orderOut(nil)
            self.panel = nil
        }
    }

    private func onMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated(work) } else { DispatchQueue.main.async(execute: work) }
    }

    static func text(done: Int, of total: Int, secondsLeft: Double) -> (String, String) {
        let left = Int(secondsLeft.rounded(.up))
        let time = left >= 60 ? "about \(left / 60)m \(left % 60)s left" : "about \(max(left, 1))s left"
        return ("Moved \(done) of \(total) window\(total == 1 ? "" : "s")", "\(time) · Esc to cancel")
    }

    @MainActor private func render(done: Int, of total: Int, secondsLeft: Double) {
        let (head, sub) = Self.text(done: done, of: total, secondsLeft: secondsLeft)
        title?.stringValue = head
        detail?.stringValue = sub
        panel?.displayIfNeeded()
    }

    @MainActor private func build() {
        guard panel == nil else { return }
        let app = NSApplication.shared
        // A bare CLI process has no bundle; make it an accessory so the panel
        // can show without a Dock icon. The menu bar app is left as it is.
        if Bundle.main.bundleIdentifier == nil { app.setActivationPolicy(.accessory) }

        let size = NSSize(width: 260, height: 58)
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let origin = NSPoint(x: screen.maxX - size.width - 12, y: screen.maxY - size.height - 10)
        let panel = NSPanel(contentRect: NSRect(origin: origin, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let blur = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        blur.material = .hudWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 12
        blur.layer?.masksToBounds = true

        let title = NSTextField(labelWithString: "")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.frame = NSRect(x: 14, y: 30, width: size.width - 28, height: 18)
        let detail = NSTextField(labelWithString: "")
        detail.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        detail.textColor = .secondaryLabelColor
        detail.frame = NSRect(x: 14, y: 10, width: size.width - 28, height: 16)
        blur.addSubview(title)
        blur.addSubview(detail)
        panel.contentView = blur
        panel.orderFrontRegardless()
        self.panel = panel
        self.title = title
        self.detail = detail
    }
}
