import Testing
import Foundation
@testable import SpotiMenu

// MARK: - Testhilfen

private final class FakeClient: SpotifyControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var _polls = 0
    private let error: Error?
    init(error: Error? = SpotifyError.nothingPlaying) { self.error = error }

    var polls: Int { lock.withLock { _polls } }

    func playbackState() async throws -> PlaybackState {
        lock.withLock { _polls += 1 }
        if let error { throw error }
        throw SpotifyError.nothingPlaying
    }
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
    func save(uri: String) async throws {}
    func unsave(uri: String) async throws {}
    func isSaved(uri: String) async throws -> Bool { false }
}

/// Liefert einen umschaltbaren Wiedergabezustand.
private final class StateClient: SpotifyControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var state: PlaybackState
    init(_ state: PlaybackState) { self.state = state }
    func set(isPlaying: Bool) {
        lock.withLock {
            state = PlaybackState(item: state.item, isPlaying: isPlaying, progressMs: state.progressMs,
                                  device: state.device, shuffle: state.shuffle, repeatMode: state.repeatMode)
        }
    }
    private var commandError: Error?
    func failCommands(with e: Error?) { lock.withLock { commandError = e } }
    private func command() throws { if let e = lock.withLock({ commandError }) { throw e } }
    private var stateError: Error?
    func failState(with e: Error?) { lock.withLock { stateError = e } }
    func playbackState() async throws -> PlaybackState {
        try lock.withLock { if let e = stateError { throw e }; return state }
    }
    func devices() async throws -> [Device] { [] }
    func play() async throws { try command() }
    func pause() async throws { try command() }
    func next() async throws {}
    func previous() async throws {}
    func seek(toMs: Int) async throws {}
    func setVolume(percent: Int) async throws {}
    func setShuffle(_ on: Bool) async throws {}
    func setRepeat(_ mode: RepeatMode) async throws {}
    func transfer(toDeviceID: String) async throws {}
    func save(uri: String) async throws {}
    func unsave(uri: String) async throws {}
    func isSaved(uri: String) async throws -> Bool { false }
}

@MainActor
private final class FakeObserver: SystemStateObserving {
    var handler: (@MainActor (SystemSignal) -> Void)?
    func start(_ handler: @escaping @MainActor (SystemSignal) -> Void) { self.handler = handler }
    func stop() { handler = nil }
    func send(_ s: SystemSignal) { handler?(s) }
}

