import Foundation

/// The folder each Finder window shows. Accessibility does not say
/// (`AXDocument` is nil on every Finder window, measured), but
/// Finder's scripting interface does, keyed by an `id` that IS the window's
/// CGWindowID (measured: the same ten numbers both ways).
public enum FinderFolders {
    public static let bundleID = "com.apple.finder"

    /// One URL as Finder gives it, turned back into a path and encoded the way
    /// every saved layout's folders were (the form `parse` gives), so matching
    /// by folder does not change. nil when it is not a folder on disk.
    public static func folder(fromURL text: String) -> String? {
        guard text.hasPrefix("file://"), let url = URL(string: text), url.isFileURL else { return nil }
        return URL(fileURLWithPath: url.path, isDirectory: true).absoluteString
    }

    /// The answers to "id of every window" and "folder of every window", asked
    /// one after the other. nil when the windows changed in between
    /// (`idsAfter` asks again), since a folder could then go to the wrong one.
    public static func pair(ids: [UInt32], urls: [String?], idsAfter: [UInt32]) -> [UInt32: String]? {
        guard ids == idsAfter, ids.count == urls.count else { return nil }
        var result: [UInt32: String] = [:]
        for (id, url) in zip(ids, urls) { result[id] = url.flatMap(folder(fromURL:)) }
        return result
    }

    /// Window id → folder as a file URL string, the form `documentURL` uses,
    /// from one "<id>\t<POSIX path>" line per window. This fixes the stored
    /// form: the tests hold `folder(fromURL:)` to the same text.
    public static func parse(_ output: String) -> [UInt32: String] {
        var result: [UInt32: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let id = UInt32(parts[0].trimmingCharacters(in: .whitespaces)),
                  parts[1].hasPrefix("/") else { continue }
            result[id] = URL(fileURLWithPath: String(parts[1]), isDirectory: true).absoluteString
        }
        return result
    }

    /// Fills in the folder of every Finder window that has none.
    public static func fill(_ windows: [LiveWindow], folders: [UInt32: String]) -> [LiveWindow] {
        guard !folders.isEmpty else { return windows }
        return windows.map { window in
            guard window.bundleID == bundleID, window.documentURL == nil,
                  let folder = folders[window.id] else { return window }
            var copy = window
            copy.documentURL = folder
            return copy
        }
    }

    /// Script that opens a NEW Finder window on `path` and returns its id.
    /// `open` would not do: Finder brings forward a window already showing
    /// that folder, and four recorded windows on one folder came back as one.
    public static func newWindowScript(path: String) -> String {
        let quoted = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return """
            with timeout of 5 seconds
            tell application "Finder" to return id of (make new Finder window to (POSIX file "\(quoted)" as alias))
            end timeout
            """
    }
}
