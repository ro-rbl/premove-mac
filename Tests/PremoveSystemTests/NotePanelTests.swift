import AppKit
import Testing
@testable import PremoveKit
@testable import PremoveSystem

// The corner note, laid out but never shown.

private let notes: [String: ResultNote] = [
    "clean": ResultNote(headline: "Placed 12 windows.", line: "Undo Last Restore is in the menu."),
    "bare": ResultNote(headline: "Placed 1 window."),
    "left": ResultNote(headline: "Placed 3 windows. 1 window is on the wrong desktop and cannot be moved — drag it "
                                 + "across in Mission Control.", line: "Undo Last Restore is in the menu.",
                       details: "x", staysUntilClosed: true),
    "error": .failure(doing: "Restoring “desk”…", error: "This layout was recorded with 2 display(s); 1 connected now.\n"
                                                          + "  not connected: AAAAAAAA (3840x2160)\nConnect the same displays."),
    "busy": ResultNote(headline: "Placed 7 windows.", line: "Layout “old-laptop”. 2 windows can only be moved by hand. "
                                 + "14 windows were not found. 1 window is slightly off.", details: "x"),
]

@MainActor private func buttons(_ view: NSView) -> [NSButton] { view.subviews.compactMap { $0 as? NSButton } }

@MainActor @Test func everyNoteFitsInsideItselfWithNothingOverlapping() {
    for (name, note) in notes {
        let view = NotePanel.content(note, target: nil)
        for (i, a) in view.subviews.enumerated() {
            #expect(view.bounds.contains(a.frame), "\(name): \(a.frame) sticks out of \(view.bounds)")
            for b in view.subviews.dropFirst(i + 1) {
                #expect(!a.frame.intersects(b.frame), "\(name): \(a.frame) overlaps \(b.frame)")
            }
        }
    }
}

@MainActor @Test func aLongHeadlineMakesTheNoteTallerInsteadOfBeingCut() {
    let short = NotePanel.content(notes["bare"]!, target: nil)
    let long = NotePanel.content(ResultNote(headline: notes["left"]!.headline), target: nil)
    #expect(long.frame.height >= short.frame.height + 30)
}

@MainActor @Test func detailsAreOfferedOnlyWhenThereAreSomeAndClosingAlways() {
    #expect(buttons(NotePanel.content(notes["clean"]!, target: nil)).map(\.title).filter { $0 == "Details" }.isEmpty)
    #expect(buttons(NotePanel.content(notes["left"]!, target: nil)).map(\.title).filter { $0 == "Details" }.count == 1)
    for note in notes.values {
        #expect(buttons(NotePanel.content(note, target: nil)).contains { $0.image != nil }, "no way to close it")
    }
}

// MARK: - How long it stays

/// The world outside the note: nothing is shown, no time passes unless a test
/// says so, and the pointer is wherever the test puts it.
@MainActor private final class FakeWorld {
    var pointer = NSPoint(x: -9000, y: -9000)
    /// Waits asked for and not called off, in order.
    var waits: [(seconds: Double, id: Int, work: @MainActor () -> Void)] = []
    var fades: [(panel: NSPanel, done: @MainActor () -> Void)] = []
    private var next = 0

    func note() -> NotePanel {
        NotePanel(world: .init(
            reveal: { _ in },
            pointer: { self.pointer },
            after: { seconds, work in
                self.next += 1
                let id = self.next
                self.waits.append((seconds, id, work))
                return { self.waits.removeAll { $0.id == id } }
            },
            fadeOut: { panel, done in panel.alphaValue = 0; self.fades.append((panel, done)) }))
    }

    /// The oldest wait is over. With none, the test fails here by name
    /// instead of taking the whole run down.
    func timePasses(sourceLocation: SourceLocation = #_sourceLocation) {
        guard !waits.isEmpty else { Issue.record("nothing was waiting", sourceLocation: sourceLocation); return }
        waits.removeFirst().work()
    }
    func fadeEnds(sourceLocation: SourceLocation = #_sourceLocation) {
        guard !fades.isEmpty else { Issue.record("nothing was fading", sourceLocation: sourceLocation); return }
        fades.removeFirst().done()
    }
}