/// Haelt jeden Schlaf fest, bis er abgebrochen wird, und merkt sich die Dauern.
private final class RecordingSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var _durations: [Duration] = []
    var durations: [Duration] { lock.withLock { _durations } }
    func sleep(_ d: Duration) async {
        lock.withLock { _durations.append(d) }
        // Haengt, ohne zu drehen; Abbruch (stop oder Ende des Tests) weckt es.
        try? await Task.sleep(for: .seconds(3600))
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

@MainActor
private func settle() async {
    for _ in 0..<50 { await Task.yield() }
}

// MARK: - Tests

@MainActor
struct AppModelTests {
    // Verdrahtung 3: update ersetzt den ganzen Kontext, die Systemfelder muessen ueberleben.
    @Test func schlafzustandUeberlebtSyncContext() async {
        let observer = FakeObserver()
        let client = FakeClient()
        let model = AppModel(client: client, observer: observer, sleep: { await RecordingSleeper().sleep($0) })
        observer.send(.systemSleep)
        observer.send(.displaySleep)
        observer.send(.screenLocked)
        model.syncContext()
        #expect(model.scheduler.context.systemAsleep)
        #expect(model.scheduler.context.displayAsleep)
        #expect(model.scheduler.context.screenLocked)
        model.setPopoverOpen(true)                      // schreibt ebenfalls ueber syncContext
        #expect(model.scheduler.context.systemAsleep)
        #expect(model.scheduler.context.popoverOpen)
        model.scheduler.stop()
    }

    // Verdrahtung 4: Oeffnen loest sofort einen Abruf aus, auch mitten im Warten.
    @Test func oeffnenLoestSofortEinenAbrufAus() async {
        let client = FakeClient()
        let sleeper = RecordingSleeper()
        let model = AppModel(client: client, observer: FakeObserver(), sleep: { await sleeper.sleep($0) })
        await eventually { client.polls == 1 && sleeper.durations.count == 1 }   // Start-Abruf, wartet nun
        model.setPopoverOpen(true)
        await eventually { client.polls == 2 }
        await eventually { sleeper.durations.last == .seconds(2) }               // Popover-Takt
        model.setPopoverOpen(true)                                               // kein Zustandswechsel
        await settle()
        #expect(client.polls == 2)
        model.scheduler.stop()
    }

    // Verdrahtung 1/3: der Takt folgt dem Store (spielt nichts -> 30 s).
    @Test func startetUndFolgtDemStore() async {
        let client = FakeClient()
        let sleeper = RecordingSleeper()
        let model = AppModel(client: client, observer: FakeObserver(), sleep: { await sleeper.sleep($0) })
        await eventually { client.polls == 1 && sleeper.durations.last == .seconds(30) }
        #expect(model.store.phase == .idle)
        model.scheduler.stop()
    }

    // Verdrahtung 5: ein 429 erreicht noteRateLimit (Fenster verdoppelt den Takt: 30 -> 60 s).
    @Test func drosselungErreichtDenScheduler() async {
        let client = FakeClient(error: SpotifyError.rateLimited(retryAfter: 120))
        let sleeper = RecordingSleeper()
        let model = AppModel(client: client, observer: FakeObserver(), sleep: { await sleeper.sleep($0) })
        await eventually { sleeper.durations.last == .seconds(60) }
        #expect(model.store.lastFetchFailed)
        model.scheduler.stop()
    }

    // Anti-Zyklus: ein fallengelassenes Modell hoert auf zu fragen.
    @Test func fallengelassenesModellFragtNichtMehr() async {
        let client = FakeClient()
        var model: AppModel? = AppModel(client: client, observer: FakeObserver(), sleep: { await RecordingSleeper().sleep($0) })
        weak var weakModel = model
        weak var weakStore = model?.store
        weak var weakScheduler = model?.scheduler
        await eventually { client.polls == 1 }
        model = nil
        await eventually { weakModel == nil && weakStore == nil && weakScheduler == nil }
    }

    // Der Testhost darf nie den Schluesselbund-Dienst der installierten App benutzen.
    @Test func testhostNutztNieDenEchtenSchluesselbundDienst() {
        let imTest = AppModel.keychainService(environment: ["XCTestConfigurationFilePath": "/tmp/x.xctestconfiguration"])
        #expect(imTest == AppModel.testHostKeychainService)
        #expect(imTest != AppModel.productionKeychainService)
        #expect(AppModel.keychainService(environment: [:]) == AppModel.productionKeychainService)
        #expect(AppModel.productionKeychainService == "de.brickmakers.spotimenu")
        // Genau diese Umgebung ist hier aktiv: der Produktionspfad waehlt den Testdienst.
        #expect(AppModel.keychainService(environment: ProcessInfo.processInfo.environment) == AppModel.testHostKeychainService)
    }

    // Pinnt den Produktionspfad selbst: `production()` muss den Testdienst in den Schluesselbund-
    // Speicher legen, den die Anmeldung wirklich benutzt. Wuerde jemand dort `KeychainTokenStore()`
    // schreiben, bliebe die reine Funktion oben gruen, und der Testhost griffe auf echte Zugangsdaten zu.
    @Test func produktionsmodellBenutztImTesthostDenTestSchluesselbund() throws {
        let model = AppModel.production()
        defer { model.scheduler.stop() }
        let auth = try #require(model.auth)
        let store = try #require(auth.store as? KeychainTokenStore)
        #expect(store.service == AppModel.testHostKeychainService)
        #expect(store.service != AppModel.productionKeychainService)
    }

    // Derselbe Aufbau mit der Umgebung der installierten App (ohne den Schluesselbund anzufassen).
    @Test func produktionsAufbauWaehltInDerInstalliertenAppDenEchtenDienst() throws {
        let store = try #require(AppModel.makeAuth(environment: [:]).store as? KeychainTokenStore)
        #expect(store.service == AppModel.productionKeychainService)
    }

    // Der Fortschritts-Ticker weckt den Prozessor nur, wenn jemand den Balken sieht und er sich bewegt.
    @Test func tickerLaeuftNurBeiOffenemPopoverUndWiedergabe() {
        #expect(AppModel.shouldTick(open: true, phase: .playing))
        #expect(!AppModel.shouldTick(open: false, phase: .playing))
        for phase in [PlayerPhase.paused, .idle, .noDevice, .loggedOut] {
            #expect(!AppModel.shouldTick(open: true, phase: phase))
        }
    }

    @Test func tickerStehtBeiOffenemPopoverOhneWiedergabeStill() async {
        let model = AppModel(client: FakeClient(), observer: FakeObserver(), sleep: { await RecordingSleeper().sleep($0) })
        #expect(!model.tickerRunning)
        model.setPopoverOpen(true)
        #expect(!model.tickerRunning)    // Phase .idle
        model.scheduler.stop()
    }

    // N2: Der Ticker muss beim Schliessen und beim Pausieren wirklich stehen bleiben.
    @Test func tickerStartetBeiOffenUndWiedergabeUndStehtNachSchliessen() async throws {
        let client = StateClient(try PlaybackState(json: fixture("playing-track.json")))
        let model = AppModel(client: client, observer: FakeObserver(), sleep: { await RecordingSleeper().sleep($0) })
        await eventually { model.store.phase == .playing }
        #expect(!model.tickerRunning)               // geschlossen: kein Ticker trotz Wiedergabe
        model.setPopoverOpen(true)
        #expect(model.tickerRunning)
        model.setPopoverOpen(false)
        #expect(!model.tickerRunning)
        model.scheduler.stop()
    }

    @Test func tickerStehtNachUebergangAufPause() async throws {
        let client = StateClient(try PlaybackState(json: fixture("playing-track.json")))
        let model = AppModel(client: client, observer: FakeObserver(), sleep: { await RecordingSleeper().sleep($0) })
        await eventually { model.store.phase == .playing }
        model.setPopoverOpen(true)
        #expect(model.tickerRunning)
        client.set(isPlaying: false)
        await model.store.refresh()
        await eventually { !model.tickerRunning }
        #expect(model.store.phase == .paused)
        model.scheduler.stop()
    }

    // Abmelden: Token weg, Store zurueckgesetzt, Popover zeigt den abgemeldeten Zustand.
    @Test func abmeldenVerwirftTokenUndSetztStoreZurueck() async throws {
        let tokens = InMemoryStore(refreshToken: "rt")
        let auth = AuthService(store: tokens, endpoint: FakeTokenEndpoint(), clientID: "x")
        let client = StateClient(try PlaybackState(json: fixture("playing-track.json")))
        let model = AppModel(client: client, observer: FakeObserver(), sleep: { await RecordingSleeper().sleep($0) }, auth: auth)
        await eventually { model.store.phase == .playing }
        client.failCommands(with: SpotifyError.premiumRequired)
        await model.store.togglePlayPause()
        #expect(model.store.controlError == .premiumRequired)     // Vorbedingung: Kontoeigenschaft gesetzt

        await model.signOut()
        #expect(model.store.controlError == nil)
        #expect(model.store.controlsEnabled)
        #expect(try tokens.loadRefreshToken() == nil)
        #expect(model.store.phase == .loggedOut)
        #expect(model.store.lastPlayed == nil)
        #expect(model.login.state == .idle)
        model.scheduler.stop()
    }

    @Test func abmeldenOhneErfolgBeimLoeschenWirdSichtbar() async throws {
        let tokens = InMemoryStore(refreshToken: "rt", clearError: TokenStoreError.keychain(-1))
        let auth = AuthService(store: tokens, endpoint: FakeTokenEndpoint(), clientID: "x")
        let model = AppModel(client: FakeClient(), observer: FakeObserver(), sleep: { await RecordingSleeper().sleep($0) }, auth: auth)
        await model.signOut()
        #expect(model.store.phase == .loggedOut)     // die Sitzung im Speicher ist trotzdem weg
        guard case .failed(let text) = model.login.state else {
            Issue.record("Meldung fehlt"); return
        }
        #expect(text.contains("Abmelden"))
        // Die Meldung stimmt: Es kommt keine Sitzung zurueck, aber die Anmeldung bleibt gespeichert.
        await #expect(throws: SpotifyError.notAuthenticated) { _ = try await auth.validAccessToken() }
        model.scheduler.stop()
    }

    // N1: Die gelungene Anmeldung hebt das Aussetzen des Takts selbst auf, auch wenn der erste Abruf am Netz scheitert.
    @Test func anmeldungLaesstDenTaktWiederLaufenAuchBeiNetzfehler() async throws {
        let client = StateClient(try PlaybackState(json: fixture("playing-track.json")))
        client.failState(with: SpotifyError.notAuthenticated)
        let model = AppModel(client: client, observer: FakeObserver(), sleep: { await RecordingSleeper().sleep($0) })
        await eventually { model.store.phase == .loggedOut }
        await eventually { model.scheduler.context.loggedOut }       // abgemeldet: Takt ausgesetzt

        client.failState(with: SpotifyError.transport("offline"))     // der erste Abruf nach der Anmeldung scheitert
        model.login.start()
        await model.login.finished()
        await settle()
        #expect(model.store.phase == .loggedOut)
        #expect(model.store.lastFetchFailed)
        #expect(!model.scheduler.context.loggedOut)                   // Takt laeuft trotzdem wieder

        client.failState(with: nil)
        await model.store.refresh()
        #expect(model.store.phase == .playing)
        #expect(!model.scheduler.context.loggedOut)
        model.scheduler.stop()
    }

    @Test func nachAnmeldungMitAusdruecklichemNichtAngemeldetBleibtDerTaktAus() async throws {
        let client = StateClient(try PlaybackState(json: fixture("playing-track.json")))
        client.failState(with: SpotifyError.notAuthenticated)
        let model = AppModel(client: client, observer: FakeObserver(), sleep: { await RecordingSleeper().sleep($0) })
        await eventually { model.scheduler.context.loggedOut }
        model.login.start()
        await model.login.finished()
        await settle()
        #expect(model.scheduler.context.loggedOut)
        model.scheduler.stop()
    }

    @Test func nurMenuBarExtraFensterGeltenAlsPopoverKandidat() {
        #expect(AppModel.looksLikePopover("SwiftUI.MenuBarExtraWindow"))
        #expect(!AppModel.looksLikePopover("NSWindow"))
    }
}
