import Foundation
import Observation

/// Einzige Quelle der Wahrheit fuer die UI: aktueller Wiedergabezustand,
/// optimistische Aktualisierung nach Steueraktionen und lokal hochgezaehlter Fortschritt.
///
/// Leitregel: Die Anzeige darf kurz hinterherhinken, aber nie dauerhaft luegen.
/// Optimismus macht die Bedienung sofort spuerbar, der Abgleich nach `reconcileDelay`
/// holt die Wahrheit vom Server und ersetzt jede Annahme. Strukturell abgesichert
/// durch den Generationszaehler: Jede Steueraktion erhoeht ihn; Antworten, die zu
/// einer aelteren Generation gehoeren, werden verworfen (gleiche Form wie in
/// `AuthService.logout()`).
@Observable
@MainActor
final class PlayerStore {
    private(set) var state: PlaybackState?
    private(set) var phase: PlayerPhase = .idle
    /// Das aktuelle Stueck, getrennt von `state`: Die Leiste liest nur dies, damit nicht jede
    /// gleichwertige Abfrageantwort (`state` wird bei jedem Poll ersetzt) sie neu aufbaut.
    /// Wird nur bei echter Aenderung geschrieben.
    private(set) var nowPlaying: NowPlaying?
    private func setPresentation(item: NowPlaying?, phase newPhase: PlayerPhase) {
        if nowPlaying != item {
            nowPlaying = item
            trackChanged()
        }
        if phase != newPhase { phase = newPhase }
    }
    private(set) var displayedProgressMs: Int = 0
    private(set) var lastPlayed: NowPlaying?
    /// Die Geraete des Kontos. Wird nur beim Oeffnen des Popovers geladen (`loadDevices`),
    /// nicht mitgepollt: Die Liste aendert sich selten, und jede Abfrage kostet Rate-Limit.
    private(set) var devices: [Device] = []

    /// Ob das aktuelle Stueck in "Lieblingssongs" liegt. `nil` heisst unbekannt (noch nicht
    /// geladen, Abfrage gescheitert, oder kein speicherbares Stueck): nie raten, nie als
    /// "nicht gespeichert" ausgeben. Wird nur bei Titelwechsel geholt, nicht bei jedem Poll.
    private(set) var isSaved: Bool?
    /// Das letzte Speichern/Entfernen ist gescheitert. Eigener Kanal, getrennt von `controlError`.
    private(set) var saveFailed = false
    /// Die laufende Abfrage des Gespeichert-Zustands; nur fuer Tests sichtbar.
    @ObservationIgnored private(set) var savedLoad: Task<Void, Never>?
    /// Zaehlt Titelwechsel und Umschalter. Antworten einer aelteren Epoche gehoeren zu einem
    /// anderen Stueck bzw. wurden vom Umschalten ueberholt und werden verworfen.
    @ObservationIgnored private var savedEpoch = 0
    @ObservationIgnored private var savedToggleInFlight = false

    /// Warum der letzte Steuerbefehl gescheitert ist. Wird zu Beginn des naechsten
    /// Befehlsversuchs geloescht (nicht beim Abgleich, der kaeme 400 ms spaeter und
    /// wischte den Hinweis sofort weg). `.premiumRequired` ist eine Kontoeigenschaft:
    /// klebrig, nur bei Abmeldung zurueckgesetzt.
    private(set) var controlError: ControlError?

    /// Die letzte Abfrage bzw. der letzte Abgleich konnte den Server nicht erreichen.
    /// Der `PollScheduler` fragt dann bald erneut. Ueberholte Antworten aendern nichts.
    private(set) var lastFetchFailed = false

    enum ControlError: Equatable {
        case premiumRequired
        case rejected(SpotifyError)
    }

    var controlsEnabled: Bool { controlError != .premiumRequired }

    /// Wird mit `retryAfter` gerufen, wenn Spotify mit 429 antwortet (Abfrage oder Befehl).
    /// Die App leitet das an `PollScheduler.noteRateLimit` weiter; der Store kennt ihn nicht.
    @ObservationIgnored var onRateLimited: (@MainActor (TimeInterval) -> Void)?

    /// Ausstehende Abgleiche je Generation; nur fuer Tests sichtbar.
    @ObservationIgnored private(set) var reconciles: [Int: Task<Void, Never>] = [:]

