import Foundation
import ServiceManagement
import PremoveMenu

/// Registering Premove to start at login, and — the part that matters — being
/// honest about whether it actually is.
///
/// `SMAppService` is the only supported route on macOS 13+, and it has a state
/// a Bool cannot carry: the registration can exist while the user has switched
/// the app off in System Settings > General > Login Items. That reads back as
/// `.requiresApproval`, and treating it as "off" produces a toggle that does
/// nothing visible when clicked, because the registration it would create is
/// already there.
///
/// Registration is always confirmed by reading the status back. `register()`
/// throwing is not the same question as the login item existing afterwards, and
/// an issued instruction must not be reported as a completed one.
enum LoginItem {

    /// nil when this is not a real app bundle — running the binary straight out
    /// of `.build` has nothing to register, and `SMAppService` would be asked
    /// about a bundle identifier that launchd has never heard of.
    private static var service: SMAppService? {
        guard Bundle.main.bundleIdentifier != nil,
              Bundle.main.bundlePath.hasSuffix(".app") else { return nil }
        return SMAppService.mainApp
    }

    /// Why the row is or is not there, in one line, written to stderr at
    /// launch. `unavailable` is indistinguishable from "the feature is missing"
    /// from the menu alone.
    static func diagnosis() -> String {
        let path = Bundle.main.bundlePath
        guard let identifier = Bundle.main.bundleIdentifier else {
            return "login item: no bundle identifier (running at \(path))"
        }
        guard path.hasSuffix(".app") else {
            return "login item: not an app bundle (\(path))"
        }
        let raw = status(of: SMAppService.mainApp).map { "\($0)" } ?? "a status this build does not know"
        return "login item: \(identifier) at \(path) — SMAppService says \(raw), menu shows \(state())"
    }

    static func state() -> LaunchAtLoginState {
        guard let service else { return .unavailable }
        guard let status = status(of: service) else { return .unavailable }
        return LaunchAtLoginState(status: status)
    }

    /// The only place the platform enum is touched. nil for a status this build
    /// of the app has never seen, which is the one case where offering a tick
    /// box would be guessing.
    private static func status(of service: SMAppService) -> LaunchAtLoginState.Status? {
        switch service.status {
        case .enabled: return .enabled
        case .notRegistered: return .notRegistered
        case .requiresApproval: return .requiresApproval
        case .notFound: return .notFound
        @unknown default: return nil
        }
    }

    /// Returns what the state actually is afterwards, read back from launchd,
    /// plus an explanation when that is not what was asked for.
    static func set(_ wanted: Bool) -> (state: LaunchAtLoginState, problem: String?) {
        guard let service else {
            return (.unavailable, "Premove is not running from an app bundle, so it has no login item.")
        }
        do {
            if wanted {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            return (state(), "The system refused: \(error.localizedDescription)")
        }

        let now = state()
        switch (wanted, now) {
        case (true, .on), (false, .off):
            return (now, nil)
        case (true, .requiresApproval):
            // Not a failure. The registration exists; macOS is waiting for the
            // user to approve it, and only they can.
            return (now, "Premove is registered but switched off in Login Items. "
                       + "Turn it on in System Settings > General > Login Items.")
        default:
            return (now, "The login item did not change. launchd still reports it as \(now).")
        }
    }
}
