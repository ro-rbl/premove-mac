import Testing
import Foundation
import CoreGraphics
@testable import PremoveSystem
@testable import PremoveKit

@Test func retinaDisplayReportsBackingScaleTwo() {
    let info = DisplayTopology.displayInfo(uuid: "AAA",
                                           bounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                           pixelWidth: 2880, pixelHeight: 1800, isMain: true)
    #expect(info?.scale == 2)
    #expect(info?.widthPx == 2880)
    #expect(info?.heightPx == 1800)
    // bounds is in points, so the derived bounds must come back in points.
    #expect(info?.bounds == Rect(x: 0, y: 0, width: 1440, height: 900))
}

@Test func nonRetinaDisplayReportsScaleOne() {
    let info = DisplayTopology.displayInfo(uuid: "BBB",
                                           bounds: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
                                           pixelWidth: 1920, pixelHeight: 1080, isMain: false)
    #expect(info?.scale == 1)
    #expect(info?.originX == 1440)
}

@Test func missingDisplayModeFallsBackToPointDimensionsAtScaleOne() {
    let info = DisplayTopology.displayInfo(uuid: "CCC",
                                           bounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                           pixelWidth: nil, pixelHeight: nil, isMain: false)
    #expect(info?.scale == 1)
    #expect(info?.widthPx == 1440)
    #expect(info?.heightPx == 900)
}

@Test func zeroSizedBoundsIsUnreadableRatherThanInfiniteScale() {
    // A display mid-reconfiguration reports a zero rect. Dividing by it gives
    // `inf`, which would be interpolated into the fingerprint string and
    // produce an id that never matches anything again.
    let info = DisplayTopology.displayInfo(uuid: "DDD",
                                           bounds: CGRect(x: 0, y: 0, width: 0, height: 0),
                                           pixelWidth: 2880, pixelHeight: 1800, isMain: false)
    #expect(info == nil)
}

@Test func zeroPixelWidthDoesNotProduceScaleZero() {
    let info = DisplayTopology.displayInfo(uuid: "EEE",
                                           bounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                           pixelWidth: 0, pixelHeight: 0, isMain: false)
    #expect(info?.scale == 1)
}

/// Opt-in, because it asserts against one specific machine's hardware.
///
/// Left ungated it fails deterministically for anyone else and on any headless
/// CI runner, where `CGGetActiveDisplayList` returns no displays at all. A
/// test that goes red for reasons unrelated to the change under review teaches
/// people to ignore red, which costs more than this test is worth.
///
/// Run it with:
///   PREMOVE_LIVE_TESTS=1 swift test
/// The expected display UUID is optional and comes from the environment
/// (PREMOVE_EXPECTED_DISPLAY_UUID), so it is not baked in.
@Test(.enabled(if: ProcessInfo.processInfo.environment["PREMOVE_LIVE_TESTS"] != nil))
func realDisplayEnumerationMatchesThisMachine() throws {
    let topology = DisplayTopology()
    let first = try topology.currentFingerprint()
    let second = try topology.currentFingerprint()

    #expect(!first.displays.isEmpty)
    if let expected = ProcessInfo.processInfo.environment["PREMOVE_EXPECTED_DISPLAY_UUID"] {
        #expect(first.displays.contains { $0.uuid == expected })
    }
    #expect(first.displays.allSatisfy { $0.scale >= 1 && $0.scale <= 4 })
    #expect(first.displays.contains { $0.isMain })
    // Called twice with nothing changed, the fingerprint must be identical --
    // an unstable id silently stops matching every saved profile.
    #expect(first.id == second.id)
}