    @ObservationIgnored private let client: any SpotifyControlling
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private let reconcileDelay: Duration
    /// Versuche je Abgleich, falls der Server nicht erreichbar ist.
    @ObservationIgnored private let reconcileAttempts = 3

    /// Zaehlt Steueraktionen. Siehe Typkommentar.
    @ObservationIgnored private var generation = 0
    /// Zaehlt Geraetewechsel. Eine Geraeteliste, die vor einem Wechsel angefragt wurde,
    /// kennt ihn noch nicht und darf die optimistische Liste nicht zuruecksetzen.
    @ObservationIgnored private var deviceEpoch = 0
    /// Die letzte Geraeteabfrage war leer und seither ist weder ein Geraet noch ein Wiedergabezustand
    /// aufgetaucht. Der 204-Pfad des Polls meldet dann `.noDevice` statt `.idle` ("kein Geraet
    /// erreichbar" ist handlungsleitender als "nichts laeuft"), damit die Phase nicht flattert.
    @ObservationIgnored private var devicesKnownEmpty = false
    /// Fortschritt und Zeitpunkt der letzten Server- bzw. Optimismus-Messung.
    @ObservationIgnored private var anchorProgressMs = 0
    @ObservationIgnored private var anchorDate = Date.distantPast

    init(
        client: any SpotifyControlling,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        reconcileDelay: Duration = .milliseconds(400)
    ) {
        self.client = client
        self.now = now
        self.sleep = sleep
        self.reconcileDelay = reconcileDelay
    }

    // MARK: Lesen

    /// Fragt den Server. Eine Antwort, die eine zwischenzeitliche Steueraktion
    /// ueberholt hat, wird verworfen.
    func refresh() async {
        _ = await fetch(expecting: generation)
    }

    private enum FetchOutcome { case confirmed, superseded, failed }

    private func fetch(expecting expected: Int) async -> FetchOutcome {
        do {
            let fresh = try await client.playbackState()
            guard expected == generation else { return .superseded }
            adopt(fresh)
            lastFetchFailed = false
            return .confirmed
        } catch SpotifyError.nothingPlaying {
            // 204: kein Fehler, sondern der Zustand "es laeuft nichts".
            guard expected == generation else { return .superseded }
            state = nil
            setPresentation(item: nil, phase: devicesKnownEmpty ? .noDevice : .idle)
            displayedProgressMs = 0
            lastFetchFailed = false
            return .confirmed
        } catch SpotifyError.notAuthenticated {
            // Einziger Fehler, der "abgemeldet" bedeutet; gilt unabhaengig von der Generation.
            setPresentation(item: nil, phase: .loggedOut)
            controlError = nil
            lastFetchFailed = false
            return .confirmed
        } catch {
            // Ein 429 ist ein echter Fehlschlag, auch wenn die Meldung den Scheduler neu startet
            // und damit diese Aufgabe abbricht.
            if case SpotifyError.rateLimited(let retryAfter) = error {
                lastFetchFailed = true
                onRateLimited?(retryAfter)
                return .failed
            }
            // Abgebrochen (z. B. weil der Scheduler neu gestartet hat): kein Netzfehler, also
            // keine Fehlerfahne und keine schnelle Wiederholung. Der Neustart fragt ohnehin neu.
            if error is CancellationError || Task.isCancelled { return .superseded }
            // Netz, Rate-Limit, nicht lesbar ...: "wir konnten nicht fragen" heisst nicht
            // "es laeuft nichts". Letzten Zustand stehen lassen, leise weiter abfragen.
            lastFetchFailed = true
            return .failed
        }
    }

    // MARK: Geraete

    /// Laedt die Geraeteliste. Fehler lassen die bisherige Liste stehen. HTTP 204 meldet
    /// `SpotifyClient` als `.nothingPlaying` (gemeinsame Fehlerabbildung); hier heisst das
    /// schlicht "keine Geraete" und ist weder Fehler noch Aenderung der Phase.
    func loadDevices() async {
        let epoch = deviceEpoch
        let loaded: [Device]
        do {
            loaded = try await client.devices()
        } catch SpotifyError.nothingPlaying {
            loaded = []
        } catch SpotifyError.notAuthenticated {
            setPresentation(item: nil, phase: .loggedOut)
            controlError = nil
            return
        } catch SpotifyError.rateLimited(let retryAfter) {
            onRateLimited?(retryAfter)
            return
        } catch {
            return
        }
        guard epoch == deviceEpoch else { return }
        let unique = Self.uniqueDevices(loaded)
        devicesKnownEmpty = unique.isEmpty
        if devices != unique { devices = unique }
        // Ohne jedes Geraet und ohne laufende Wiedergabe ist "kein Geraet" die ehrliche Antwort.
        // Eine laufende Wiedergabe widerlegt die Liste; dort gewinnt der naechste Abruf.
        if unique.isEmpty, phase == .idle { setPresentation(item: nowPlaying, phase: .noDevice) }
    }

