import AppKit
import Carbon.HIToolbox
import PremoveKit

/// Registers each profile's global shortcut and says which ones the system
/// refused.
///
/// Carbon rather than an event tap, deliberately: `RegisterEventHotKey` needs no
/// Input Monitoring permission, where a tap does. This app already asks for
/// Accessibility and does not collect permissions it can avoid.
///
/// `RunLoop.run` does NOT dispatch Carbon events — only something calling
/// `ReceiveNextEvent` does — so a process that pumps only CFRunLoop never sees
/// a hotkey. `NSApplication`'s own loop DOES dispatch them, which is why this
/// class installs a handler and nothing more: the app's run loop is the pump.
@MainActor
public final class HotkeyCenter {

    public struct Failure: Equatable, Sendable {
        public var profile: String
        public var reason: String
    }

    private var handlerRef: EventHandlerRef?
    private var registered: [EventHotKeyRef] = []
    /// Carbon hot key id -> profile name. The C callback cannot capture context,
    /// so the id is the only thing carried through the event.
    private var namesByID: [UInt32: String] = [:]
    private var nextID: UInt32 = 1
    private var onFire: ((String) -> Void)?

    public init() {}

    /// Carbon's modifier mask for a stored hotkey.
    ///
    /// Pure and tested: a mis-mapped bit does not fail, it silently registers a
    /// DIFFERENT chord, and the user finds out by pressing theirs and getting
    /// nothing.
    /// nonisolated: a pure bit mapping with no main-actor requirement, so it
    /// stays directly testable.
    public nonisolated static func carbonModifiers(_ modifiers: [Hotkey.Modifier]) -> UInt32 {
        var mask: UInt32 = 0
        for modifier in modifiers {
            switch modifier {
            case .control: mask |= UInt32(controlKey)
            case .option:  mask |= UInt32(optionKey)
            case .shift:   mask |= UInt32(shiftKey)
            case .command: mask |= UInt32(cmdKey)
            }
        }
        return mask
    }

    /// Replaces every existing registration with exactly `assignments`.
    ///
    /// Replace rather than add: a profile renamed, deleted, or given a different
    /// chord would otherwise leave its old registration live, and the user would
    /// keep triggering a layout they thought they had changed.
    @discardableResult
    public func register(_ assignments: [String: Hotkey],
                         onFire: @escaping (String) -> Void) -> [Failure] {
        unregisterAll()
        self.onFire = onFire
        guard !assignments.isEmpty else { return [] }

        installHandlerIfNeeded()
        var failures: [Failure] = []
        // Sorted so two runs with the same profiles register in the same order,
        // and so a conflict resolves the same way every launch rather than
        // depending on dictionary iteration.
        for (name, hotkey) in assignments.sorted(by: { $0.key < $1.key }) {
            guard hotkey.isValid else {
                failures.append(Failure(profile: name,
                                        reason: "\(hotkey.displayString) has no ⌃, ⌥ or ⌘, so it would "
                                              + "take that key from every app."))
                continue
            }
            let id = nextID
            nextID += 1
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(hotkey.keyCode,
                                             Self.carbonModifiers(hotkey.modifiers),
                                             EventHotKeyID(signature: OSType(0x504D5645), id: id),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                registered.append(ref)
                namesByID[id] = name
            } else {
                // Almost always means something else already owns the chord.
                // Reported rather than swallowed: a shortcut that silently does
                // nothing is indistinguishable from a broken app.
                failures.append(Failure(profile: name,
                                        reason: "the system refused \(hotkey.displayString) "
                                              + "(error \(status)); another app may already use it."))
            }
        }
        return failures
    }

    public func unregisterAll() {
        for ref in registered { UnregisterEventHotKey(ref) }
        registered.removeAll()
        namesByID.removeAll()
    }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return noErr }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                    EventParamType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr else {
                return noErr
            }
            let center = Unmanaged<HotkeyCenter>.fromOpaque(userData).takeUnretainedValue()
            // Carbon dispatches on the main thread, but assumeIsolated states
            // that rather than leaving it implied.
            MainActor.assumeIsolated { center.fire(id.id) }
            return noErr
        }, 1, &spec, context, &handlerRef)
    }

    private func fire(_ id: UInt32) {
        guard let name = namesByID[id] else { return }
        onFire?(name)
    }
}
