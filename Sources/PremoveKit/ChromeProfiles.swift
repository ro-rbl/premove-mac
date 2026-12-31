/// Which Chrome profile (account) a window belongs to, read from its title.
///
/// With more than one profile, Chrome titles every window
/// "<page> - Google Chrome - <profile name>", where the name reads like
/// "Alex", "Alex (example.org)" or "Work". Chrome's own profile list (its
/// Local State file) cannot be read — macOS refuses access to another app's
/// data — so the title is the only source, and it is already recorded.
public enum ChromeProfiles {
    public static let bundleID = "com.google.Chrome"
    static let marker = " - Google Chrome - "

    /// The profile name, or nil when the title does not say (a single-profile
    /// setup, a dialog such as "Restore pages?", or another app).
    public static func name(bundleID: String, title: String) -> String? {
        guard bundleID == Self.bundleID, let range = title.range(of: marker, options: .backwards) else { return nil }
        let name = String(title[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// The title without its " - Google Chrome - <profile>" tail.
    public static func pageTitle(bundleID: String, title: String) -> String {
        guard bundleID == Self.bundleID, let range = title.range(of: " - Google Chrome", options: .backwards)
        else { return title }
        return String(title[..<range.lowerBound])
    }

    /// Profiles the layout has Chrome windows for but which have no window
    /// open now, in a stable order. Each is opened before placement so its
    /// windows have something to match.
    public static func missing(recorded: [WindowRecord], live: [LiveWindow]) -> [String] {
        let wanted = Set(recorded.compactMap { name(bundleID: $0.bundleID, title: $0.title) })
        let open = Set(live.compactMap { name(bundleID: $0.bundleID, title: $0.title) })
        return wanted.subtracting(open).sorted()
    }
}