private let fading = ResultNote(headline: "Placed 1 window.")
private let staying = ResultNote(headline: "1 of 2 could not be done.", details: "window 5", staysUntilClosed: true)

@MainActor @Test func aNoteFadesWhenItsTimeIsUp() {
    let world = FakeWorld(), note = world.note()
    note.show(fading) { _ in }
    #expect(note.isShowing)
    #expect(world.waits.map(\.seconds) == [5])
    world.timePasses()
    #expect(world.fades.count == 1)
    world.fadeEnds()
    #expect(!note.isShowing)
    #expect(world.waits.isEmpty)
}

@MainActor @Test func aNoteThatStaysWaitsForNothing() {
    let world = FakeWorld(), note = world.note()
    note.show(staying) { _ in }
    #expect(world.waits.isEmpty)
    #expect(note.isShowing)
}

@MainActor @Test func aPointerThatWasThereFirstStillHoldsTheNote() throws {
    // AppKit reports no "entered" for a pointer already under a new window,
    // which is where it is after a click in the menu bar.
    let world = FakeWorld(), note = world.note()
    note.show(fading) { _ in }
    let frame = try #require(note.frame)
    world.pointer = NSPoint(x: frame.midX, y: frame.midY)
    world.timePasses()
    #expect(world.fades.isEmpty, "faded under the pointer")
    #expect(world.waits.count == 1, "nothing left to close it once the pointer leaves")
    world.pointer = NSPoint(x: -9000, y: -9000)
    world.timePasses()
    #expect(world.fades.count == 1)
}

@MainActor @Test func aPointerThatArrivesDuringTheFadeBringsTheNoteBack() throws {
    let world = FakeWorld(), note = world.note()
    note.show(fading) { _ in }
    let frame = try #require(note.frame)
    world.timePasses()
    world.pointer = NSPoint(x: frame.midX, y: frame.midY)
    let panel = try #require(world.fades.first?.panel)
    world.fadeEnds()
    #expect(note.isShowing)
    #expect(panel.alphaValue == 1, "still there but invisible")
    #expect(world.waits.count == 1)
}

@MainActor @Test func anOldNotesFadeDoesNotCloseTheNewNote() {
    let world = FakeWorld(), note = world.note()
    note.show(fading) { _ in }
    world.timePasses()
    note.show(staying) { _ in }
    world.fadeEnds()
    #expect(note.isShowing)
}

@MainActor @Test func aNewNoteCallsOffTheOldOnesTime() {
    let world = FakeWorld(), note = world.note()
    note.show(fading) { _ in }
    note.show(staying) { _ in }
    #expect(world.waits.isEmpty, "the first note's time would close the second")
    note.show(fading) { _ in }
    note.close()
    #expect(world.waits.isEmpty)
    #expect(!note.isShowing)
}

@MainActor @Test func theCornerPopupPushesTheNoteDownInsteadOfClosingIt() throws {
    // A note that stays says something was left undone; the popup must not
    // close it.
    let world = FakeWorld(), note = world.note()
    note.show(staying) { _ in }
    let before = try #require(note.frame)
    note.moveBelowOffer()
    let after = try #require(note.frame)
    #expect(note.isShowing)
    #expect(before.minY - after.minY == OfferPanel.size.height + 8)
    #expect(after.minX == before.minX)
    note.show(staying, below: true) { _ in }
    #expect(note.frame == after)
}

@MainActor @Test func detailsCloseTheNoteAndHandOverTheReport() throws {
    let world = FakeWorld(), note = world.note()
    var told: [String] = []
    note.show(staying) { told.append($0) }
    try #require(note.detailsButton).performClick(nil)
    #expect(told == ["window 5"])
    #expect(!note.isShowing)
}
