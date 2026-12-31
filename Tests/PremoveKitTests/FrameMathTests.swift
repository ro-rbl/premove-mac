import Testing
@testable import PremoveKit

private let builtIn = DisplayInfo(uuid: "AAA", widthPx: 1440, heightPx: 900,
                                  originX: 0, originY: 0, scale: 1, isMain: true)
private let external = DisplayInfo(uuid: "BBB", widthPx: 1920, heightPx: 1080,
                                   originX: 1440, originY: 0, scale: 1, isMain: false)

@Test func windowIsAssignedToTheDisplayItOverlapsMost() {
    // Straddles the bezel: 100pt on the built-in, 300pt on the external.
    let straddling = Rect(x: 1340, y: 100, width: 400, height: 300)
    #expect(FrameMath.display(containing: straddling, in: [builtIn, external])?.uuid == "BBB")
}

@Test func displayRelativeConversionRoundTrips() {
    let global = Rect(x: 1500, y: 200, width: 800, height: 600)
    let relative = FrameMath.toDisplayRelative(global, display: external)
    #expect(relative == Rect(x: 60, y: 200, width: 800, height: 600))
    #expect(FrameMath.toGlobal(relative, display: external) == global)
}

@Test func windowOnNoDisplayReturnsNil() {
    let offscreen = Rect(x: 9000, y: 9000, width: 100, height: 100)
    #expect(FrameMath.display(containing: offscreen, in: [builtIn, external]) == nil)
}
