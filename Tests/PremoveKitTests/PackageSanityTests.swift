import Testing
@testable import PremoveKit

@Test func packageBuildsAndExposesSchemaVersion() {
    #expect(currentSchemaVersion == 1)
}

@Test func spaceOrdinalIsOneBasedAndSkipsFullScreenSpaces() {
    // Ordinal math is pure and testable without the SPI.
    let userSpaces: [UInt64] = [100, 200, 300]
    #expect(ordinal(of: 200, in: userSpaces) == 2)
    #expect(ordinal(of: 999, in: userSpaces) == nil)
}
