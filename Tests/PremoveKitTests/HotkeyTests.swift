import Testing
import Foundation
@testable import PremoveKit

// kVK_ANSI_P is 35, kVK_ANSI_A is 0, kVK_F5 is 96. Named here rather than
// imported so PremoveKit stays free of Carbon.
private let p: UInt32 = 35
private let a: UInt32 = 0

// MARK: - Normalisation

@Test func modifiersAreStoredInACanonicalOrderWhateverOrderTheyArriveIn() {
    // Profiles are written as pretty-printed JSON and diffed by hand. A set of
    // modifiers serialised in whatever order it happened to iterate would make
    // two identical hotkeys produce different files.
    let one = Hotkey(keyCode: p, modifiers: [.command, .control, .option])
    let other = Hotkey(keyCode: p, modifiers: [.option, .command, .control])
    #expect(one == other)
    #expect(one.modifiers == other.modifiers)
    #expect(one.modifiers == [.control, .option, .command])
}

@Test func aRepeatedModifierIsNotStoredTwice() {
    #expect(Hotkey(keyCode: p, modifiers: [.command, .command]).modifiers == [.command])
}

// MARK: - What is allowed to be a global hotkey

@Test func aHotkeyWithNoModifiersIsRejected() {
    // Registering a bare key globally takes that key away from every app on the
    // machine. Typing "p" would restore a layout.
    #expect(Hotkey(keyCode: p, modifiers: []).isValid == false)
}

@Test func shiftAloneIsNotEnoughToQualify() {
    // Shift-P is just "P". Same theft, one step less obvious.
    #expect(Hotkey(keyCode: p, modifiers: [.shift]).isValid == false)
}

@Test func anyOfControlOptionOrCommandIsEnough() {
    #expect(Hotkey(keyCode: p, modifiers: [.control]).isValid)
    #expect(Hotkey(keyCode: p, modifiers: [.option]).isValid)
    #expect(Hotkey(keyCode: p, modifiers: [.command]).isValid)
    #expect(Hotkey(keyCode: p, modifiers: [.shift, .command]).isValid)
}

// MARK: - How it reads

@Test func theDisplayStringFollowsTheMacModifierOrder() {
    // ⌃⌥⇧⌘ is the order every Mac menu uses. Any other order looks wrong in a
    // menu next to the system's own items.
    #expect(Hotkey(keyCode: p, modifiers: [.command, .shift, .option, .control]).displayString == "⌃⌥⇧⌘P")
    #expect(Hotkey(keyCode: a, modifiers: [.command]).displayString == "⌘A")
}

@Test func anUnknownKeyCodeIsShownAsItselfRatherThanGuessedAt() {
    // A wrong letter in a menu is worse than an ugly one: the user would press
    // the key it names and nothing would happen.
    #expect(Hotkey(keyCode: 9999, modifiers: [.command]).displayString == "⌘key9999")
}

// MARK: - Storage

@Test func aHotkeySurvivesARoundTripThroughJSON() throws {
    let original = Hotkey(keyCode: p, modifiers: [.control, .option, .command])
    let data = try JSONEncoder().encode(original)
    #expect(try JSONDecoder().decode(Hotkey.self, from: data) == original)
}

@Test func encodingIsByteIdenticalForTwoEquivalentHotkeys() throws {
    // The point of canonical order: re-saving a profile must not rewrite the
    // file when nothing changed.
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let one = try encoder.encode(Hotkey(keyCode: p, modifiers: [.command, .control]))
    let other = try encoder.encode(Hotkey(keyCode: p, modifiers: [.control, .command]))
    #expect(one == other)
}

// MARK: - Conflicts between profiles

@Test func twoProfilesClaimingTheSameChordAreReportedAsAConflict() {
    // The window server gives the chord to whoever registered first, so the
    // second profile would silently never fire.
    let chord = Hotkey(keyCode: p, modifiers: [.control, .command])
    let conflict = HotkeyAssignment.conflict(of: chord, assignedTo: "work",
                                             existing: ["home": chord])
    #expect(conflict == "home")
}

@Test func reassigningTheSameChordToTheSameProfileIsNotAConflict() {
    // Editing "work" and keeping its existing chord must not report that it
    // clashes with itself.
    let chord = Hotkey(keyCode: p, modifiers: [.control, .command])
    #expect(HotkeyAssignment.conflict(of: chord, assignedTo: "work", existing: ["work": chord]) == nil)
}

@Test func aDifferentChordIsNotAConflict() {
    let chord = Hotkey(keyCode: p, modifiers: [.control, .command])
    let other = Hotkey(keyCode: a, modifiers: [.control, .command])
    #expect(HotkeyAssignment.conflict(of: other, assignedTo: "work", existing: ["home": chord]) == nil)
}

// MARK: - Carrying a hotkey on a profile

private func profileJSON(includingHotkey: Bool) -> Data {
    let hotkeyField = includingHotkey
        ? #""hotkey":{"keyCode":35,"modifiers":["control","command"]},"# : ""
    return Data("""
    {"schemaVersion":1,"id":"00000000-0000-0000-0000-000000000001","name":"work",
     "createdAt":"2026-09-12T00:00:00Z","updatedAt":"2026-09-12T00:00:00Z",
     \(hotkeyField)"displayFingerprint":{"displays":[]},"windows":[]}
    """.utf8)
}

private func decoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
}

@Test func aProfileWrittenBeforeHotkeysExistedStillLoads() throws {
    // Every profile already on disk lacks the field. Decoding it as required
    // would make the whole saved library unreadable on upgrade — and the store
    // fails closed, so they would not silently vanish, they would each report an
    // error the user cannot act on.
    let profile = try decoder().decode(Profile.self, from: profileJSON(includingHotkey: false))
    #expect(profile.hotkey == nil)
    #expect(profile.name == "work")
}

@Test func aProfileWithAHotkeyLoadsIt() throws {
    let profile = try decoder().decode(Profile.self, from: profileJSON(includingHotkey: true))
    #expect(profile.hotkey == Hotkey(keyCode: 35, modifiers: [.control, .command]))
}

@Test func addingAHotkeyDoesNotChangeTheSchemaVersion() throws {
    // The field is additive and optional, so an older build reading a newer
    // profile still decodes every field it knows. Bumping the version would
    // make those profiles refuse to load for no benefit — Profile's decoder
    // rejects any version it does not recognise exactly.
    let profile = try decoder().decode(Profile.self, from: profileJSON(includingHotkey: true))
    #expect(profile.schemaVersion == currentSchemaVersion)
    #expect(currentSchemaVersion == 1)
}
