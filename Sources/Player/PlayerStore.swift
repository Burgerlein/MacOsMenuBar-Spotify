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
    private(set) var displayedProgressMs: Int = 0
    private(set) var lastPlayed: NowPlaying?

    /// Ausstehende Abgleiche je Generation; nur fuer Tests sichtbar.
    @ObservationIgnored private(set) var reconciles: [Int: Task<Void, Never>] = [:]

    @ObservationIgnored private let client: any SpotifyControlling
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private let reconcileDelay: Duration

    /// Zaehlt Steueraktionen. Siehe Typkommentar.
    @ObservationIgnored private var generation = 0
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
        await fetch(expecting: generation)
    }

    private func fetch(expecting expected: Int) async {
        do {
            let fresh = try await client.playbackState()
            guard expected == generation else { return }
            adopt(fresh)
        } catch SpotifyError.nothingPlaying {
            // 204: kein Fehler, sondern der Zustand "es laeuft nichts".
            guard expected == generation else { return }
            state = nil
            phase = .idle
            displayedProgressMs = 0
        } catch SpotifyError.notAuthenticated {
            // Einziger Fehler, der "abgemeldet" bedeutet; gilt unabhaengig von der Generation.
            phase = .loggedOut
        } catch {
            // Netz, Rate-Limit, nicht lesbar ...: "wir konnten nicht fragen" heisst nicht
            // "es laeuft nichts". Letzten Zustand stehen lassen, leise weiter abfragen.
        }
    }

    // MARK: Steuern

    func togglePlayPause() async {
        switch (phase, state) {
        case (.playing, let s?):
            await act(optimistic: Self.copy(s, isPlaying: false)) { try await self.client.pause() }
        case (.paused, let s?):
            await act(optimistic: Self.copy(s, isPlaying: true)) { try await self.client.play() }
        default:
            // Ohne bekannten Titel nichts erfinden; der Abgleich zeigt, was passiert ist.
            await act(optimistic: nil) { try await self.client.play() }
        }
    }

    /// Der naechste bzw. vorherige Titel ist lokal unbekannt. Optimistisch ist nur,
    /// was sicher stimmt: Wiedergabe laeuft, Fortschritt beginnt bei 0. Der Titel
    /// selbst kommt mit dem Abgleich.
    func next() async {
        await act(optimistic: state.map { Self.copy($0, isPlaying: true, progressMs: 0) }) { try await self.client.next() }
    }

    func previous() async {
        await act(optimistic: state.map { Self.copy($0, isPlaying: true, progressMs: 0) }) { try await self.client.previous() }
    }

    func seek(toMs target: Int) async {
        let clamped = state.map { max(0, min(target, $0.item?.durationMs ?? target)) } ?? max(0, target)
        await act(optimistic: state.map { Self.copy($0, progressMs: clamped) }) { try await self.client.seek(toMs: clamped) }
    }

    private func act(optimistic: PlaybackState?, command: () async throws -> Void) async {
        generation &+= 1
        let mine = generation
        if let optimistic { adopt(optimistic) }
        do {
            try await command()
        } catch SpotifyError.notAuthenticated {
            phase = .loggedOut
            return
        } catch {
            // Befehl gescheitert: Optimismus ist jetzt vermutlich falsch. Der Abgleich
            // unten holt die Wahrheit, statt die Annahme stehen zu lassen.
        }
        scheduleReconcile(generation: mine)
    }

    private func scheduleReconcile(generation mine: Int) {
        let delay = reconcileDelay
        let sleep = self.sleep
        reconciles[mine] = Task { [weak self] in
            await sleep(delay)
            guard let self else { return }
            await self.fetch(expecting: mine)
            self.reconciles[mine] = nil
        }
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
        state = s
        phase = PlayerPhase(from: s)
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

    private static func copy(_ s: PlaybackState, isPlaying: Bool? = nil, progressMs: Int? = nil) -> PlaybackState {
        PlaybackState(
            item: s.item,
            isPlaying: isPlaying ?? s.isPlaying,
            progressMs: progressMs ?? s.progressMs,
            device: s.device,
            shuffle: s.shuffle,
            repeatMode: s.repeatMode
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
