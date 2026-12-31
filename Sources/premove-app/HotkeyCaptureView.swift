import AppKit
import PremoveKit

/// Records the next key combination the user presses, and shows it back.
///
/// `performKeyEquivalent` is overridden as well as `keyDown` because a chord
/// containing ⌘ never reaches `keyDown` in a dialog: AppKit offers it to the
/// window's key equivalents first, where ⌘-anything is liable to be claimed by a
/// button. Capturing there and returning `true` is what makes ⌘-based shortcuts
/// assignable at all — without it, the common case silently does nothing and the
/// field looks broken.
final class HotkeyCaptureView: NSView {

    var captured: Hotkey? { didSet { needsDisplay = true } }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Escape is how the user cancels the dialog; swallowing it would trap
        // them in a panel whose only exit is the mouse.
        guard event.keyCode != 53 else { return false }
        return record(event)
    }

    override func keyDown(with event: NSEvent) {
        guard event.keyCode != 53 else { super.keyDown(with: event); return }
        _ = record(event)
    }

    private func record(_ event: NSEvent) -> Bool {
        var modifiers: [Hotkey.Modifier] = []
        let flags = event.modifierFlags
        if flags.contains(.control) { modifiers.append(.control) }
        if flags.contains(.option) { modifiers.append(.option) }
        if flags.contains(.shift) { modifiers.append(.shift) }
        if flags.contains(.command) { modifiers.append(.command) }
        captured = Hotkey(keyCode: UInt32(event.keyCode), modifiers: modifiers)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let background = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
        (window?.firstResponder === self ? NSColor.controlAccentColor.withAlphaComponent(0.12)
                                         : NSColor.unemphasizedSelectedContentBackgroundColor).setFill()
        background.fill()
        (window?.firstResponder === self ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        background.lineWidth = window?.firstResponder === self ? 2 : 1
        background.stroke()

        // The invalid case is shown rather than rejected silently: the user sees
        // what they pressed AND why it will not be accepted, instead of a field
        // that appears not to register the keypress at all.
        let text: String
        let colour: NSColor
        switch captured {
        case let key? where key.isValid:
            text = key.displayString
            colour = .labelColor
        case let key?:
            text = key.displayString + "  — needs ⌃, ⌥ or ⌘"
            colour = .systemRed
        case nil:
            text = "Press a key combination"
            colour = .secondaryLabelColor
        }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .medium),
            .foregroundColor: colour,
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2,
                              y: (bounds.height - size.height) / 2),
                  withAttributes: attributes)
    }
}
