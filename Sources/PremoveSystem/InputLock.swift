import Foundation
import CoreGraphics

/// Swallows the user's clicks, keys and scrolling while windows are being
/// moved, lets Premove's own synthetic events through, and watches for Esc.
///
/// Measured: an active session tap drops other
/// processes' clicks and keys and passes events carrying `marker`; Esc is seen.
/// It CANNOT stop the cursor moving — the window server moves the pointer
/// before any tap sees the event — which is why the mover also detaches the
/// physical mouse (`CGAssociateMouseAndMouseCursorPosition`).
///
/// Safety: the tap lives on its own thread and is removed by `stop()`, by a
/// hard deadline whatever else happens, and by the process exiting (a tap does
/// not outlive its process). Input can never stay blocked.
public final class InputLock: @unchecked Sendable {
    /// Stamped into `eventSourceUserData` on every event Premove posts.
    public static let marker: Int64 = 0x5052_4D56   // "PRMV"

    private let state = NSLock()
    private var esc = false
    /// Set by the user's Esc: from then on nothing is swallowed, whatever the
    /// restore is still doing. The restore stops at its next check.
    private var released = false
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?

    public init() {}

    public var escPressed: Bool { state.withLock { esc } }

    /// Starts blocking. False when the tap could not be created (no
    /// Accessibility permission): moves then run unblocked, Esc unavailable.
    @discardableResult
    public func start(deadline seconds: TimeInterval) -> Bool {
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .mouseMoved,
                                    .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                    .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                                    .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: InputLock.callback, userInfo: me) else { return false }
        state.withLock { self.tap = tap }
        InputSafety.install()
        InputSafety.track(tap)
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            self?.state.withLock { self?.runLoop = CFRunLoopGetCurrent() }
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "premove.inputlock"
        thread.start()
        ready.wait()
        // The deadline gives back the mouse too, not only the keyboard: the
        // mover detaches the physical mouse, and stopping the tap alone left
        // the pointer frozen. `weak`: a lock already finished and released
        // must not reach into a later restore.
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self else { return }
            self.stop()
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        return true
    }

    /// Idempotent; safe from any thread.
    public func stop() {
        let (tap, loop) = state.withLock { () -> (CFMachPort?, CFRunLoop?) in
            defer { self.tap = nil; self.runLoop = nil }
            return (self.tap, self.runLoop)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            InputSafety.untrack()
        }
        if let loop { CFRunLoopStop(loop) }
    }

    deinit { stop() }

    private static let callback: CGEventTapCallBack = { _, type, event, info in
        guard let info else { return Unmanaged.passUnretained(event) }
        let lock = Unmanaged<InputLock>.fromOpaque(info).takeUnretainedValue()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = lock.state.withLock({ lock.tap }) { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        let verdict = decide(isKeyDown: type == .keyDown,
                             keycode: event.getIntegerValueField(.keyboardEventKeycode),
                             userData: event.getIntegerValueField(.eventSourceUserData),
                             released: lock.state.withLock { lock.released })
        if verdict.escape {
            // Input back NOW, not when the restore next looks: otherwise Esc
            // seems to do nothing through a long scan.
            lock.state.withLock { lock.esc = true; lock.released = true }
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        return verdict.pass ? Unmanaged.passUnretained(event) : nil
    }

    /// The tap's decision over plain values. Premove's own events — marked —
    /// always pass and are never read as Esc, so the Esc it presses to take a
    /// window out of full screen cannot stop the restore. Everything else is
    /// swallowed; the user's Esc additionally means stop.
    static func decide(isKeyDown: Bool, keycode: Int64, userData: Int64,
                       released: Bool = false) -> (pass: Bool, escape: Bool) {
        if userData == marker { return (true, false) }
        if released { return (true, false) }
        return (false, isKeyDown && keycode == 53)
    }
}

/// Gives the user their mouse and keyboard back if Premove is quit or crashes
/// in the middle of a restore.
///
/// During a restore the physical mouse is detached from the cursor and an
/// event tap swallows input. `defer` blocks undo both — but a signal (quit,
/// Ctrl-C, a crash) skips every `defer`. These handlers re-attach the mouse
/// and disable the tap, then let the signal do what it would have done.
///
/// Cannot cover SIGKILL (`kill -9`, Force Quit's last resort): nothing runs.
/// The tap dies with the process regardless; whether the window server
/// re-attaches the mouse for a dead process is unmeasured.
public enum InputSafety {
    nonisolated(unsafe) private static var installed = false
    nonisolated(unsafe) private static var activeTap: CFMachPort?

    static let signals: [Int32] = [SIGTERM, SIGINT, SIGHUP, SIGQUIT, SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP]

    /// Idempotent. Installed the first time an input lock starts.
    public static func install() {
        guard !installed else { return }
        installed = true
        for sig in signals { signal(sig, InputSafety.handler) }
        atexit { InputSafety.releaseInput() }
    }

    static func track(_ tap: CFMachPort) { activeTap = tap }
    static func untrack() { activeTap = nil }

    /// Mouse re-attached, tap off. Safe to call more than once.
    public static func releaseInput() {
        CGAssociateMouseAndMouseCursorPosition(1)
        if let tap = activeTap { CGEvent.tapEnable(tap: tap, enable: false) }
    }

    private static let handler: @convention(c) (Int32) -> Void = { sig in
        InputSafety.releaseInput()
        // Then do what the signal would have done: quit, or crash with a report.
        signal(sig, SIG_DFL)
        raise(sig)
    }
}
