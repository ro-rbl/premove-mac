import Testing
import Carbon.HIToolbox
@testable import PremoveSystem
@testable import PremoveKit

// A mis-mapped modifier bit does not fail loudly — it registers a DIFFERENT
// chord, and the user finds out by pressing theirs and getting nothing. Each
// mapping is pinned against Carbon's own constant rather than a copied number.

@Test func eachModifierMapsToItsOwnCarbonBit() {
    #expect(HotkeyCenter.carbonModifiers([.control]) == UInt32(controlKey))
    #expect(HotkeyCenter.carbonModifiers([.option]) == UInt32(optionKey))
    #expect(HotkeyCenter.carbonModifiers([.shift]) == UInt32(shiftKey))
    #expect(HotkeyCenter.carbonModifiers([.command]) == UInt32(cmdKey))
}

@Test func modifiersCombineRatherThanReplacingEachOther() {
    let mask = HotkeyCenter.carbonModifiers([.control, .option, .command])
    #expect(mask == UInt32(controlKey) | UInt32(optionKey) | UInt32(cmdKey))
    // Shift was not asked for and must not appear.
    #expect(mask & UInt32(shiftKey) == 0)
}

@Test func noModifiersIsAnEmptyMask() {
    #expect(HotkeyCenter.carbonModifiers([]) == 0)
}

@Test func everyModifierMapsToADistinctBit() {
    // Two modifiers sharing a bit would make ⌃P and ⌥P the same registration,
    // and the second would be reported as a system refusal for no visible reason.
    let masks = Hotkey.Modifier.allCases.map { HotkeyCenter.carbonModifiers([$0]) }
    #expect(Set(masks).count == Hotkey.Modifier.allCases.count)
    #expect(!masks.contains(0))
}
