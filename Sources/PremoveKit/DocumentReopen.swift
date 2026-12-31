import Foundation

extension WindowRecord {
    func with(documentURL: String?) -> WindowRecord {
        var copy = self
        copy.documentURL = documentURL
        return copy
    }
}

/// Reopening windows that were open when a layout was recorded and are not
/// now, such as the second of two Xcode projects. Only windows whose app
/// reported a file can come back; a Chrome tab, a terminal or an unsaved
/// document has nothing to reopen.
public enum DocumentReopen {
    public static let xcodeBundleID = "com.apple.dt.Xcode"

    /// The recorded windows to reopen: no live window matched them, they have a
    /// file, and that file is not already open in the same app (its title may
    /// have changed since). Each file once.
    public static func missing(recorded: [WindowRecord], live: [LiveWindow]) -> [WindowRecord] {
        let open = Set(live.compactMap { w in w.documentURL.map { "\(w.bundleID)|\($0)" } })
        var seen = Set<String>()
        return Matcher.match(records: recorded, live: live).unmatchedRecords.filter { record in
            // Files only: Chrome reports its tab's web address here.
            guard let file = record.documentURL, file.hasPrefix("file://") else { return false }
            // Finder brings forward a window already on that folder rather
            // than opening another; `WindowReopen` opens Finder windows.
            guard record.bundleID != FinderFolders.bundleID else { return false }
            let key = "\(record.bundleID)|\(file)"
            return !open.contains(key) && seen.insert(key).inserted
        }
    }

    /// What to open for `file`. For Xcode, a window can report the source file
    /// in its editor rather than its project (measured: "CanvasView.swift"
    /// beside "sketch.xcodeproj"), and opening that file alone does not bring
    /// the project back — so look upward for the nearest workspace, project or
    /// package. Anything else, or nothing found, opens as recorded.
    /// `list` names a folder's entries (injected so this is testable).
    public static func target(for file: URL, bundleID: String, list: (URL) -> [String]?) -> URL {
        guard bundleID == xcodeBundleID else { return file }
        let projectish = ["xcodeproj", "xcworkspace", "playground", "swiftpm"]
        if projectish.contains(file.pathExtension) || file.lastPathComponent == "Package.swift" { return file }
        var dir = file.deletingLastPathComponent()
        for _ in 0..<8 {
            if let entries = list(dir) {
                if let ws = entries.sorted().first(where: { $0.hasSuffix(".xcworkspace") }) {
                    return dir.appendingPathComponent(ws)
                }
                if let proj = entries.sorted().first(where: { $0.hasSuffix(".xcodeproj") }) {
                    return dir.appendingPathComponent(proj)
                }
                if entries.contains("Package.swift") { return dir.appendingPathComponent("Package.swift") }
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }
        return file
    }
}
