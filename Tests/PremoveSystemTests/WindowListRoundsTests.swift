import Testing
import Foundation
import ApplicationServices
@testable import PremoveSystem

// An app that does not answer used to cost three 2s waits on every
// desktop of a walk: 6.7s each, and an undo that was still running after 45s.

/// Plays the apps, and keeps every ask. Apps are asked on several threads.
private final class FakeApps: @unchecked Sendable {
    struct Ask: Equatable { var app: Int; var patience: Float }
    private let lock = NSLock()
    private var log: [Ask] = []
    var answer: (Int, Int) -> WindowListAnswer<Int>
    var now = Date(timeIntervalSince1970: 0)
    var pauses = 0

    init(_ answer: @escaping (_ app: Int, _ round: Int) -> WindowListAnswer<Int>) { self.answer = answer }

    func read(_ apps: [WindowListRounds.App], _ silent: inout SilentApps) -> [[Int]] {
        log = []
        pauses = 0
        return WindowListRounds.read(apps, silent: &silent, now: { self.now }, pause: { self.pauses += 1 }) { app, patience, round in
            self.lock.withLock { self.log.append(Ask(app: app, patience: patience)) }
            return self.answer(app, round)
        }
    }

    func patience(of app: Int) -> [Float] { log.filter { $0.app == app }.map(\.patience) }
}

private let long = SilentApps.patience
private let short = SilentApps.shortPatience
private let silentAndHealthy: [WindowListRounds.App] = [.init(pid: 10, expected: 1), .init(pid: 11, expected: 2)]

@Test func aSilentAppIsAskedInFullOnceAndThenBrieflyOnEachDesktop() {
    let apps = FakeApps { app, _ in app == 0 ? .silent : .windows([1, 2]) }
    var silent = SilentApps()
    #expect(apps.read(silentAndHealthy, &silent) == [[], [1, 2]])
    #expect(apps.patience(of: 0) == [long, long, long])
    for _ in 2...7 {
        #expect(apps.read(silentAndHealthy, &silent) == [[], [1, 2]])
        #expect(apps.patience(of: 0) == [short])
        #expect(apps.patience(of: 1) == [long])   // the others are read as before
        #expect(apps.pauses == 0)
    }
}

@Test func anAppThatAnswersAgainIsReadInFullAtOnce() {
    let apps = FakeApps { _, _ in .silent }
    let one: [WindowListRounds.App] = [.init(pid: 10, expected: 2)]
    var silent = SilentApps()
    _ = apps.read(one, &silent)
    // Back, but its first list is short of what the window server shows.
    apps.answer = { _, round in .windows(round == 0 ? [1] : [1, 2]) }
    #expect(apps.read(one, &silent) == [[1, 2]])
    #expect(apps.patience(of: 0) == [short, long])
    #expect(!silent.contains(10, at: apps.now))
    apps.answer = { _, _ in .windows([]) }
    _ = apps.read(one, &silent)
    #expect(apps.patience(of: 0) == [long, long, long])
}

@Test func oneMissedAnswerDoesNotMakeAnAppSilent() {
    // Apps can miss an answer right after a desktop switch and give the next.
    let apps = FakeApps { _, round in round == 0 ? .silent : .windows([1]) }
    var silent = SilentApps()
    #expect(apps.read([.init(pid: 10, expected: 1)], &silent) == [[1]])
    #expect(!silent.contains(10, at: apps.now))
}

@Test func anEmptyListIsAnAnswerAndStillGetsEveryRound() {
    let apps = FakeApps { _, _ in .windows([]) }
    var silent = SilentApps()
    for _ in 1...2 {
        #expect(apps.read([.init(pid: 10, expected: 0)], &silent) == [[]])
        #expect(apps.patience(of: 0) == [long, long, long])
        #expect(apps.pauses == 2)
    }
}

@Test func theBestListIsKeptWhenALaterOneIsShorter() {
    let apps = FakeApps { _, round in .windows(round == 0 ? [1, 2] : [1]) }
    var silent = SilentApps()
    #expect(apps.read([.init(pid: 10, expected: 3)], &silent) == [[1, 2]])
}

@Test func silenceIsForgottenAfterAMinuteEvenIfShortAsksGoOn() {
    let apps = FakeApps { _, _ in .silent }
    let one: [WindowListRounds.App] = [.init(pid: 10, expected: 1)]
    var silent = SilentApps()
    _ = apps.read(one, &silent)
    apps.now += SilentApps.remembered - 1
    _ = apps.read(one, &silent)
    #expect(apps.patience(of: 0) == [short])
    apps.now += 1
    _ = apps.read(one, &silent)
    #expect(apps.patience(of: 0) == [long, long, long])
}

@Test func onlyAFailureThatUsedUpTheWaitIsSilence() {
    #expect(SilentApps.isSilence(.cannotComplete, took: 2.0, patience: long))
    #expect(SilentApps.isSilence(.cannotComplete, took: 0.5, patience: short))
    // An app that is still starting refuses at once.
    #expect(!SilentApps.isSilence(.cannotComplete, took: 0.01, patience: long))
    #expect(!SilentApps.isSilence(.success, took: 1.9, patience: long))
    #expect(!SilentApps.isSilence(.attributeUnsupported, took: 2.0, patience: long))
}
