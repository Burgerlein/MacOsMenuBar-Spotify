import Testing
import Foundation
@testable import SpotiMenu

// MARK: - Testhilfen (kein Warten auf echte Zeit)

/// Ein Tor, an dem Aufrufe haengen bleiben, bis der Test es oeffnet.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var opened = false

    var waiterCount: Int { lock.withLock { waiters.count } }

    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let resumeNow = lock.withLock { () -> Bool in
                if opened { return true }
                waiters.append(c)
                return false
            }
            if resumeNow { c.resume() }
        }
    }

    func open() {
        let toResume = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            opened = true
            defer { waiters = [] }
            return waiters
        }
        toResume.forEach { $0.resume() }
    }
}

/// Ersetzt `Task.sleep`: jeder Aufruf haengt an einem eigenen Tor.
private final class FakeSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var gates: [Gate] = []
    private var _durations: [Duration] = []

    var callCount: Int { lock.withLock { gates.count } }
    var durations: [Duration] { lock.withLock { _durations } }

    func sleep(_ d: Duration) async {
        let gate = Gate()
        lock.withLock { gates.append(gate); _durations.append(d) }
        await gate.wait()
    }

    func release(_ index: Int) {
        let gate = lock.withLock { gates.indices.contains(index) ? gates[index] : nil }
        guard let gate else {
            Issue.record("FakeSleeper.release(\(index)): es gibt nur \(callCount) Aufrufe")
            return
        }
        gate.open()
    }
}

private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ start: Date = Date(timeIntervalSince1970: 1_000_000)) { current = start }
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

private final class FakeClient: SpotifyControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<PlaybackState, Error>
    private var _calls: [String] = []
    private var _commandError: Error?
    private var _commandGate: Gate?
    private var _stateGate: Gate?

    init(_ first: Result<PlaybackState, Error>) { result = first }

    var calls: [String] { lock.withLock { _calls } }
    func setNext(_ r: Result<PlaybackState, Error>) { lock.withLock { result = r } }
    func failCommands(with e: Error?) { lock.withLock { _commandError = e } }
    /// Steuerbefehle haengen hier fest.
    func holdCommands(at g: Gate?) { lock.withLock { _commandGate = g } }
    /// `playbackState()` haengt hier fest (das Ergebnis ist vorher abgelesen).
    func holdState(at g: Gate?) { lock.withLock { _stateGate = g } }

    private func record(_ name: String) async throws {
        let (gate, error) = lock.withLock { () -> (Gate?, Error?) in
            _calls.append(name)
            return (_commandGate, _commandError)
        }
        if let gate { await gate.wait() }
        if let error { throw error }
    }

    func playbackState() async throws -> PlaybackState {
        let (r, gate) = lock.withLock { () -> (Result<PlaybackState, Error>, Gate?) in
            _calls.append("state")
            return (result, _stateGate)
        }
        if let gate { await gate.wait() }
        return try r.get()
    }
    func devices() async throws -> [Device] { [] }
    func play() async throws { try await record("play") }
    func pause() async throws { try await record("pause") }
    func next() async throws { try await record("next") }
    func previous() async throws { try await record("previous") }
    func seek(toMs: Int) async throws { try await record("seek") }
    func setVolume(percent: Int) async throws {}
    func setShuffle(_ on: Bool) async throws {}
    func setRepeat(_ mode: RepeatMode) async throws {}
    func transfer(toDeviceID: String) async throws {}
    func save(uri: String) async throws {}
    func unsave(uri: String) async throws {}
    func isSaved(uri: String) async throws -> Bool { false }
}

/// Gibt der Hauptschleife Luft, bis die Bedingung gilt (begrenzt, kein Zeitwarten).
@MainActor
private func eventually(_ condition: () -> Bool) async {
    for _ in 0..<10_000 {
        if condition() { return }
        await Task.yield()
    }
    Issue.record("eventually: Bedingung nie erfuellt")
}

private func playing() throws -> PlaybackState { try PlaybackState(json: fixture("playing-track.json")) }
private func paused() throws -> PlaybackState { try PlaybackState(json: fixture("paused.json")) }

private func durationMs(_ s: PlaybackState) -> Int {
    guard case .track(let t) = s.item else { return 0 }
    return t.durationMs
}

