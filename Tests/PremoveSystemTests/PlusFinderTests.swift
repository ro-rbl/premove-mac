import Testing
import Foundation
import ImageIO
@testable import PremoveSystem

// Mission Control's "+" (add a desktop) is not exposed to Accessibility, and
// its height differs by display and by how the desktop strip is drawn:
// measured at 78pt down on an iMac (main, 1920x1080) and 102pt down on a
// MacBook (not main), against 126pt on the same MacBook as main. A fixed spot
// can hit empty strip, so the "+" is found in a screenshot of the display's
// top-right corner.
// Fixtures: 400x240pt regions at 2x, the display's top-right corner. The right
// 80pt, the only part `find` looks at, are real screenshots of Mission Control;
// the rest is painted over.

private func fixture(_ name: String) -> (pixels: [UInt8], width: Int, height: Int) {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name)")
    let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
    return PlusFinder.brightness(of: CGImageSourceCreateImageAtIndex(source, 0, nil)!)
}

@Test func theImacsPlusIsFoundWhereItWasMeasured() {
    let image = fixture("mission-control-imac-main.png")      // snow at the bottom right
    let plus = PlusFinder.find(brightness: image.pixels, width: image.width, height: image.height,
                               pointsPerPixel: 400.0 / Double(image.width))
    #expect(plus.map { abs($0.x - 374) < 3 && abs($0.y - 77.5) < 3 } == true)
}

@Test func theMacbooksPlusIsFoundWhereItWasMeasured() {
    let image = fixture("mission-control-macbook-second.png")
    let plus = PlusFinder.find(brightness: image.pixels, width: image.width, height: image.height,
                               pointsPerPixel: 400.0 / Double(image.width))
    #expect(plus.map { abs($0.x - 374) < 3 && abs($0.y - 102.5) < 3 } == true)
}

@Test func aDarkImageHasNoPlus() {
    // What a screenshot without Screen Recording can look like: no false match.
    #expect(PlusFinder.find(brightness: [UInt8](repeating: 40, count: 800 * 480), width: 800, height: 480,
                            pointsPerPixel: 0.5) == nil)
}

@Test func snowIsNotAPlus() {
    // The bottom of the iMac fixture: snowy wallpaper, no "+".
    let image = fixture("mission-control-imac-main.png")
    let rows = 200 * image.width                                   // keep rows 200..479 (px) only
    let snow = Array(image.pixels[(image.width * 400 - rows)...])
    #expect(PlusFinder.find(brightness: snow, width: image.width, height: snow.count / image.width,
                            pointsPerPixel: 0.5) == nil)
}

// Synthetic 400x240pt images at 2x: dark, with white strokes drawn in.
private func canvas() -> [UInt8] { [UInt8](repeating: 40, count: 800 * 480) }
private func bar(_ p: inout [UInt8], x: Int, y: Int, w: Int, h: Int) {          // pixels
    for yy in y..<(y + h) { for xx in x..<(x + w) { p[yy * 800 + xx] = 245 } }
}
private func cross(_ p: inout [UInt8], cx: Int, cy: Int, arm: Int) {             // pixels
    bar(&p, x: cx - arm, y: cy - 1, w: 2 * arm + 1, h: 3)
    bar(&p, x: cx - 1, y: cy - arm, w: 3, h: 2 * arm + 1)
}
private func find(_ p: [UInt8]) -> (x: Double, y: Double)? {
    PlusFinder.find(brightness: p, width: 800, height: 480, pointsPerPixel: 0.5)
}

@Test func aSyntheticPlusInTheStripIsFound() {
    var p = canvas(); cross(&p, cx: 748, cy: 200, arm: 20)
    #expect(find(p).map { abs($0.x - 374) < 1 && abs($0.y - 100) < 1 } == true)
}

@Test func aLoneDashIsNotAPlus() {
    var p = canvas(); bar(&p, x: 728, y: 199, w: 41, h: 3)
    #expect(find(p) == nil)
}

@Test func aCrossFarTooBigIsNotThePlus() {
    var p = canvas(); cross(&p, cx: 740, cy: 240, arm: 58)        // ~58pt across, inside the strip
    #expect(find(p) == nil)
}

@Test func aPlusOutsideTheRightStripIsIgnored() {
    // e.g. inside a desktop thumbnail: the real "+" is always at the right edge.
    var p = canvas(); cross(&p, cx: 100, cy: 200, arm: 20)
    #expect(find(p) == nil)
}

@Test func twoCrossesInTheStripMeanNothingIsClicked() {
    var p = canvas(); cross(&p, cx: 748, cy: 100, arm: 20); cross(&p, cx: 748, cy: 300, arm: 20)
    #expect(find(p) == nil)
}
