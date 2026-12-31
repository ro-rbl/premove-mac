import AppKit
import Foundation

/// A running app's version, as an ungrabbable app is remembered by it
///: an update clears the memory.
public enum AppVersion {
    /// "1.2 (345)", or whichever part exists; nil when neither does.
    public static func of(bundleID: String) -> String? {
        guard let url = RunningApps.matching(bundleID: bundleID).first?.bundleURL else { return nil }
        return read(bundleURL: url)
    }

    /// Read from the file every time: `Bundle` caches Info.plist per path,
    /// so the menu bar app, running for days, kept an updated app's old
    /// version and never let its entry expire.
    static func read(bundleURL url: URL) -> String? {
        let plist = url.appendingPathComponent("Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: plist) as? [String: Any] else { return nil }
        return format(short: info["CFBundleShortVersionString"] as? String, build: info["CFBundleVersion"] as? String)
    }

    static func format(short: String?, build: String?) -> String? {
        func clean(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return nil }
            return t
        }
        switch (clean(short), clean(build)) {
        case let (s?, b?): return "\(s) (\(b))"
        case let (s?, nil): return s
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }
}
