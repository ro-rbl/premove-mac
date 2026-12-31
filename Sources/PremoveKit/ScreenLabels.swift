import Foundation

/// Labels for a screen chooser. A pop-up drops repeated titles, so two
/// screens with the same name ("LG") get the start of their UUID added and
/// stay two choices. A screen with no name shows its UUID.
public enum ScreenLabels {
    public static func labels(uuids: [String], names: [String: String]) -> [String] {
        let plain = uuids.map { names[$0] ?? $0 }
        return zip(uuids, plain).map { uuid, label in
            plain.filter { $0 == label }.count > 1 ? "\(label) (\(uuid.prefix(8)))" : label
        }
    }
}
