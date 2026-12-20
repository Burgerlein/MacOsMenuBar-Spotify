import Testing
import Foundation
@testable import SpotiMenu

// MARK: - Zeit, Lautstaerke, Zustandswahl (reine Regeln)

struct PopoverLogicTests {
    @Test func formatiertZeiten() {
        #expect(PopoverView.zeitText(134_000) == "2:14")
        #expect(PopoverView.zeitText(0) == "0:00")
        #expect(PopoverView.zeitText(3_600_000) == "60:00")   // lange Podcast-Episoden
        #expect(PopoverView.zeitText(-500) == "0:00")         // nie negativ
        #expect(PopoverView.zeitText(59_999) == "0:59")       // abgeschnitten, nicht gerundet
    }

    // Review Focus 3
    @Test func geraetOhneLautstaerkeregelungIstNichtRegelbar() {
        let box = Device(spotifyID: "d", name: "Box", type: "Speaker", isActive: true,
                         supportsVolume: false, volumePercent: nil)
        let mac = Device(spotifyID: "m", name: "Mac", type: "Computer", isActive: true,
                         supportsVolume: true, volumePercent: 65)
        #expect(PopoverView.volumeAvailability(for: box) == .unavailable)
        #expect(PopoverView.volumeAvailability(for: nil) == .unavailable)
        #expect(PopoverView.volumeAvailability(for: mac) == .adjustable(65))
        // supportsVolume schlaegt einen vorhandenen Wert: Spotify liefert gelegentlich beides
        #expect(PopoverView.volumeAvailability(for: Device(spotifyID: "x", name: "Box2", type: "Speaker",
                isActive: true, supportsVolume: false, volumePercent: 40)) == .unavailable)
        // regelbar, aber ohne Wert: kein Absturz
        #expect(PopoverView.volumeAvailability(for: Device(spotifyID: "y", name: "Y", type: "Computer",
                isActive: true, supportsVolume: true, volumePercent: nil)) == .adjustable(0))
        // ausserhalb von 0...100 wird begrenzt
        #expect(PopoverView.volumeAvailability(for: Device(spotifyID: "z", name: "Z", type: "Computer",
                isActive: true, supportsVolume: true, volumePercent: 140)) == .adjustable(100))
    }

    @Test func zustandWirdNachPhaseGewaehlt() {
        #expect(PopoverView.screen(for: .playing) == .player)
        #expect(PopoverView.screen(for: .paused) == .player)
        #expect(PopoverView.screen(for: .idle) == .nothingPlaying)
        #expect(PopoverView.screen(for: .noDevice) == .noDevice)
        #expect(PopoverView.screen(for: .loggedOut) == .loggedOut)
    }

    @Test func steuerungIstNurBeiWiedergabeUndErlaubnisAktiv() {
        #expect(PopoverView.transportEnabled(phase: .playing, controlsEnabled: true))
        #expect(PopoverView.transportEnabled(phase: .paused, controlsEnabled: true))
        #expect(!PopoverView.transportEnabled(phase: .playing, controlsEnabled: false))   // Premium fehlt
        #expect(!PopoverView.transportEnabled(phase: .idle, controlsEnabled: true))
        #expect(!PopoverView.transportEnabled(phase: .noDevice, controlsEnabled: true))
        #expect(!PopoverView.transportEnabled(phase: .loggedOut, controlsEnabled: true))
    }

    @Test func fehlerhinweisIstKlarerText() throws {
        #expect(PopoverView.controlHint(for: nil) == nil)
        let premium = try #require(PopoverView.controlHint(for: .premiumRequired))
        #expect(premium.contains("Premium"))
        let abgelehnt = try #require(PopoverView.controlHint(for: .rejected(.noActiveDevice)))
        #expect(abgelehnt != premium)
        #expect(PopoverView.controlHint(for: .rejected(.transport("HTTP 500"))) != nil)
        #expect(PopoverView.controlHint(for: .rejected(.rateLimited(retryAfter: 5))) != nil)
    }

    @Test func suchzielLiegtInnerhalbDesStuecks() {
        #expect(PopoverView.seekTarget(fraction: 0.5, durationMs: 200_000) == 100_000)
        #expect(PopoverView.seekTarget(fraction: -1, durationMs: 200_000) == 0)
        #expect(PopoverView.seekTarget(fraction: 2, durationMs: 200_000) == 200_000)
        #expect(PopoverView.seekTarget(fraction: 0.5, durationMs: 0) == 0)
    }

    @Test func zuletztGespieltZeile() {
        let t = NowPlaying.track(Track(id: "1", uri: "spotify:track:1", title: "Bohemian Rhapsody",
                                       artist: "Queen", album: "A Night at the Opera", durationMs: 355_000, artworkURL: nil))
        #expect(PopoverView.lastPlayedText(t) == "Zuletzt: Bohemian Rhapsody · Queen")
        let f = NowPlaying.localFile(LocalFile(title: "Demo", artist: nil, durationMs: 1000))
        #expect(PopoverView.lastPlayedText(f) == "Zuletzt: Demo")
        #expect(PopoverView.lastPlayedText(nil) == nil)
    }
}