private func with(_ s: PlaybackState, progressMs: Int) -> PlaybackState {
    PlaybackState(item: s.item, isPlaying: s.isPlaying, progressMs: progressMs, device: s.device, shuffle: s.shuffle, repeatMode: s.repeatMode)
}

@MainActor
private struct Harness {
    let store: PlayerStore
    let client: FakeClient
    let sleeper = FakeSleeper()
    let clock = FakeClock()

    init(_ first: Result<PlaybackState, Error>) {
        let client = FakeClient(first)
        let sleeper = self.sleeper
        let clock = self.clock
        self.client = client
        self.store = PlayerStore(
            client: client,
            now: { clock.now },
            sleep: { await sleeper.sleep($0) }
        )
    }
}

// MARK: - Tests

@MainActor
struct PlayerStoreTests {
    @Test func optimistischerWechselIstSofortSichtbar() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()
        let gate = Gate()
        h.client.holdCommands(at: gate)

        let action = Task { await h.store.togglePlayPause() }
        await eventually { gate.waiterCount == 1 }   // Befehl ist unterwegs, Antwort steht aus
        #expect(h.store.phase == .paused)
        #expect(h.store.state?.isPlaying == false)

        gate.open()
        await action.value
    }

    @Test func serverantwortGewinntBeiAbweichung() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()

        await h.store.togglePlayPause()
        #expect(h.store.phase == .paused)            // Optimismus
        await eventually { h.sleeper.callCount == 1 }
        #expect(h.sleeper.durations == [.milliseconds(400)])

        let reconcile = try #require(h.store.reconciles[1])
        h.sleeper.release(0)                          // Server meldet weiter: spielt
        await reconcile.value
        #expect(h.store.phase == .playing)
    }

    @Test func spaeterAbgleichUeberschreibtNeuerenOptimismusNicht() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()

        await h.store.togglePlayPause()               // Generation 1: pausiert
        await h.store.togglePlayPause()               // Generation 2: spielt
        #expect(h.store.phase == .playing)
        await eventually { h.sleeper.callCount == 2 }

        h.client.setNext(.success(try paused()))      // veraltete Antwort zu Aktion 1
        let first = try #require(h.store.reconciles[1])
        let second = try #require(h.store.reconciles[2])

        h.sleeper.release(0)
        await first.value
        #expect(h.store.phase == .playing)            // verworfen, Optimismus von Aktion 2 bleibt

        h.sleeper.release(1)
        await second.value
        #expect(h.store.phase == .paused)             // der Abgleich der neuesten Aktion gilt
    }

    @Test func zweimalNextInnerhalbDerFristBehaeltNeuerenZustand() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()
        h.clock.advance(10)
        h.store.tick(now: h.clock.now)
        #expect(h.store.displayedProgressMs > 0)

        await h.store.next()
        await h.store.next()
        #expect(h.store.displayedProgressMs == 0)
        await eventually { h.sleeper.callCount == 2 }

        h.client.setNext(.success(try playing()))     // Server meldet noch den alten Fortschritt
        let first = try #require(h.store.reconciles[1])
        h.sleeper.release(0)
        await first.value
        #expect(h.store.displayedProgressMs == 0)     // Abgleich 1 darf Aktion 2 nicht zuruecksetzen
    }

    @Test func fortschrittBleibtAmSongendeStehen() async throws {
        let base = try playing()
        let h = Harness(.success(with(base, progressMs: durationMs(base) - 5_000)))
        await h.store.refresh()

        h.clock.advance(2)
        h.store.tick(now: h.clock.now)
        #expect(h.store.displayedProgressMs == durationMs(base) - 3_000)

        h.clock.advance(28)                           // wuerde ueber das Ende laufen
        h.store.tick(now: h.clock.now)
        #expect(h.store.displayedProgressMs == durationMs(base))
    }

    @Test func fortschrittStehtInPause() async throws {
        let h = Harness(.success(try paused()))
        await h.store.refresh()
        let start = h.store.displayedProgressMs
        h.clock.advance(30)
        h.store.tick(now: h.clock.now)
        #expect(h.store.displayedProgressMs == start)
    }

    @Test func merktSichZuletztGespieltes() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()
        let title = h.store.state?.item?.title
        #expect(title != nil)

        h.client.setNext(.failure(SpotifyError.nothingPlaying))
        await h.store.refresh()
        #expect(h.store.phase == .idle)               // Zustand, kein Fehler
        #expect(h.store.state == nil)
        #expect(h.store.lastPlayed?.title == title)
    }

    @Test func netzfehlerLaesstDenLetztenZustandStehen() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()
        let before = h.store.state

        for error in [SpotifyError.transport("offline"), .rateLimited(retryAfter: 5)] {
            h.client.setNext(.failure(error))
            await h.store.refresh()
            #expect(h.store.phase == .playing)        // kein Sprung auf .idle oder .loggedOut
            #expect(h.store.state == before)
        }
    }

    @Test func nurNotAuthenticatedBedeutetAbgemeldet() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()

        h.client.setNext(.failure(SpotifyError.notAuthenticated))
        await h.store.refresh()
        #expect(h.store.phase == .loggedOut)

        h.client.setNext(.success(try playing()))
        await h.store.refresh()
        #expect(h.store.phase == .playing)
    }

    @Test func abfrageVorEinerAktionUeberschreibtDenOptimismusNicht() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()
        let gate = Gate()
        h.client.holdState(at: gate)

        let poll = Task { await h.store.refresh() }   // laeuft schon, Antwort: spielt
        await eventually { gate.waiterCount == 1 }
        await h.store.togglePlayPause()               // Nutzer pausiert waehrenddessen
        gate.open()
        await poll.value
        #expect(h.store.phase == .paused)
    }

    @Test func fehlgeschlagenerBefehlBleibtNichtAlsLuegeStehen() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()
        h.client.failCommands(with: SpotifyError.transport("offline"))

        await h.store.togglePlayPause()
        await eventually { h.sleeper.callCount == 1 }
        let reconcile = try #require(h.store.reconciles[1])
        h.sleeper.release(0)
        await reconcile.value
        #expect(h.store.phase == .playing)            // Realitaet gewinnt
    }

    @Test func nichtsLaeuftNachAktionWirdIdle() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()
        await h.store.next()
        await eventually { h.sleeper.callCount == 1 }
        h.client.setNext(.failure(SpotifyError.nothingPlaying))
        let reconcile = try #require(h.store.reconciles[1])
        h.sleeper.release(0)
        await reconcile.value
        #expect(h.store.phase == .idle)
        #expect(h.store.lastPlayed != nil)
    }

    @Test func playOhneZustandRaetNichtOptimistisch() async throws {
        let h = Harness(.failure(SpotifyError.nothingPlaying))
        await h.store.refresh()
        await h.store.togglePlayPause()
        #expect(h.client.calls.contains("play"))
        #expect(h.store.phase == .idle)               // nichts erfunden, bis der Server antwortet
    }

    @Test func fortschrittSpringtBeimPausierenNichtZurueck() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()
        h.clock.advance(15)
        h.store.tick(now: h.clock.now)
        let shown = h.store.displayedProgressMs
        #expect(shown > 24_455)

        await h.store.togglePlayPause()
        #expect(h.store.phase == .paused)
        #expect(h.store.displayedProgressMs == shown)   // nicht auf den alten Abrufstand zurueck

        h.clock.advance(5)
        await h.store.togglePlayPause()                 // Fortsetzen: gleiche Anforderung
        #expect(h.store.displayedProgressMs == shown)
    }

    @Test func nextBehaeltPausierteWiedergabe() async throws {
        let h = Harness(.success(try paused()))
        await h.store.refresh()
        await h.store.next()
        #expect(h.store.phase == .paused)
        #expect(h.store.displayedProgressMs == 0)
    }

    @Test func fehlgeschlagenerAbgleichWirdWiederholt() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()
        await h.store.next()                            // optimistisch: Fortschritt 0
        await eventually { h.sleeper.callCount == 1 }
        let reconcile = try #require(h.store.reconciles[1])

        h.client.setNext(.failure(SpotifyError.transport("offline")))
        h.sleeper.release(0)
        await eventually { h.sleeper.callCount == 2 }   // zweiter Versuch ist eingeplant
        #expect(h.store.displayedProgressMs == 0)       // noch unbestaetigt

        let truth = try playing()
        h.client.setNext(.success(truth))
        h.sleeper.release(1)
        await reconcile.value
        #expect(h.store.displayedProgressMs == truth.progressMs)
    }

    @Test func abgleichIstBegrenztUndUeberholteRufenNichtDieAPI() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()
        await h.store.next()
        await h.store.next()
        await eventually { h.sleeper.callCount == 2 }
        let first = try #require(h.store.reconciles[1])
        let statesBefore = h.client.calls.filter { $0 == "state" }.count
        h.sleeper.release(0)
        await first.value
        #expect(h.client.calls.filter { $0 == "state" }.count == statesBefore)   // ueberholt: kein Abruf

        // Dauerhafter Netzfehler: genau drei Versuche, dann Schluss.
        let h2 = Harness(.success(try playing()))
        await h2.store.refresh()
        await h2.store.next()
        await eventually { h2.sleeper.callCount == 1 }
        let r = try #require(h2.store.reconciles[1])
        h2.client.setNext(.failure(SpotifyError.transport("offline")))
        h2.sleeper.release(0)
        await eventually { h2.sleeper.callCount == 2 }
        h2.sleeper.release(1)
        await eventually { h2.sleeper.callCount == 3 }
        h2.sleeper.release(2)
        await r.value
        #expect(h2.sleeper.callCount == 3)
    }

    @Test func fehlgeschlageneAbfrageWirdFuerDenSchedulerSichtbar() async throws {
        let h = Harness(.success(try playing()))
        #expect(h.store.lastFetchFailed == false)
        await h.store.refresh()
        #expect(h.store.lastFetchFailed == false)

        h.client.setNext(.failure(SpotifyError.transport("offline")))
        await h.store.refresh()
        #expect(h.store.lastFetchFailed)
        #expect(h.store.phase == .playing)            // Zustand bleibt stehen

        h.client.setNext(.success(try paused()))
        await h.store.refresh()
        #expect(h.store.lastFetchFailed == false)     // eine bestaetigte Antwort loescht den Fehler
    }

    @Test func abmeldungLaesstKeineFehlerfahneStehen() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()
        h.client.setNext(.failure(SpotifyError.transport("offline")))
        await h.store.refresh()
        #expect(h.store.lastFetchFailed)
        h.client.setNext(.failure(SpotifyError.notAuthenticated))
        await h.store.refresh()
        #expect(h.store.phase == .loggedOut)
        #expect(h.store.lastFetchFailed == false)
    }

    @Test func befehlsfehlerWirdGemeldetUndBeimNaechstenVersuchGeloescht() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()
        #expect(h.store.controlError == nil)

        h.client.failCommands(with: SpotifyError.noActiveDevice)
        await h.store.togglePlayPause()
        #expect(h.store.controlError == .rejected(.noActiveDevice))
        #expect(h.store.controlsEnabled)

        await eventually { h.sleeper.callCount == 1 }
        let reconcile = try #require(h.store.reconciles[1])
        h.sleeper.release(0)
        await reconcile.value
        #expect(h.store.controlError == .rejected(.noActiveDevice))   // Abgleich wischt nichts weg

        h.client.failCommands(with: nil)
        await h.store.togglePlayPause()
        #expect(h.store.controlError == nil)
    }

    @Test func premiumRequiredIstKlebrigSperrtBefehleUndFaelltBeiAbmeldung() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()
        h.client.failCommands(with: SpotifyError.premiumRequired)

        await h.store.togglePlayPause()
        #expect(h.store.controlError == .premiumRequired)
        #expect(!h.store.controlsEnabled)

        let before = h.client.calls
        let phase = h.store.phase
        await h.store.next()                           // frueh zurueck: kein Befehl, kein Optimismus
        #expect(h.client.calls == before)
        #expect(h.store.phase == phase)
        #expect(h.store.controlError == .premiumRequired)

        h.client.setNext(.failure(SpotifyError.notAuthenticated))
        await h.store.refresh()
        #expect(h.store.controlError == nil)
        #expect(h.store.controlsEnabled)
    }

    // Abmelden: kein Zustand des alten Kontos darf bleiben, premiumRequired schon gar nicht.
    @Test func zuruecksetzenLoeschtKontozustandInklPremiumHinweis() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()
        h.client.failCommands(with: SpotifyError.premiumRequired)
        await h.store.togglePlayPause()
        #expect(h.store.controlError == .premiumRequired)
        #expect(h.store.lastPlayed != nil)

        h.store.reset()
        #expect(h.store.phase == .loggedOut)
        #expect(h.store.controlError == nil)
        #expect(h.store.controlsEnabled)
        #expect(h.store.state == nil)
        #expect(h.store.nowPlaying == nil)
        #expect(h.store.lastPlayed == nil)
        #expect(h.store.devices.isEmpty)
        #expect(h.store.displayedProgressMs == 0)
    }

    @Test func zuruecksetzenVerwirftEineLaufendeAbfrage() async throws {
        let h = Harness(.success(try playing()))
        let gate = Gate()
        h.client.holdState(at: gate)
        let poll = Task { await h.store.refresh() }
        await eventually { gate.waiterCount == 1 }
        h.store.reset()                    // Abmelden, waehrend die Antwort des alten Kontos unterwegs ist
        gate.open()
        await poll.value
        #expect(h.store.phase == .loggedOut)
        #expect(h.store.nowPlaying == nil)
    }

    @Test func seekSetztFortschrittSofortUndBegrenzt() async throws {
        let base = try playing()
        let h = Harness(.success(base))
        await h.store.refresh()

        await h.store.seek(toMs: 60_000)
        #expect(h.store.displayedProgressMs == 60_000)
        h.clock.advance(3)
        h.store.tick(now: h.clock.now)
        #expect(h.store.displayedProgressMs == 63_000)

        await h.store.seek(toMs: durationMs(base) + 99_000)
        #expect(h.store.displayedProgressMs == durationMs(base))
        await h.store.seek(toMs: -5)
        #expect(h.store.displayedProgressMs == 0)
    }

    // MARK: Rate-Limit-Meldung (Verdrahtung in der App)

    @Test func meldetRateLimitDerAbfrageMitRetryAfter() async throws {
        let h = Harness(.failure(SpotifyError.rateLimited(retryAfter: 42)))
        var gemeldet: [TimeInterval] = []
        h.store.onRateLimited = { gemeldet.append($0) }
        await h.store.refresh()
        #expect(gemeldet == [42])
        #expect(h.store.lastFetchFailed)
    }

    @Test func meldetRateLimitEinesBefehls() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()
        h.client.failCommands(with: SpotifyError.rateLimited(retryAfter: 7))
        var gemeldet: [TimeInterval] = []
        h.store.onRateLimited = { gemeldet.append($0) }
        await h.store.next()
        #expect(gemeldet == [7])
    }

    // Beim Oeffnen des Popovers bricht der Scheduler einen laufenden Abruf ab; das ist kein
    // Netzfehler und darf keine Fehlerfahne samt schneller Wiederholung ausloesen.
    @Test func abbruchEinerAbfrageIstKeinFehlschlag() async throws {
        let h = Harness(.failure(CancellationError()))
        await h.store.refresh()
        #expect(!h.store.lastFetchFailed)
    }

    @Test func abgebrochenerAbrufMitUebersetztemFehlerIstKeinFehlschlag() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()
        let gate = Gate()
        h.client.holdState(at: gate)
        h.client.setNext(.failure(SpotifyError.transport("cancelled")))   // wie URLError.cancelled nach dem Client
        let abruf = Task { await h.store.refresh() }
        await eventually { gate.waiterCount == 1 }
        abruf.cancel()
        gate.open()
        await abruf.value
        #expect(!h.store.lastFetchFailed)
        #expect(h.store.phase == .playing)
    }

    @Test func gleichwertigeAntwortAendertDasAktuelleStueckNicht() async throws {
        let h = Harness(.success(try playing()))
        await h.store.refresh()
        let first = h.store.nowPlaying
        #expect(first != nil)
        await h.store.refresh()
        #expect(h.store.nowPlaying == first)
        h.client.setNext(.failure(SpotifyError.nothingPlaying))
        await h.store.refresh()
        #expect(h.store.nowPlaying == nil)
    }

    @Test func andereFehlerMeldenKeinRateLimit() async throws {
        let h = Harness(.failure(SpotifyError.transport("offline")))
        var gemeldet: [TimeInterval] = []
        h.store.onRateLimited = { gemeldet.append($0) }
        await h.store.refresh()
        #expect(gemeldet.isEmpty)
    }
}
