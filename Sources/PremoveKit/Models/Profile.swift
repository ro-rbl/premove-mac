import Foundation

public let currentSchemaVersion = 1

/// 1-based position of a space within its display's ordered user spaces.
/// Profiles store this ordinal rather than the raw CGS space ID, because
/// space IDs are not stable across logout or restart — the very event this
/// app exists to recover from.
public func ordinal(of spaceID: UInt64, in userSpaces: [UInt64]) -> Int? {
    guard let index = userSpaces.firstIndex(of: spaceID) else { return nil }
    return index + 1
}

public enum ProfileDecodingError: Error, CustomStringConvertible, Equatable {
    case unsupportedSchemaVersion(found: Int, supported: Int)

    public var description: String {
        switch self {
        case .unsupportedSchemaVersion(let found, let supported):
            return "profile uses schema version \(found); this build understands \(supported). "
                 + "Refusing to read it rather than guess at fields it may have renamed or removed."
        }
    }
}

public struct Profile: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var updatedAt: Date
    public var displayFingerprint: DisplayFingerprint
    public var windows: [WindowRecord]
    /// Optional, and additive: every profile already on disk lacks the field.
    /// Decoding it as required would make the entire saved library fail to
    /// load on upgrade. It needs no schema bump for the same reason — an older
    /// build reading a newer profile still decodes every field it knows, while
    /// a bump would make those profiles refuse to load outright.
    public var hotkey: Hotkey?
    /// Each display's desktop count at record time, in Mission Control's
    /// order, so the data sheet can say "Desktop 7" as Mission Control did —
    /// even after the iMac is unplugged and the counts change. Optional and
    /// additive like `hotkey`: older layouts lack it and show per-display numbers.
    public var desktopNumbering: DesktopNumbering?
    /// Apps that did not hand over all their windows when the layout was
    /// recorded (Accessibility listed fewer than were on screen). Their live
    /// windows are not "windows the layout lacks": a restore leaves them where
    /// they are instead of moving them aside or hiding the app. Measured:
    /// Fusion answered with 0 windows while a layout was recorded, and the
    /// restore then carried its three windows to the spare desktop.
    /// Optional and additive like `hotkey`.
    public var unreadableBundles: [String]?

    public init(id: UUID = UUID(), name: String, createdAt: Date = Date(), updatedAt: Date = Date(),
                displayFingerprint: DisplayFingerprint, windows: [WindowRecord],
                hotkey: Hotkey? = nil) {
        self.schemaVersion = currentSchemaVersion
        self.id = id; self.name = name
        self.createdAt = createdAt; self.updatedAt = updatedAt
        self.displayFingerprint = displayFingerprint; self.windows = windows
        self.hotkey = hotkey
    }

    /// A profile written by a future build must not decode as if it were this
    /// one. Enough keys would usually overlap for decoding to "succeed",
    /// producing a Profile that reports its own schemaVersion while every
    /// field is read under this version's rules — a corrupted read presented
    /// as a clean success. Refuse instead, and say what was found.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .schemaVersion)
        guard version == currentSchemaVersion else {
            throw ProfileDecodingError.unsupportedSchemaVersion(found: version,
                                                               supported: currentSchemaVersion)
        }
        self.schemaVersion = version
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        self.displayFingerprint = try container.decode(DisplayFingerprint.self, forKey: .displayFingerprint)
        self.windows = try container.decode([WindowRecord].self, forKey: .windows)
        self.hotkey = try container.decodeIfPresent(Hotkey.self, forKey: .hotkey)
        self.desktopNumbering = try container.decodeIfPresent(DesktopNumbering.self, forKey: .desktopNumbering)
        self.unreadableBundles = try container.decodeIfPresent([String].self, forKey: .unreadableBundles)
    }
}
