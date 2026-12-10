import Testing
import Foundation
@testable import SpotiMenu

// MARK: - Testhilfen (kein Warten auf echte Zeit)

/// Ersetzt `Task.sleep`: haelt die Dauer fest und kehrt je freigegebenem Guthaben zurueck;
/// ohne Guthaben haengt der Aufruf, bis er abgebrochen wird.
private final class FakeSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var _durations: [Duration] = []
    private var credits = 0

    var durations: [Duration] { lock.withLock { _durations } }
    func grant(_ n: Int = 1) { lock.withLock { credits += n } }

    func sleep(_ d: Duration) async {
        lock.withLock { _durations.append(d) }
        while !Task.isCancelled {
            let go = lock.withLock { () -> Bool in
                if credits > 0 { credits -= 1; return true }
                return false
            }
            if go { return }
            await Task.yield()
        }
    }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_000_000)
    var now: Date { lock.withLock { current } }
    func advance(_ s: TimeInterval) { lock.withLock { current = current.addingTimeInterval(s) } }
}

@MainActor
private final class FakeObserver: SystemStateObserving {
    var handler: (@MainActor (SystemSignal) -> Void)?
    var started = 0, stopped = 0
    func start(_ handler: @escaping @MainActor (SystemSignal) -> Void) { started += 1; self.handler = handler }
    func stop() { stopped += 1; handler = nil }
    func send(_ s: SystemSignal) { handler?(s) }
}

@MainActor
private final class Counter { var n = 0 }

@MainActor
private func eventually(_ condition: () -> Bool) async {
    for _ in 0..<10_000 {
        if condition() { return }
        await Task.yield()
    }
    Issue.record("eventually: Bedingung nie erfuellt")
}

@MainActor
private struct Harness {
    let polls = Counter()
    let sleeper = FakeSleeper()
    let clock = Clock()
    let observer = FakeObserver()
    let scheduler: PollScheduler

    init() {
        let polls = polls, sleeper = sleeper, clock = clock
        scheduler = PollScheduler(
            onPoll: { polls.n += 1 },
            observer: observer,
            now: { clock.now },
            sleep: { await sleeper.sleep($0) }
        )
    }
}

// MARK: - Tabelle (rein)

@MainActor
struct PollSchedulerTests {
    @Test func intervalleFolgenDerTabelle() {
        #expect(PollScheduler.interval(for: .init(popoverOpen: true,  isPlaying: true),  now: .now) == .seconds(2))
        #expect(PollScheduler.interval(for: .init(popoverOpen: false, isPlaying: true),  now: .now) == .seconds(8))
        #expect(PollScheduler.interval(for: .init(popoverOpen: false, isPlaying: false), now: .now) == .seconds(30))
        #expect(PollScheduler.interval(for: .init(popoverOpen: false, isPlaying: true, displayAsleep: true), now: .now) == .seconds(60))
        #expect(PollScheduler.interval(for: .init(popoverOpen: false, isPlaying: true, screenLocked: true),  now: .now) == .seconds(60))
        #expect(PollScheduler.interval(for: .init(systemAsleep: true), now: .now) == .suspended)
    }

    @Test func offenesPopoverSchlaegtBildschirmruhe() {
        #expect(PollScheduler.interval(for: .init(popoverOpen: true, displayAsleep: true), now: .now) == .seconds(2))
        #expect(PollScheduler.interval(for: .init(popoverOpen: true, screenLocked: true), now: .now) == .seconds(2))
    }

    @Test func systemruheSchlaegtAlles() {
        #expect(PollScheduler.interval(for: .init(popoverOpen: true, isPlaying: true, systemAsleep: true, lastFetchFailed: true), now: .now) == .suspended)
    }

