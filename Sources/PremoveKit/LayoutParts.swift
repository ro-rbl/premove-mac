import Foundation

/// The parts of a layout that Restore Only offers in the menu, each with the
/// selection it stands for. Named and numbered as the
/// command line and Mission Control do.
public struct LayoutParts: Equatable, Sendable {
    public struct Choice: Equatable, Sendable {
        public var title: String
        public var selection: RestoreSelection
        public init(title: String, selection: RestoreSelection) { self.title = title; self.selection = selection }
    }

    public var apps: [Choice]
    public var desktops: [Choice]
    public var screens: [Choice]

    public init(apps: [Choice] = [], desktops: [Choice] = [], screens: [Choice] = []) {
        self.apps = apps; self.desktops = desktops; self.screens = screens
    }

    public init(profile: Profile, numbering: DesktopNumbering?, screenNames: [String: String]) {
        apps = Dictionary(grouping: profile.windows, by: \.appName)
            .map { Choice(title: $0.key, selection: RestoreSelection(apps: Set($0.value.map(\.bundleID)),
                                                                    desktop: nil, display: nil)) }
            .sorted { ($0.title.lowercased(), $0.title) < ($1.title.lowercased(), $1.title) }
        desktops = Set(profile.windows.compactMap { record in
            record.spaceOrdinalOnDisplay.map { numbering.number(display: record.displayUUID, ordinal: $0) }
        }).sorted().map { Choice(title: "Desktop \($0)", selection: RestoreSelection(apps: nil, desktop: $0, display: nil)) }
        let uuids = Set(profile.windows.map(\.displayUUID)).sorted()
        screens = zip(uuids, ScreenLabels.labels(uuids: uuids, names: screenNames)).map { uuid, label in
            Choice(title: label, selection: RestoreSelection(apps: nil, desktop: nil, display: uuid))
        }
    }
}
