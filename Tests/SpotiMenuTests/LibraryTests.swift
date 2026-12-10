import Testing
import Foundation
@testable import SpotiMenu

// MARK: - Testhilfen

private final class LibGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var opened = false
    var waiterCount: Int { lock.withLock { waiters.count } }
    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let now = lock.withLock { () -> Bool in
                if opened { return true }
                waiters.append(c)
                return false
            }
            if now { c.resume() }
        }
    }
    func open() {
        let w = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            opened = true
            defer { waiters = [] }
            return waiters
        }
        w.forEach { $0.resume() }
    }
}

private final class LibClient: SpotifyControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var _state: PlaybackState
    private var _saved: Result<Bool, Error> = .success(false)
    private var _writeError: Error?
    private var _calls: [String] = []
    private var _savedGate: LibGate?
    private var _writeGate: LibGate?

    init(state: PlaybackState) { _state = state }

    var calls: [String] { lock.withLock { _calls } }
    func count(prefix: String) -> Int { calls.filter { $0.hasPrefix(prefix) }.count }
    func setState(_ s: PlaybackState) { lock.withLock { _state = s } }
    func setSaved(_ r: Result<Bool, Error>) { lock.withLock { _saved = r } }
    func failWrites(with e: Error?) { lock.withLock { _writeError = e } }
    func holdIsSaved(at g: LibGate?) { lock.withLock { _savedGate = g } }
    func holdWrites(at g: LibGate?) { lock.withLock { _writeGate = g } }

    func playbackState() async throws -> PlaybackState { lock.withLock { _state } }
    func devices() async throws -> [Device] { [] }
    func play() async throws {}
    func pause() async throws {}
    func next() async throws {}
    func previous() async throws {}
    func seek(toMs: Int) async throws {}
    func setVolume(percent: Int) async throws {}
    func setShuffle(_ on: Bool) async throws {}
    func setRepeat(_ mode: RepeatMode) async throws {}
    func transfer(toDeviceID: String) async throws {}

    private func write(_ name: String) async throws {
        let (gate, error) = lock.withLock { () -> (LibGate?, Error?) in
            _calls.append(name); return (_writeGate, _writeError)
        }
        await gate?.wait()
        if let error { throw error }
    }
    func save(uri: String) async throws { try await write("save:\(uri)") }
    func unsave(uri: String) async throws { try await write("unsave:\(uri)") }
    func isSaved(uri: String) async throws -> Bool {
        let (r, gate) = lock.withLock { () -> (Result<Bool, Error>, LibGate?) in
            _calls.append("isSaved:\(uri)"); return (_saved, _savedGate)
        }
        await gate?.wait()
        return try r.get()
    }
}

@MainActor
private func eventually(_ condition: () -> Bool) async {
    for _ in 0..<10_000 {
        if condition() { return }
        await Task.yield()
    }
    Issue.record("eventually: Bedingung nie erfuellt")
}

private func track(_ id: String) -> NowPlaying {
    .track(Track(id: id, uri: "spotify:track:\(id)", title: id, artist: "A", album: "B", durationMs: 200_000, artworkURL: nil))
}
private let episode = NowPlaying.episode(Episode(id: "e1", uri: "spotify:episode:e1", title: "E", showName: "S", durationMs: 1000, artworkURL: nil))
private let localFile = NowPlaying.localFile(LocalFile(title: "L", artist: nil, durationMs: 1000))

private func state(_ item: NowPlaying) -> PlaybackState {
    PlaybackState(item: item, isPlaying: true, progressMs: 0, device: nil, shuffle: false, repeatMode: .off)
}

@MainActor
private func makeStore(_ item: NowPlaying) -> (PlayerStore, LibClient) {
    let client = LibClient(state: state(item))
    let store = PlayerStore(client: client, sleep: { _ in })
    return (store, client)
}

/// Wartet, bis eine eventuell laufende Abfrage des Gespeichert-Zustands fertig ist.
@MainActor
private func settle(_ store: PlayerStore) async { await store.savedLoad?.value }

// MARK: - Herz in der Kopfzeile

struct HeartViewLogicTests {
    @Test func herzIstBeiEpisodenUndLokalenDateienDeaktiviert() {
        #expect(NowPlayingHeader.heartEnabled(for: episode) == false)
        #expect(NowPlayingHeader.heartEnabled(for: localFile) == false)
        #expect(NowPlayingHeader.heartEnabled(for: track("t1")) == true)
    }

    @Test func nurGespeichertesHerzWirdGefuellt() {
        #expect(NowPlayingHeader.heartSymbol(isSaved: true) == "heart.fill")
        #expect(NowPlayingHeader.heartSymbol(isSaved: false) == "heart")
        #expect(NowPlayingHeader.heartSymbol(isSaved: nil) == "heart")
    }