    /// Spielt auf `device` weiter. Optimistisch: Das Geraet gilt sofort als aktiv, der Abgleich
    /// holt die Wahrheit. Ohne Spotify-ID (eingeschraenktes Geraet) wird nichts gesendet; der
    /// Ersatzschluessel `Device.id` ist nie eine gueltige Geraete-ID.
    func transfer(to device: Device) async {
        guard let targetID = device.spotifyID, controlsEnabled else { return }
        deviceEpoch &+= 1
        devicesKnownEmpty = false
        devices = devices.map { Self.copy($0, isActive: $0.spotifyID == targetID) }
        let optimistic = state.map { Self.copy($0, device: Self.copy(device, isActive: true)) }
        await act(optimistic: optimistic) { try await self.client.transfer(toDeviceID: targetID) }
        // Gescheitert: die optimistische Liste stimmt nicht; neu laden statt raten.
        if controlError != nil { await loadDevices() }
    }

    /// Entfernt doppelte Schluessel (erste gewinnt). Geraete ohne Spotify-ID haben nur den Namen
    /// als `id`; zwei gleichnamige waeren sonst doppelte `ForEach`-Schluessel. Sie sind ohnehin
    /// nicht waehlbar und fuer den Nutzer ununterscheidbar.
    nonisolated static func uniqueDevices(_ devices: [Device]) -> [Device] {
        var seen = Set<String>()
        return devices.filter { seen.insert($0.id).inserted }
    }

    nonisolated private static func copy(_ d: Device, isActive: Bool) -> Device {
        Device(spotifyID: d.spotifyID, name: d.name, type: d.type, isActive: isActive,
               supportsVolume: d.supportsVolume, volumePercent: d.volumePercent)
    }

    // MARK: Steuern

    func togglePlayPause() async {
        switch (phase, state) {
        case (.playing, let s?):
            await act(optimistic: Self.copy(s, isPlaying: false, progressMs: displayedProgressMs)) { try await self.client.pause() }
        case (.paused, let s?):
            await act(optimistic: Self.copy(s, isPlaying: true, progressMs: displayedProgressMs)) { try await self.client.play() }
        default:
            // Ohne bekannten Titel nichts erfinden; der Abgleich zeigt, was passiert ist.
            await act(optimistic: nil) { try await self.client.play() }
        }
    }

    /// Der naechste bzw. vorherige Titel ist lokal unbekannt. Optimistisch ist nur
    /// der Fortschritt (beginnt bei 0); der Wiedergabezustand bleibt, wie er war
    /// (auf einem pausierten Geraet bleibt es nach dem Titelsprung pausiert).
    /// Der Titel selbst kommt mit dem Abgleich.
    func next() async {
        await act(optimistic: state.map { Self.copy($0, progressMs: 0) }) { try await self.client.next() }
    }

    func previous() async {
        await act(optimistic: state.map { Self.copy($0, progressMs: 0) }) { try await self.client.previous() }
    }

    func seek(toMs target: Int) async {
        let clamped = state.map { max(0, min(target, $0.item?.durationMs ?? target)) } ?? max(0, target)
        await act(optimistic: state.map { Self.copy($0, progressMs: clamped) }) { try await self.client.seek(toMs: clamped) }
    }

    /// Lautstaerke 0...100. Geraete ohne Regelung (`supportsVolume == false`) bekommen nichts gesendet.
    func setVolume(percent: Int) async {
        guard let s = state, let device = s.device, device.supportsVolume else { return }
        let clamped = max(0, min(percent, 100))
        await act(optimistic: Self.copy(s, volumePercent: clamped)) { try await self.client.setVolume(percent: clamped) }
    }

