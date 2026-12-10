import AppKit
import OSLog
import SwiftUI

/// Setzt die Teile zusammen und haelt Store und Scheduler im Gleichschritt.
///
/// Eigentumskette: Modell -> Scheduler -> `onPoll`; der Rueckruf haelt den Store nur schwach.
/// Der Store haelt `onRateLimited`, das den Scheduler nur schwach haelt. So gibt es keinen
/// Zyklus, und ein fallengelassenes Modell hoert auf zu fragen.
@MainActor
final class AppModel {
    let store: PlayerStore
    let scheduler: PollScheduler
    let artwork: ArtworkCache
    /// Die Anmeldung der Produktion (in Tests mit Fake-Client `nil`).
    let auth: AuthService?
    /// Der Anmeldeablauf, an den der Anmelden-Knopf im Popover gebunden ist.
    let login: LoginFlow

    private(set) var popoverOpen = false
    /// Ob je das Fenster des Popovers gemeldet wurde. Bleibt es `false`, obwohl der Nutzer
    /// geklickt hat, steht ein Fehler im Protokoll (siehe `diagnoseMissingPopoverWindow`).
    private(set) var popoverWindowFound = false

    private weak var popoverWindow: NSWindow?
    private var windowObservers: [NSObjectProtocol] = []
    private var diagnosticObserver: NSObjectProtocol?
    private static let log = Logger(subsystem: "de.brickmakers.spotimenu", category: "Popover")

    /// Produktion: echte Anmeldung und echter Client.
    static func production(environment: [String: String] = ProcessInfo.processInfo.environment) -> AppModel {
        let auth = makeAuth(environment: environment)
        return AppModel(client: SpotifyClient(auth: auth), auth: auth)
    }

    /// Der einzige Ort, der den Schluesselbund-Speicher der Anmeldung baut (Test pinnt ihn).
    static func makeAuth(environment: [String: String]) -> AuthService {
        let service = keychainService(environment: environment)
        return AuthService(
            store: KeychainTokenStore(service: service),
            saveFailureFlag: UserDefaultsSaveFailureFlag(key: service + ".saveFailed")
        )
    }

    nonisolated static let productionKeychainService = "de.brickmakers.spotimenu"
    nonisolated static let testHostKeychainService = "de.brickmakers.spotimenu.testhost"

    /// Der Testhost ist die App selbst. Er darf nie in die echten Zugangsdaten des Nutzers
    /// greifen (Token erneuern, Refresh-Token ueberschreiben, ihn abmelden): eigener Dienstname.
    nonisolated static func keychainService(environment: [String: String]) -> String {
        environment["XCTestConfigurationFilePath"] == nil ? productionKeychainService : testHostKeychainService
    }

    init(
        client: any SpotifyControlling,
        observer: any SystemStateObserving = SystemNotificationObserver(),
        artwork: ArtworkCache = ArtworkCache(),
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        auth: AuthService? = nil
    ) {
        let store = PlayerStore(client: client)
        let scheduler = PollScheduler(onPoll: { [weak store] in await store?.refresh() }, observer: observer, sleep: sleep)
        store.onRateLimited = { [weak scheduler] in scheduler?.noteRateLimit(retryAfter: $0) }
        self.store = store
        self.scheduler = scheduler
        self.artwork = artwork
        self.auth = auth
        // Nach erfolgreicher Anmeldung sofort fragen, statt auf den naechsten Takt zu warten.
        // Das Modell ist hier noch nicht fertig gebaut; der Vermittler bekommt es danach (schwach).
        let relay = ModelRelay()
        self.login = LoginFlow(
            perform: { try await auth?.login() },
            onSuccess: { [relay] in await relay.model?.loginSucceeded() }
        )
        relay.model = self

        observeStore()
        observeKeyWindowsForDiagnostics()
        syncContext()
        scheduler.start()
    }

    isolated deinit {
        tickerTask?.cancel()
        scheduler.stop()
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        if let diagnosticObserver { NotificationCenter.default.removeObserver(diagnosticObserver) }
    }

    /// Schreibt NUR die eigenen Felder in den Kontext. `update` ersetzt den ganzen Kontext;
    /// darum vom aktuellen `scheduler.context` ausgehen, sonst gehen Systemruhe, Bildschirmruhe
    /// und Sperre verloren und die App fragt durch die Nacht.
    func syncContext() {
        var context = scheduler.context
        context.popoverOpen = popoverOpen
        context.isPlaying = store.phase == .playing
        context.lastFetchFailed = store.lastFetchFailed
        // Nach gelungener Anmeldung zaehlt die Sitzung, nicht die (noch alte) Phase: Scheitert der
        // erste Abruf am Netz, bliebe die Phase `.loggedOut` und der Takt stuende still.
        if store.phase != .loggedOut { loginGrace = false }
        context.loggedOut = store.phase == .loggedOut && !loginGrace
        scheduler.update(context)
        updateTicker()
    }

    // MARK: Fortschritts-Ticker

    /// Der Balken wird nur fortgeschrieben, wenn ihn jemand sieht und er sich bewegt.
    nonisolated static func shouldTick(open: Bool, phase: PlayerPhase) -> Bool {
        open && phase == .playing
    }

    /// Nur fuer Tests sichtbar: laeuft der Ticker gerade?
    /// Aus dem Abbruchzustand der Aufgabe abgeleitet, nicht aus dem Vorhandensein des Handles:
    /// Das Handle bleibt nach `cancel()` stehen, damit ein vergessenes `cancel()` sichtbar bleibt.
    var tickerRunning: Bool { tickerTask.map { !$0.isCancelled } ?? false }
    private var tickerTask: Task<Void, Never>?