    @Test func beschriftungenSindDeutschUndNennenDenZustand() {
        #expect(NowPlayingHeader.heartLabel(isSaved: true, enabled: true) == "Aus Lieblingssongs entfernen")
        #expect(NowPlayingHeader.heartLabel(isSaved: false, enabled: true) == "Zu Lieblingssongs hinzufügen")
        #expect(NowPlayingHeader.heartLabel(isSaved: nil, enabled: true) == "Status unbekannt, erneut laden")
        #expect(NowPlayingHeader.heartLabel(isSaved: nil, enabled: false) == "Nur Songs lassen sich zu Lieblingssongs hinzufügen")
    }
}

// MARK: - Zustand

@MainActor
struct LibraryTests {
    @Test func zustandIstZuBeginnUnbekannt() async {
        let (store, _) = makeStore(track("t1"))
        #expect(store.isSaved == nil)
    }

    @Test func beiTitelwechselWirdDerZustandEinmalGeholt() async {
        let (store, client) = makeStore(track("t1"))
        client.setSaved(.success(true))
        await store.refresh()
        await settle(store)
        #expect(store.isSaved == true)
        #expect(client.calls.contains("isSaved:spotify:track:t1"))
    }

    @Test func gleicherTitelBeiWeiterenAbfragenFragtNichtNeu() async {
        let (store, client) = makeStore(track("t1"))
        await store.refresh(); await settle(store)
        await store.refresh(); await settle(store)
        await store.refresh(); await settle(store)
        #expect(client.count(prefix: "isSaved:") == 1)
    }

    @Test func nachTitelwechselIstDerAlteZustandWegUndNeuGeholt() async {
        let (store, client) = makeStore(track("t1"))
        client.setSaved(.success(true))
        await store.refresh(); await settle(store)
        #expect(store.isSaved == true)

        client.setSaved(.success(false))
        let gate = LibGate()
        client.holdIsSaved(at: gate)
        client.setState(state(track("t2")))
        await store.refresh()
        #expect(store.isSaved == nil)          // nie den Zustand des Vorgaengers zeigen
        await eventually { gate.waiterCount == 1 }
        gate.open()
        await settle(store)
        #expect(store.isSaved == false)
    }

    @Test func ueberholteAntwortWirdVerworfen() async {
        let (store, client) = makeStore(track("t1"))
        let gate = LibGate()
        client.holdIsSaved(at: gate)
        client.setSaved(.success(true))                  // gehoert zu t1
        await store.refresh()
        await eventually { gate.waiterCount == 1 }

        client.holdIsSaved(at: nil)
        client.setSaved(.success(false))                 // gehoert zu t2
        client.setState(state(track("t2")))
        await store.refresh(); await settle(store)
        #expect(store.isSaved == false)

        gate.open()                                      // die alte Antwort trifft verspaetet ein
        for _ in 0..<20 { await Task.yield() }
        #expect(store.isSaved == false)
    }

    @Test func fehlerLaesstDenZustandUnbekanntNichtFalsch() async {
        let (store, client) = makeStore(track("t1"))
        client.setSaved(.failure(SpotifyError.transport("offline")))
        await store.refresh(); await settle(store)
        #expect(store.isSaved == nil)
    }

    @Test func http204WirdNichtZuNichtGespeichert() async {
        let (store, client) = makeStore(track("t1"))
        client.setSaved(.failure(SpotifyError.nothingPlaying))
        await store.refresh(); await settle(store)
        #expect(store.isSaved == nil)
    }

    @Test func rateLimitWirdWeitergemeldetUndBleibtUnbekannt() async {
        let (store, client) = makeStore(track("t1"))
        var told: TimeInterval?
        store.onRateLimited = { told = $0 }
        client.setSaved(.failure(SpotifyError.rateLimited(retryAfter: 7)))
        await store.refresh(); await settle(store)
        #expect(told == 7)
        #expect(store.isSaved == nil)
    }

    @Test func episodenUndLokaleDateienFragenNichtUndBleibenUnbekannt() async {
        for item in [episode, localFile] {
            let (store, client) = makeStore(item)
            await store.refresh(); await settle(store)
            #expect(store.isSaved == nil)
            await store.toggleSaved()
            #expect(client.count(prefix: "isSaved:") == 0)
            #expect(client.count(prefix: "save:") == 0)
            #expect(client.count(prefix: "unsave:") == 0)
        }
    }

    @Test func speichernSendetDieURINichtDieID() async {
        let (store, client) = makeStore(track("t1"))
        client.setSaved(.success(false))
        await store.refresh(); await settle(store)
        await store.toggleSaved()
        #expect(client.calls.contains("save:spotify:track:t1"))
        #expect(!client.calls.contains("save:t1"))
        #expect(store.isSaved == true)
    }