    func toggleShuffle() async {
        guard let s = state else { return }
        let target = !s.shuffle
        await act(optimistic: Self.copy(s, shuffle: target)) { try await self.client.setShuffle(target) }
    }

    func cycleRepeat() async {
        guard let s = state else { return }
        let target = Self.nextRepeatMode(after: s.repeatMode)
        await act(optimistic: Self.copy(s, repeatMode: target)) { try await self.client.setRepeat(target) }
    }

    /// Aus -> alle (Kontext) -> Titel -> aus, wie in Spotify.
    nonisolated static func nextRepeatMode(after mode: RepeatMode) -> RepeatMode {
        switch mode {
        case .off: .context
        case .context: .track
        case .track: .off
        }
    }

    private func act(optimistic: PlaybackState?, command: () async throws -> Void) async {
        // Bekanntermassen aussichtslos: kein Flackern durch Optimismus und Abgleich.
        if controlError == .premiumRequired { return }
        controlError = nil
        generation &+= 1
        let mine = generation
        if let optimistic { adopt(optimistic) }
        do {
            try await command()
        } catch SpotifyError.notAuthenticated {
            setPresentation(item: nil, phase: .loggedOut)
            controlError = nil
            return
        } catch SpotifyError.premiumRequired {
            controlError = .premiumRequired
        } catch is CancellationError {
            // kein Befehlsfehler
        } catch let error as SpotifyError {
            if case .rateLimited(let retryAfter) = error { onRateLimited?(retryAfter) }
            controlError = .rejected(error)
        } catch {
            // Befehl gescheitert: Optimismus ist jetzt vermutlich falsch. Der Abgleich
            // unten holt die Wahrheit, statt die Annahme stehen zu lassen.
        }
        scheduleReconcile(generation: mine)
    }

    private func scheduleReconcile(generation mine: Int) {
        let delay = reconcileDelay
        let sleep = self.sleep
        let attempts = reconcileAttempts
        reconciles[mine] = Task { [weak self] in
            // Mehrere Versuche: Ein Netzfehler darf unbestaetigten Optimismus nicht stehen lassen.
            for _ in 0..<attempts {
                await sleep(delay)
                // Ueberholt: gar nicht erst die API rufen.
                guard let self, self.generation == mine else { break }
                if await self.fetch(expecting: mine) != .failed { break }
            }
            self?.reconciles[mine] = nil
        }
    }

    // MARK: Bibliothek (Herz)

    /// Neuer Titel: alter Zustand ist hinfaellig, der neue wird einmal geholt.
    private func trackChanged() {
        savedEpoch &+= 1
        savedLoad?.cancel()
        savedLoad = nil
        isSaved = nil
        saveFailed = false
        guard nowPlaying?.saveableURI != nil else { return }
        savedLoad = Task { [weak self] in await self?.loadSaved() }
    }

    /// Fragt, ob das aktuelle Stueck gespeichert ist. Jeder Fehler (auch 204, das
    /// `SpotifyClient` als `.nothingPlaying` meldet und hier keinen Sinn hat) laesst den
    /// Zustand unbekannt; es gibt keinen Pfad, der aus einem Fehler `false` macht.
    func loadSaved() async {
        guard let uri = nowPlaying?.saveableURI else { return }
        let epoch = savedEpoch
        let result: Bool?
        do {
            result = try await client.isSaved(uri: uri)
        } catch SpotifyError.notAuthenticated {
            if epoch == savedEpoch {
                setPresentation(item: nil, phase: .loggedOut)
                controlError = nil
            }
            return
        } catch SpotifyError.rateLimited(let retryAfter) {
            onRateLimited?(retryAfter)
            return
        } catch {
            return
        }
        guard epoch == savedEpoch, nowPlaying?.saveableURI == uri else { return }
        isSaved = result
    }

