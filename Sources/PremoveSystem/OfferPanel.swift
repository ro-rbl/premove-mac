import AppKit
import ColorSync
import PremoveKit

/// The corner popup that asks before restoring when a display connects or
/// disconnects: "iMac (AirPlay) connected — Restore “desk”?".
///
/// Same look as `ProgressPanel`, top right of the screen the pointer is on,
/// and like it never takes focus: what the user was typing keeps
/// going to their app. Unlike it, it takes clicks — Restore, Not Now, and a
/// picker when several layouts fit. ⌃⌥Y / ⌃⌥N are registered by the app while
/// it shows and land in `answer(restore:)`. Ignored for `timeout`, it closes
/// as Not Now.
@MainActor
public final class OfferPanel: NSObject {
    private var panel: NSPanel?
    private var picker: NSPopUpButton?
    private var layouts: [String] = []
    private var onAnswer: ((String?) -> Void)?
    private var timer: Timer?
    private var shortcutsLabel: NSTextField?
    private var changeButton: NSButton?
    private var shortcutsLine = ScreenChangeOffer.shortcutsLine

    /// Called by the popup's Change… button, shown when a chord was refused.
    public var onChangeShortcuts: (() -> Void)?

    static let size = NSSize(width: 320, height: 122)

    public override init() {}

    /// The hint line as it should read now; clears a conflict shown before.
    public func setShortcuts(_ line: String) {
        shortcutsLine = line
        shortcutsLabel?.stringValue = line
        shortcutsLabel?.textColor = .secondaryLabelColor
        changeButton?.isHidden = true
    }

    /// "⌃⌥Y is used by another app" in place of the hint, with Change… beside
    /// it — in the popup, not a center alert.
    public func showConflict(_ text: String) {
        shortcutsLabel?.stringValue = text
        shortcutsLabel?.textColor = .systemOrange
        changeButton?.isHidden = false
    }

    public var isShowing: Bool { panel != nil }

    /// Replaces any popup already showing (its question is out of date) without
    /// answering it.
    public func show(_ offer: ScreenChangeOffer, timeout: TimeInterval = 30,
                     onAnswer: @escaping (String?) -> Void) {
        dismiss()
        layouts = offer.layouts
        self.onAnswer = onAnswer
        build(offer)
        timer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.answer(restore: false) }
        }
    }

    /// Restore the selected layout, or not. Answers once; later calls do nothing.
    public func answer(restore: Bool) {
        guard let onAnswer else { return }
        let chosen = restore ? (picker?.titleOfSelectedItem ?? layouts.first) : nil
        self.onAnswer = nil
        dismiss()
        onAnswer(chosen)
    }

    private func dismiss() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
        picker = nil
        shortcutsLabel = nil
        changeButton = nil
    }

    @objc private func restoreClicked() { answer(restore: true) }
    @objc private func notNowClicked() { answer(restore: false) }
    @objc private func changeClicked() { onChangeShortcuts?() }

    private func build(_ offer: ScreenChangeOffer) {
        let size = Self.size
        // The screen the pointer is on — where the user is looking. The screen
        // with the menu bar can be an external display nobody is looking at.
        func rect(_ r: NSRect) -> Rect { Rect(x: r.origin.x, y: r.origin.y, width: r.width, height: r.height) }
        let pointer = NSEvent.mouseLocation
        let spot = ScreenChangeOffer.popupOrigin(size: (size.width, size.height),
                                                 screens: NSScreen.screens.map { (rect($0.frame), rect($0.visibleFrame)) },
                                                 pointer: (pointer.x, pointer.y))
        let origin = NSPoint(x: spot.x, y: spot.y)
        let panel = NSPanel(contentRect: NSRect(origin: origin, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let blur = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        blur.material = .hudWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 12
        blur.layer?.masksToBounds = true

        let headline = NSTextField(labelWithString: offer.headline)
        headline.font = .systemFont(ofSize: 13, weight: .semibold)
        headline.lineBreakMode = .byTruncatingMiddle
        headline.frame = NSRect(x: 14, y: 94, width: size.width - 28, height: 18)
        blur.addSubview(headline)

        if offer.layouts.count > 1 {
            let label = NSTextField(labelWithString: "Restore")
            label.font = .systemFont(ofSize: 13)
            label.frame = NSRect(x: 14, y: 66, width: 56, height: 20)
            let picker = NSPopUpButton(frame: NSRect(x: 70, y: 62, width: size.width - 84, height: 26),
                                       pullsDown: false)
            picker.addItems(withTitles: offer.layouts)   // newest first, so selected by default
            picker.controlSize = .small
            blur.addSubview(label)
            blur.addSubview(picker)
            self.picker = picker
        } else {
            let question = NSTextField(labelWithString: offer.question(selected: offer.layouts[0]))
            question.font = .systemFont(ofSize: 13)
            question.lineBreakMode = .byTruncatingMiddle
            question.frame = NSRect(x: 14, y: 68, width: size.width - 28, height: 18)
            blur.addSubview(question)
        }

        let shortcuts = NSTextField(labelWithString: shortcutsLine)
        shortcuts.font = .systemFont(ofSize: 11)
        shortcuts.textColor = .secondaryLabelColor
        shortcuts.lineBreakMode = .byTruncatingTail
        shortcuts.frame = NSRect(x: 14, y: 42, width: size.width - 98, height: 16)
        blur.addSubview(shortcuts)
        shortcutsLabel = shortcuts
        let change = NSButton(title: "Change…", target: self, action: #selector(changeClicked))
        change.controlSize = .small
        change.frame = NSRect(x: size.width - 86, y: 38, width: 72, height: 22)
        change.isHidden = true
        blur.addSubview(change)
        changeButton = change

        let notNow = NSButton(title: "Not Now", target: self, action: #selector(notNowClicked))
        notNow.controlSize = .small
        notNow.frame = NSRect(x: size.width - 164, y: 10, width: 72, height: 24)
        let restore = NSButton(title: "Restore", target: self, action: #selector(restoreClicked))
        restore.controlSize = .small
        restore.bezelColor = .controlAccentColor
        restore.frame = NSRect(x: size.width - 86, y: 10, width: 72, height: 24)
        blur.addSubview(notNow)
        blur.addSubview(restore)

        panel.contentView = blur
        panel.orderFrontRegardless()
        self.panel = panel
    }

    /// Display UUID -> the name macOS shows ("iMac (AirPlay)"), for the
    /// displays attached now. Read at the moment of a change; the name of a
    /// display that just left comes from the previous read.
    public static func screenNames() -> [String: String] {
        var out: [String: String] = [:]
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue(),
                  let text = CFUUIDCreateString(nil, uuid) as String? else { continue }
            out[text] = screen.localizedName
        }
        return out
    }
}
