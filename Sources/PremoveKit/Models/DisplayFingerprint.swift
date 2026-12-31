import Foundation
import CryptoKit

public struct DisplayInfo: Codable, Equatable, Sendable {
    public var uuid: String
    public var widthPx: Int
    public var heightPx: Int
    public var originX: Double
    public var originY: Double
    public var scale: Double
    public var isMain: Bool

    public init(uuid: String, widthPx: Int, heightPx: Int,
                originX: Double, originY: Double, scale: Double, isMain: Bool) {
        self.uuid = uuid; self.widthPx = widthPx; self.heightPx = heightPx
        self.originX = originX; self.originY = originY; self.scale = scale; self.isMain = isMain
    }

    public var bounds: Rect {
        Rect(x: originX, y: originY, width: Double(widthPx) / scale, height: Double(heightPx) / scale)
    }

    var fingerprintComponent: String {
        "\(uuid):\(widthPx)x\(heightPx)@\(scale)+\(originX),\(originY)"
    }
}

public struct DisplayFingerprint: Codable, Equatable, Sendable {
    /// `private(set)` on purpose. `id` is only order-independent because this
    /// array is sorted, so letting a caller append to it would quietly break
    /// the one guarantee the type exists to provide.
    public private(set) var displays: [DisplayInfo]

    public init(displays: [DisplayInfo]) {
        self.displays = displays.sorted { $0.uuid < $1.uuid }
    }

    /// Synthesized `Decodable` would assign straight into `displays` and skip
    /// the sort above, so a profile whose JSON lists displays in a different
    /// order would fingerprint differently and be reported as "no matching
    /// profile" for a display set that is in fact identical. Decoding is
    /// routed back through `init(displays:)` to close that.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(displays: try container.decode([DisplayInfo].self, forKey: .displays))
    }

    /// Order-independent identity of the attached display set. Sorting happens
    /// in `init`, so two fingerprints built from the same displays in a
    /// different order hash identically — the OS does not promise a stable
    /// enumeration order across reboots, which is exactly when this is read.
    public var id: String {
        let joined = displays.map(\.fingerprintComponent).joined(separator: "|")
        let digest = SHA256.hash(data: Data(joined.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public func display(withUUID uuid: String) -> DisplayInfo? {
        displays.first { $0.uuid == uuid }
    }

    /// Whether a layout recorded on `other` may be restored here: exactly the
    /// same displays, by UUID — none missing, none added.
    ///
    /// Deliberately NOT `id ==`. The id also hashes each display's position and
    /// resolution, so dragging the iMac to the MacBook's other side in System
    /// Settings made every layout refuse. Frames are stored relative to their
    /// display, so a moved display still gets its windows in the right place.
    /// `id` itself is left alone: every saved layout hashes through it.
    public func sameDisplays(as other: DisplayFingerprint) -> Bool {
        Set(displays.map(\.uuid)) == Set(other.displays.map(\.uuid))
    }

    /// Displays the recording had that are gone now, and ones attached now
    /// that it did not have — so a refusal can say which screen to plug in.
    public func difference(from recorded: DisplayFingerprint)
        -> (missing: [DisplayInfo], added: [DisplayInfo]) {
        let now = Set(displays.map(\.uuid)), then = Set(recorded.displays.map(\.uuid))
        return (recorded.displays.filter { !now.contains($0.uuid) },
                displays.filter { !then.contains($0.uuid) })
    }

    /// Displays present both times whose resolution or scale changed. Their
    /// recorded frames may no longer fit, which the user is told rather than
    /// refused over. A move alone is not a change: frames are display-relative.
    public func changedDisplays(since recorded: DisplayFingerprint)
        -> [(then: DisplayInfo, now: DisplayInfo)] {
        displays.compactMap { now in
            guard let then = recorded.display(withUUID: now.uuid),
                  then.widthPx != now.widthPx || then.heightPx != now.heightPx || then.scale != now.scale
            else { return nil }
            return (then, now)
        }
    }

    /// One line per display whose size or scale changed since `recorded`.
    public static func changeNotes(recorded: DisplayFingerprint, now: DisplayFingerprint) -> [String] {
        now.changedDisplays(since: recorded).map { change in
            "Display \(change.now.shortName) was \(change.then.sizeText) when this layout was recorded "
                + "and is \(change.now.sizeText) now; windows on it may not fit exactly."
        }
    }

    /// Why a layout recorded on `recorded` cannot be restored on `now`, or nil
    /// when it can. Names the displays to plug in or unplug.
    public static func mismatchMessage(recorded: DisplayFingerprint, now: DisplayFingerprint) -> String? {
        guard !now.sameDisplays(as: recorded) else { return nil }
        let diff = now.difference(from: recorded)
        var lines = ["This layout was recorded with \(recorded.displays.count) display(s); "
                     + "\(now.displays.count) connected now."]
        if !diff.missing.isEmpty {
            lines.append("  not connected: " + diff.missing.map(\.label).joined(separator: ", "))
        }
        if !diff.added.isEmpty {
            lines.append("  not in this layout: " + diff.added.map(\.label).joined(separator: ", "))
        }
        lines.append("Connect the same displays, or record a layout for this set of displays.")
        return lines.joined(separator: "\n")
    }
}

extension DisplayInfo {
    /// The UUID's first block: enough to tell the user's displays apart.
    var shortName: String { String(uuid.prefix(8)) }
    var sizeText: String { "\(widthPx)x\(heightPx)" }
    var label: String { "\(shortName) (\(sizeText)\(isMain ? ", main" : ""))" }
}