    /// Herz getippt. Unbekannter Zustand: nichts schreiben (Speichern oder Entfernen waere
    /// geraten), stattdessen den Zustand erneut holen. Sonst optimistisch umschalten.
    /// Bewusst nicht ueber `act`: Bibliothek schreiben braucht kein Premium und darf weder
    /// `controlError` (klebriges `premiumRequired` wuerde die Wiedergabesteuerung sperren) noch
    /// den Wiedergabe-Generationszaehler oder einen Abgleich anfassen. Eigener Fehlerkanal:
    /// `saveFailed`. Scheitert der Befehl, wird die Wahrheit nachgeladen.
    func toggleSaved() async {
        guard let uri = nowPlaying?.saveableURI else { return }
        guard let current = isSaved else {
            await loadSaved()
            return
        }
        guard !savedToggleInFlight else { return }
        savedToggleInFlight = true
        defer { savedToggleInFlight = false }
        savedLoad?.cancel()
        savedEpoch &+= 1
        let epoch = savedEpoch
        saveFailed = false
        isSaved = !current
        do {
            if current { try await client.unsave(uri: uri) } else { try await client.save(uri: uri) }
            return
        } catch SpotifyError.notAuthenticated {
            setPresentation(item: nil, phase: .loggedOut)
            controlError = nil
            return
        } catch is CancellationError {
        } catch {
            if case SpotifyError.rateLimited(let retryAfter) = error { onRateLimited?(retryAfter) }
            if epoch == savedEpoch { saveFailed = true }
        }
        guard epoch == savedEpoch else { return }
        // Gescheitert: Annahme zurueck auf unbekannt, dann die Wahrheit holen.
        isSaved = nil
        savedLoad = Task { [weak self] in await self?.loadSaved() }
        await savedLoad?.value
    }

    // MARK: Abmelden

    /// Vergisst alles, was zum bisherigen Konto gehoert. Haengende Abfragen, Abgleiche und
    /// Geraeteladungen werden ueberholt, damit ihre Antwort nichts zurueckbringt.
    /// `controlError` faellt mit: `premiumRequired` ist eine Kontoeigenschaft.
    func reset() {
        generation &+= 1
        deviceEpoch &+= 1
        reconciles.values.forEach { $0.cancel() }
        reconciles = [:]
        state = nil
        setPresentation(item: nil, phase: .loggedOut)
        lastPlayed = nil
        savedEpoch &+= 1
        savedLoad?.cancel()
        savedLoad = nil
        isSaved = nil
        saveFailed = false
        devices = []
        devicesKnownEmpty = false
        controlError = nil
        lastFetchFailed = false
        displayedProgressMs = 0
        anchorProgressMs = 0
    }

    // MARK: Fortschritt

    /// Zaehlt den Fortschritt lokal hoch, begrenzt auf die Titellaenge.
    /// Der Zeitgeber ruft nur diese Methode auf.
    func tick(now: Date) {
        guard phase == .playing, let state else { return }
        let elapsedMs = Int(now.timeIntervalSince(anchorDate) * 1000)
        displayedProgressMs = Self.clamp(anchorProgressMs + max(0, elapsedMs), to: state.item?.durationMs)
    }

    // MARK: Intern

    private func adopt(_ s: PlaybackState) {
        if s.device != nil { devicesKnownEmpty = false }
        state = s
        setPresentation(item: s.item, phase: PlayerPhase(from: s))
        if let item = s.item { lastPlayed = item }
        anchorProgressMs = Self.clamp(s.progressMs, to: s.item?.durationMs)
        anchorDate = now()
        displayedProgressMs = anchorProgressMs
    }

    private static func clamp(_ ms: Int, to duration: Int?) -> Int {
        let nonNegative = max(0, ms)
        guard let duration else { return nonNegative }
        return min(nonNegative, duration)
    }

    private static func copy(
        _ s: PlaybackState,
        isPlaying: Bool? = nil,
        progressMs: Int? = nil,
        volumePercent: Int? = nil,
        device newDevice: Device? = nil,
        shuffle: Bool? = nil,
        repeatMode: RepeatMode? = nil
    ) -> PlaybackState {
        var device = newDevice ?? s.device
        if let volumePercent, let d = s.device {
            device = Device(spotifyID: d.spotifyID, name: d.name, type: d.type, isActive: d.isActive,
                            supportsVolume: d.supportsVolume, volumePercent: volumePercent)
        }
        return PlaybackState(
            item: s.item,
            isPlaying: isPlaying ?? s.isPlaying,
            progressMs: progressMs ?? s.progressMs,
            device: device,
            shuffle: shuffle ?? s.shuffle,
            repeatMode: repeatMode ?? s.repeatMode
        )
    }
}

private extension NowPlaying {
    var durationMs: Int {
        switch self {
        case .track(let t): t.durationMs
        case .episode(let e): e.durationMs
        case .localFile(let f): f.durationMs
        }
    }
}