    private func updateTicker() {
        let wanted = Self.shouldTick(open: popoverOpen, phase: store.phase)
        if wanted, !tickerRunning {
            store.tick(now: Date())   // sofort richtig, nicht erst nach dem ersten Takt
            tickerTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled, let self else { return }
                    self.store.tick(now: Date())
                }
            }
        } else if !wanted, let task = tickerTask {
            task.cancel()
        }
    }

    /// `@Observable` meldet vor der Aenderung; darum erst im naechsten Durchlauf lesen.
    private func observeStore() {
        withObservationTracking {
            _ = store.phase
            _ = store.lastFetchFailed
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.syncContext()
                self?.observeStore()
            }
        }
    }

    // MARK: Anmelden / Abmelden

    private var loginGrace = false

    @MainActor private final class ModelRelay { weak var model: AppModel? }

    /// Eine erfolgreiche Anmeldung hebt das Aussetzen des Takts selbst auf, nicht erst ein
    /// gelungener Abruf. Antwortet Spotify danach ausdruecklich mit "nicht angemeldet" (kein
    /// Netzfehler), gilt wieder die Phase.
    func loginSucceeded() async {
        loginGrace = true
        syncContext()
        scheduler.pollNow()
        await store.refresh()
        if store.phase == .loggedOut, !store.lastFetchFailed { loginGrace = false }
        syncContext()
    }

    /// Verwirft die Anmeldung und setzt die Anzeige zurueck. Erst das Token (damit eine neue
    /// Abfrage nichts mehr findet), dann der Store (damit eine alte Antwort nichts zurueckbringt).
    /// Scheitert das Loeschen im Schluesselbund, ist die Sitzung im Speicher trotzdem weg; der
    /// Nutzer erfaehrt aber, dass beim naechsten Start die alte Anmeldung zurueckkaeme.
    func signOut() async {
        login.cancel()
        loginGrace = false
        var failure: String?
        do {
            try await auth?.logout()
        } catch {
            failure = "Abmelden hat die gespeicherte Anmeldung nicht entfernt (\(error.localizedDescription)). "
                + "Beim nächsten Start wärst du wieder angemeldet."
        }
        store.reset()
        if let failure { login.report(failure) }
    }

    // MARK: Popover

    func setPopoverOpen(_ open: Bool) {
        guard open != popoverOpen else { return }
        popoverOpen = open
        syncContext()
        // Der Nutzer hat gerade geklickt, weil er es jetzt wissen will: nicht den Rest des
        // (womoeglich 30 s langen) Wartens abwarten. `update` allein verwirft die Wartezeit nur.
        if open {
            scheduler.pollNow()
            // Die Geraeteliste nur hier, nicht mit jedem Takt.
            Task { @MainActor [store] in await store.loadDevices() }
        }
    }

    /// Wird von `PopoverWindowReader` mit genau dem Fenster gerufen, in dem der Popover-Inhalt
    /// lebt. "Offen" heisst sichtbar (`isVisible` und Okklusionszustand), nicht Schluesselfenster:
    /// Ein Menue im Popover nimmt ihm den Schluesselstatus, schliesst es aber nicht.
    func attachPopoverWindow(_ window: NSWindow?) {
        guard window !== popoverWindow else { return }
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        windowObservers = []
        popoverWindow = window
        guard let window else {
            setPopoverOpen(false)
            return
        }
        popoverWindowFound = true
        let center = NotificationCenter.default
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification] {
            let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshPopoverVisibility() }
            }
            windowObservers.append(token)
        }
        refreshPopoverVisibility()
    }

    private func refreshPopoverVisibility() {
        guard let window = popoverWindow else { return setPopoverOpen(false) }
        setPopoverOpen(window.isVisible && window.occlusionState.contains(.visible))
    }

    /// Ein stilles Scheitern waere hier der eigentliche Fehler: Taucht ein Menueleistenfenster
    /// auf, ohne dass der Leser ein Fenster gemeldet hat, wird das protokolliert (Konsole,
    /// Kategorie "Popover"). Der Klassenname dient nur dieser Meldung, nie dem Verhalten.
    private func observeKeyWindowsForDiagnostics() {
        diagnosticObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] note in
            let name = (note.object as? NSWindow).map { String(describing: type(of: $0)) } ?? ""
            MainActor.assumeIsolated { self?.diagnoseMissingPopoverWindow(candidateClassName: name) }
        }
    }

    func diagnoseMissingPopoverWindow(candidateClassName: String) {
        guard Self.looksLikePopover(candidateClassName), !popoverWindowFound else { return }
        Self.log.fault("Popover-Fenster (\(candidateClassName, privacy: .public)) erschienen, aber PopoverWindowReader hat nie ein Fenster gemeldet: Abfrage beim Oeffnen und 2-s-Takt sind wirkungslos.")
    }

    nonisolated static func looksLikePopover(_ className: String) -> Bool {
        className.contains("MenuBarExtra")
    }
}

/// Meldet das Fenster, in dem die Ansicht lebt (`viewDidMoveToWindow`), statt es zu erraten.
struct PopoverWindowReader: NSViewRepresentable {
    let onWindow: @MainActor (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = ReaderView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? ReaderView)?.onWindow = onWindow
    }

    private final class ReaderView: NSView {
        var onWindow: (@MainActor (NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let window = window
            // Nicht mitten im Layout schreiben: eine Runde spaeter melden.
            Task { @MainActor [weak self] in self?.onWindow?(window) }
        }
    }
}
