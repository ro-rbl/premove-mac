/// A saved layout as a readable sheet: one row per window, every number the
/// restore will use. `premove sheet <name>` prints it; `--csv` for a
/// spreadsheet.
public enum LayoutSheet {
    public static let columns = ["App", "Title", "Chrome profile", "Desktop", "X", "Y", "Width", "Height", "State"]

    public static func rows(_ profile: Profile) -> [[String]] {
        func desktop(_ w: WindowRecord) -> Int {
            w.spaceOrdinalOnDisplay.map { profile.desktopNumbering.number(display: w.displayUUID, ordinal: $0) } ?? .max
        }
        return profile.windows
            .sorted {
                (desktop($0), $0.appName, $0.indexInApp) < (desktop($1), $1.appName, $1.indexInApp)
            }
            .map { w in
                var state: [String] = []
                if w.isMinimized { state.append("minimized") }
                if w.isFullScreen { state.append("full screen") }
                if w.isHidden { state.append("hidden") }
                let f = w.frameInDisplay
                return [w.appName,
                        ChromeProfiles.pageTitle(bundleID: w.bundleID, title: w.title),
                        ChromeProfiles.name(bundleID: w.bundleID, title: w.title) ?? "",
                        w.spaceOrdinalOnDisplay.map {
                            String(profile.desktopNumbering.number(display: w.displayUUID, ordinal: $0))
                        } ?? "?",
                        "\(Int(f.x))", "\(Int(f.y))", "\(Int(f.width))", "\(Int(f.height))",
                        state.isEmpty ? "normal" : state.joined(separator: ", ")]
            }
    }

    public static func markdown(_ profile: Profile) -> String {
        func cell(_ s: String) -> String {
            s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
        }
        var lines = ["# \(profile.name) — \(profile.windows.count) window(s), "
                     + "\(profile.displayFingerprint.displays.count) display(s), recorded \(profile.updatedAt)", "",
                     "| " + columns.joined(separator: " | ") + " |",
                     "|" + String(repeating: "---|", count: columns.count)]
        lines += rows(profile).map { "| " + $0.map(cell).joined(separator: " | ") + " |" }
        return lines.joined(separator: "\n")
    }

    public static func csv(_ profile: Profile) -> String {
        func field(_ s: String) -> String {
            s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" })
                ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
        }
        return ([columns] + rows(profile)).map { $0.map(field).joined(separator: ",") }.joined(separator: "\n")
    }
}