// MARK: - Anmeldeablauf

@MainActor
struct LoginFlowTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func bump() { lock.withLock { n += 1 } }
        var value: Int { lock.withLock { n } }
    }

    private func settle() async { for _ in 0..<50 { await Task.yield() } }

    @Test func erfolgMeldetUndKehrtInRuhezustandZurueck() async {
        let refreshed = Counter()
        let flow = LoginFlow(perform: {}, onSuccess: { refreshed.bump() })
        #expect(flow.state == .idle)
        flow.start()
        #expect(flow.state == .waiting)
        await flow.finished()
        #expect(flow.state == .idle)
        #expect(refreshed.value == 1)
    }

    // Entscheidung 2: Browser nicht geoeffnet -> Fehler sichtbar statt 180 s Warten.
    @Test func browserFehlerWirdAlsMeldungGezeigt() async {
        let flow = LoginFlow(perform: { throw AuthError.browserOpenFailed }, onSuccess: {})
        flow.start()
        await flow.finished()
        #expect(flow.state == .failed(AuthError.browserOpenFailed.message))
    }

    @Test func fremderFehlerBekommtEinenText() async {
        struct Boom: Error {}
        let flow = LoginFlow(perform: { throw Boom() }, onSuccess: {})
        flow.start()
        await flow.finished()
        guard case .failed(let text) = flow.state else { Issue.record("erwartet: failed"); return }
        #expect(!text.isEmpty)
    }

    @Test func abbrechenFuehrtZurueckOhneFehlerUndOhneErfolgsmeldung() async {
        let refreshed = Counter()
        let flow = LoginFlow(
            perform: {
                // wartet, bis abgebrochen wird, wie login() auf den Rueckruf
                do { try await Task.sleep(for: .seconds(3600)) } catch { throw AuthError.userCancelled }
            },
            onSuccess: { refreshed.bump() })
        flow.start()
        await settle()
        #expect(flow.state == .waiting)
        flow.cancel()
        await flow.finished()
        #expect(flow.state == .idle)
        #expect(refreshed.value == 0)
    }

    @Test func zweiterStartWaehrendDesWartensStartetNichtNeu() async {
        let started = Counter()
        let flow = LoginFlow(
            perform: { started.bump(); try? await Task.sleep(for: .seconds(3600)) },
            onSuccess: {})
        flow.start()
        await settle()
        flow.start()
        await settle()
        #expect(started.value == 1)
        flow.cancel()
        await flow.finished()
    }

    @Test func nachFehlerIstErneutesAnmeldenMoeglich() async {
        let tries = Counter()
        let flow = LoginFlow(perform: { tries.bump(); throw AuthError.loginTimedOut }, onSuccess: {})
        flow.start(); await flow.finished()
        flow.start(); await flow.finished()
        #expect(tries.value == 2)
    }
}

// MARK: - Store: Lautstaerke, Zufall, Wiederholen

private final class RecordingClient: SpotifyControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    private let state: PlaybackState
    var playError: Error?
    init(_ state: PlaybackState) { self.state = state }
    var calls: [String] { lock.withLock { _calls } }
    private func rec(_ s: String) { lock.withLock { _calls.append(s) } }

    func playbackState() async throws -> PlaybackState { state }
    func devices() async throws -> [Device] { [] }
    func play() async throws { rec("play"); if let playError { throw playError } }
    func pause() async throws {}
    func next() async throws {}
    func previous() async throws {}
    func seek(toMs: Int) async throws {}
    func setVolume(percent: Int) async throws { rec("volume:\(percent)") }
    func setShuffle(_ on: Bool) async throws { rec("shuffle:\(on)") }
    func setRepeat(_ mode: RepeatMode) async throws { rec("repeat:\(mode.rawValue)") }
    func transfer(toDeviceID: String) async throws {}
    func save(uri: String) async throws {}
    func unsave(uri: String) async throws {}
    func isSaved(uri: String) async throws -> Bool { false }
}