    @Test func rateLimitVerdoppeltVoruebergehend() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let ctx = PollContext(popoverOpen: false, isPlaying: true, backoffUntil: now.addingTimeInterval(5))
        #expect(PollScheduler.interval(for: ctx, now: now) == .seconds(16))
        #expect(PollScheduler.interval(for: ctx, now: now.addingTimeInterval(4.9)) == .seconds(16))
        #expect(PollScheduler.interval(for: ctx, now: now.addingTimeInterval(5)) == .seconds(8))
        #expect(PollScheduler.interval(for: ctx, now: now.addingTimeInterval(6)) == .seconds(8))
    }

    // Entscheidung 4: nach einem Fehlschlag bald wieder fragen.
    @Test func nachFehlschlagKommtDieNaechsteAbfrageBald() {
        #expect(PollScheduler.interval(for: .init(isPlaying: false, lastFetchFailed: true), now: .now) == .seconds(5))
        #expect(PollScheduler.interval(for: .init(isPlaying: true, lastFetchFailed: true), now: .now) == .seconds(5))
        // Nie langsamer als ohne Fehlschlag.
        #expect(PollScheduler.interval(for: .init(popoverOpen: true, lastFetchFailed: true), now: .now) == .seconds(2))
    }

    @Test func fuerUnbeachtetenBildschirmKeinSchnellerWiederholversuch() {
        #expect(PollScheduler.interval(for: .init(displayAsleep: true, lastFetchFailed: true), now: .now) == .seconds(60))
        #expect(PollScheduler.interval(for: .init(screenLocked: true, lastFetchFailed: true), now: .now) == .seconds(60))
    }

    // MARK: Zustandsmaschine

    @Test func fragtNachDemAufwachenSofortAb() async {
        let h = Harness()
        h.scheduler.update(.init(systemAsleep: true))
        h.scheduler.start()
        await Task.yield()
        #expect(h.polls.n == 0)                       // im Ruhezustand nicht fragen
        h.scheduler.update(.init(systemAsleep: false))  // Aufwachen
        await eventually { h.polls.n == 1 }            // ohne das Intervall abzuwarten
        #expect(h.sleeper.durations.last == .seconds(30))
        h.scheduler.stop()
    }

    @Test func fragtBeimStartSofortUndDannImTakt() async {
        let h = Harness()
        h.scheduler.update(.init(isPlaying: true))
        h.scheduler.start()
        await eventually { h.polls.n == 1 && h.sleeper.durations.count == 1 }
        #expect(h.sleeper.durations == [.seconds(8)])
        h.sleeper.grant()
        await eventually { h.polls.n == 2 }
        h.scheduler.stop()
    }

    @Test func systemSignaleSetzenDenKontext() async {
        let h = Harness()
        h.scheduler.start()
        await eventually { h.sleeper.durations.count == 1 }
        h.observer.send(.displaySleep)
        await eventually { h.sleeper.durations.last == .seconds(60) }
        h.observer.send(.systemSleep)
        #expect(h.scheduler.context.systemAsleep)
        let before = h.polls.n
        h.observer.send(.systemWake)                   // Display schlaeft noch, Wecken zaehlt trotzdem nicht
        await Task.yield()
        #expect(h.polls.n == before)
        h.observer.send(.displayWake)
        await eventually { h.polls.n == before + 1 }
        h.observer.send(.screenLocked)
        h.observer.send(.screenUnlocked)
        #expect(h.scheduler.context.screenLocked == false)
        h.scheduler.stop()
    }

    @Test func rateLimitVerdoppeltImSchedulerDasIntervall() async {
        let h = Harness()
        h.scheduler.update(.init(isPlaying: true))
        h.scheduler.start()
        await eventually { h.sleeper.durations.count == 1 }
        h.scheduler.noteRateLimit(retryAfter: 5)
        await eventually { h.sleeper.durations.last == .seconds(16) }
        h.scheduler.stop()
    }

    @Test func fehlschlagImKontextVerkuerztDenLaufendenWartezeitraum() async {
        let h = Harness()
        h.scheduler.start()
        await eventually { h.sleeper.durations == [.seconds(30)] }
        var c = h.scheduler.context
        c.lastFetchFailed = true                       // z. B. Abgleich des PlayerStore aufgegeben
        h.scheduler.update(c)
        await eventually { h.sleeper.durations.last == .seconds(5) }
        h.scheduler.stop()
    }

    @Test func stopBeendetAbfrageUndBeobachter() async {
        let h = Harness()
        h.scheduler.start()
        await eventually { h.sleeper.durations.count == 1 }
        h.scheduler.stop()
        let n = h.polls.n
        h.sleeper.grant(5)
        for _ in 0..<50 { await Task.yield() }
        #expect(h.polls.n == n)
        #expect(h.observer.stopped == 1)
    }
}
