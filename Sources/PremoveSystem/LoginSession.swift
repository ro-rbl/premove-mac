import Darwin
import Foundation
import Security

/// The user's login, as text that is another one after every restart and
/// every log in. What macOS gets wrong for one login, such as refusing drags
/// (`UngrabbableApp`), is remembered with it, so it is not held against the next.
public enum LoginSession {
    /// Nil when it cannot be read.
    public static var id: String? { id(boot: bootSession(), audit: auditSession()) }

    /// Both parts are needed: macOS numbers logins afresh after a restart, and
    /// a log out changes only that number.
    static func id(boot: String?, audit: UInt32?) -> String? {
        guard let boot, !boot.isEmpty, let audit else { return nil }
        return "\(boot)/\(audit)"
    }

    private static func bootSession() -> String? {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 else { return nil }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    private static func auditSession() -> UInt32? {
        var id = SecuritySessionId(), attributes = SessionAttributeBits()
        return SessionGetInfo(callerSecuritySession, &id, &attributes) == errSessionSuccess ? id : nil
    }
}