@MainActor
struct PlayerStoreTransportTests {
    private func makeStore(supportsVolume: Bool = true) async throws -> (PlayerStore, RecordingClient) {
        let base = try PlaybackState(json: fixture("playing-track.json"))
        let device = Device(spotifyID: "m", name: "Mac", type: "Computer", isActive: true,
                            supportsVolume: supportsVolume, volumePercent: supportsVolume ? 65 : nil)
        let state = PlaybackState(item: base.item, isPlaying: true, progressMs: 1000, device: device,
                                  shuffle: false, repeatMode: .off)
        let client = RecordingClient(state)
        let store = PlayerStore(client: client, sleep: { _ in try? await Task.sleep(for: .seconds(3600)) })
        await store.refresh()
        return (store, client)
    }

    @Test func lautstaerkeWirdBegrenztGesendetUndSofortAngezeigt() async throws {
        let (store, client) = try await makeStore()
        await store.setVolume(percent: 140)
        #expect(client.calls == ["volume:100"])
        #expect(store.state?.device?.volumePercent == 100)
    }

    @Test func geraetOhneLautstaerkeregelungSendetNichts() async throws {
        let (store, client) = try await makeStore(supportsVolume: false)
        await store.setVolume(percent: 30)
        #expect(client.calls.isEmpty)
        #expect(store.state?.device?.volumePercent == nil)
    }

    @Test func zufallWirdUmgeschaltet() async throws {
        let (store, client) = try await makeStore()
        await store.toggleShuffle()
        #expect(client.calls == ["shuffle:true"])
        #expect(store.state?.shuffle == true)
    }

    @Test func wiederholenDrehtDurchAusKontextTitelAus() async throws {
        #expect(PlayerStore.nextRepeatMode(after: .off) == .context)
        #expect(PlayerStore.nextRepeatMode(after: .context) == .track)
        #expect(PlayerStore.nextRepeatMode(after: .track) == .off)
        let (store, client) = try await makeStore()
        await store.cycleRepeat()
        #expect(client.calls == ["repeat:context"])
        #expect(store.state?.repeatMode == .context)
    }

    // "Zuletzt: ..." (Klick im Leerlauf) darf nicht stumm scheitern: der Fehler landet in controlError.
    // (Dass der Hinweis einen erfolgreichen Abgleich ueberlebt, deckt PlayerStoreTests ab:
    // befehlsfehlerWirdGemeldetUndBeimNaechstenVersuchGeloescht und premiumRequiredIstKlebrig...)
    @Test func fortsetzenImLeerlaufOhneGeraetMeldetDenFehler() async throws {
        let base = try PlaybackState(json: fixture("playing-track.json"))
        let client = RecordingClient(base)
        client.playError = SpotifyError.noActiveDevice
        let store = PlayerStore(client: client, sleep: { _ in try? await Task.sleep(for: .seconds(3600)) })
        await store.togglePlayPause()    // Leerlauf: kein Zustand bekannt
        #expect(client.calls == ["play"])
        #expect(store.controlError == .rejected(.noActiveDevice))
        #expect(PopoverView.controlHint(for: store.controlError) != nil)
    }
}

// MARK: - Reglerentwurf

struct SliderDraftTests {
    @Test func loslassenOhneEntwurfSendetNichts() {
        var d = SliderDraft()
        #expect(d.release() == nil)
    }

    @Test func entwurfBleibtBisZurueckkehrDesAufrufs() {
        var d = SliderDraft()
        d.drag(to: 0.3)
        let first = d.release()
        #expect(first?.value == 0.3)
        #expect(d.value == 0.3)            // bleibt, solange der Aufruf unterwegs ist
        d.finish(token: first!.token)
        #expect(d.value == nil)
    }

    // N1: spaetes Zurueckkehren des ersten Aufrufs darf das zweite Ziehen nicht verschlucken.
    @Test func spaeterAufrufLoeschtDenEntwurfEinesNeuenZiehensNicht() {
        var d = SliderDraft()
        d.drag(to: 0.3)
        let first = d.release()!
        d.drag(to: 0.7)                       // sofort wieder gezogen
        d.finish(token: first.token)        // erster Aufruf kehrt jetzt zurueck
        #expect(d.value == 0.7)
        let second = d.release()
        #expect(second?.value == 0.7)       // wird gesendet, nicht stumm verworfen
    }
}
