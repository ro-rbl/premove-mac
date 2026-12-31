import Foundation
import CoreGraphics
// CGDisplayCreateUUIDFromDisplayID is declared in ColorSync, not CoreGraphics.
import ColorSync
import PremoveKit

public struct DisplayTopology: DisplayTopologyProvider {

    public enum TopologyError: Error, CustomStringConvertible, Equatable {
        case unreadableDisplays(unreadable: Int, total: Int)
        case enumerationFailed

        public var description: String {
            switch self {
            case .enumerationFailed:
                return "CGGetActiveDisplayList failed; the display set could not be read at all."
            case .unreadableDisplays(let unreadable, let total):
                return "\(unreadable) of \(total) displays could not be read. "
                     + "Refusing to fingerprint a partial display set: a fingerprint computed from "
                     + "fewer displays than are attached will not match any saved profile, and the "
                     + "mismatch would look like 'no profile for this layout' rather than a failure."
            }
        }
    }

    public init() {}

    /// The pure half, extracted so it can be tested without a window server.
    ///
    /// Returns nil for a display that cannot be described — `CGDisplayBounds`
    /// can hand back a zero rect while a display is being reconfigured, and
    /// `Double(pixelWidth) / 0` is `inf`, which would land in the fingerprint
    /// string as "inf" and produce an id that never matches anything again.
    /// A display we cannot describe is reported, never guessed at.
    static func displayInfo(uuid: String,
                            bounds: CGRect,
                            pixelWidth: Int?,
                            pixelHeight: Int?,
                            isMain: Bool) -> DisplayInfo? {
        guard bounds.width > 0, bounds.height > 0 else { return nil }

        // Points, not pixels: CGDisplayBounds is already in points, and the
        // pixel width divided by it gives the backing scale.
        let scale: Double
        if let pixelWidth, pixelWidth > 0 {
            scale = Double(pixelWidth) / Double(bounds.width)
        } else {
            scale = 1
        }

        return DisplayInfo(uuid: uuid,
                           widthPx: pixelWidth ?? Int(bounds.width),
                           heightPx: pixelHeight ?? Int(bounds.height),
                           originX: Double(bounds.origin.x),
                           originY: Double(bounds.origin.y),
                           scale: scale,
                           isMain: isMain)
    }

    public func currentFingerprint() throws -> DisplayFingerprint {
        // Both CGError returns are checked, and the SECOND call's count is
        // the one that matters. Sizing `ids` from the first call and then
        // iterating the whole array means that if the display set shrinks
        // between the two calls — a monitor unplugged, a sleep/wake, exactly
        // the race this function is defending against — the tail stays
        // zero-initialised, display id 0 is treated as a real display, its
        // UUID read fails, and a phantom "unreadable display" makes this throw
        // even though every attached display enumerated perfectly.
        var available: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &available) == .success else {
            throw TopologyError.enumerationFailed
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(available))
        var returned: UInt32 = 0
        guard CGGetActiveDisplayList(available, &ids, &returned) == .success else {
            throw TopologyError.enumerationFailed
        }

        let main = CGMainDisplayID()
        var displays: [DisplayInfo] = []
        var unreadable = 0

        for id in ids.prefix(Int(returned)) {
            guard let uuidRef = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
                  let uuid = CFUUIDCreateString(nil, uuidRef) as String? else {
                unreadable += 1
                continue
            }
            let mode = CGDisplayCopyDisplayMode(id)
            guard let info = Self.displayInfo(uuid: uuid,
                                              bounds: CGDisplayBounds(id),
                                              pixelWidth: mode?.pixelWidth,
                                              pixelHeight: mode?.pixelHeight,
                                              isMain: id == main) else {
                unreadable += 1
                continue
            }
            displays.append(info)
        }

        // A compactMap here would silently drop the display and hand back a
        // fingerprint for a layout the user does not have.
        guard unreadable == 0 else {
            throw TopologyError.unreadableDisplays(unreadable: unreadable, total: Int(returned))
        }
        return DisplayFingerprint(displays: displays)
    }
}