    @Test func gespeicherterTitelWirdEntfernt() async {
        let (store, client) = makeStore(track("t1"))
        client.setSaved(.success(true))
        await store.refresh(); await settle(store)
        await store.toggleSaved()
        #expect(client.calls.contains("unsave:spotify:track:t1"))
        #expect(store.isSaved == false)
    }

    @Test func umschaltenIstOptimistischSichtbar() async {
        let (store, client) = makeStore(track("t1"))
        await store.refresh(); await settle(store)
        let gate = LibGate()
        client.holdWrites(at: gate)
        let action = Task { await store.toggleSaved() }
        await eventually { gate.waiterCount == 1 }
        #expect(store.isSaved == true)
        gate.open()
        await action.value
        #expect(store.isSaved == true)
    }

    @Test func zweiterTippWaehrendDesSchreibensWirdIgnoriert() async {
        let (store, client) = makeStore(track("t1"))
        await store.refresh(); await settle(store)
        let gate = LibGate()
        client.holdWrites(at: gate)
        let first = Task { await store.toggleSaved() }
        await eventually { gate.waiterCount == 1 }
        await store.toggleSaved()
        gate.open()
        await first.value
        #expect(client.count(prefix: "save:") == 1)
        #expect(client.count(prefix: "unsave:") == 0)
        #expect(store.isSaved == true)
    }

    @Test func gescheitertesSpeichernLaedtDieWahrheitNach() async {
        let (store, client) = makeStore(track("t1"))
        await store.refresh(); await settle(store)          // false
        client.failWrites(with: SpotifyError.transport("offline"))
        await store.toggleSaved()
        await settle(store)
        #expect(store.isSaved == false)
        #expect(client.count(prefix: "isSaved:") == 2)      // Erstabfrage + Abgleich
    }

    @Test func gescheitertesSpeichernUndGescheiterterAbgleichLassenUnbekannt() async {
        let (store, client) = makeStore(track("t1"))
        await store.refresh(); await settle(store)
        client.failWrites(with: SpotifyError.transport("offline"))
        client.setSaved(.failure(SpotifyError.transport("offline")))
        await store.toggleSaved()
        await settle(store)
        #expect(store.isSaved == nil)                       // lieber unbekannt als falsch
    }

    @Test func scheiterndesSchreibenMit403LaesstDieSteuerungFrei() async {
        let (store, client) = makeStore(track("t1"))
        await store.refresh(); await settle(store)
        client.failWrites(with: SpotifyError.premiumRequired)   // 403 wird so abgebildet
        await store.toggleSaved()
        await settle(store)
        #expect(store.controlsEnabled)
        #expect(store.controlError == nil)
        #expect(store.saveFailed)
        #expect(store.isSaved == false)                          // Wahrheit nachgeladen
    }

    @Test func herzSchreibenRuehrtDenWiedergabeAbgleichNichtAn() async {
        let (store, client) = makeStore(track("t1"))
        await store.refresh(); await settle(store)
        await store.toggleSaved()
        #expect(store.reconciles.isEmpty)
        #expect(client.count(prefix: "save:") == 1)
    }

    @Test func ohneBekanntenZustandSchreibtTippenNichtSondernLaedtNeu() async {
        let (store, client) = makeStore(track("t1"))
        client.setSaved(.failure(SpotifyError.transport("offline")))
        await store.refresh(); await settle(store)
        #expect(store.isSaved == nil)

        client.setSaved(.success(true))
        await store.toggleSaved()
        #expect(client.count(prefix: "save:") == 0)
        #expect(client.count(prefix: "unsave:") == 0)
        #expect(store.isSaved == true)
    }

    @Test func titelwechselWaehrendDesSchreibensUeberschreibtDenNeuenZustandNicht() async {
        let (store, client) = makeStore(track("t1"))
        await store.refresh(); await settle(store)
        let gate = LibGate()
        client.holdWrites(at: gate)
        client.failWrites(with: SpotifyError.transport("offline"))
        let action = Task { await store.toggleSaved() }
        await eventually { gate.waiterCount == 1 }

        client.setSaved(.success(true))                      // t2 ist gespeichert
        client.setState(state(track("t2")))
        await store.refresh(); await settle(store)
        #expect(store.isSaved == true)

        gate.open()                                          // das Schreiben fuer t1 scheitert jetzt
        await action.value
        await settle(store)
        #expect(store.isSaved == true)
    }

    @Test func abmeldenVergisstDenZustand() async {
        let (store, client) = makeStore(track("t1"))
        client.setSaved(.success(true))
        await store.refresh(); await settle(store)
        #expect(store.isSaved == true)
        store.reset()
        #expect(store.isSaved == nil)
    }
}
