import AppKit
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
    let artwork = ArtworkCache()

    private var popoverOpen = false
    private var windowObservers: [NSObjectProtocol] = []

    init() {
        let auth = AuthService()
        let store = PlayerStore(client: SpotifyClient(auth: auth))
        let scheduler = PollScheduler(onPoll: { [weak store] in await store?.refresh() })
        store.onRateLimited = { [weak scheduler] in scheduler?.noteRateLimit(retryAfter: $0) }
        self.store = store
        self.scheduler = scheduler

        observeStore()
        observePopover()
        syncContext()
        // Die Testumgebung nutzt die App als Host: dort weder Schluesselbund noch Netz anfassen.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            scheduler.start()
        }
    }

    isolated deinit {
        scheduler.stop()
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    /// Schreibt NUR die eigenen Felder in den Kontext. `update` ersetzt den ganzen Kontext;
    /// darum vom aktuellen `scheduler.context` ausgehen, sonst gehen Systemruhe, Bildschirmruhe
    /// und Sperre verloren und die App fragt durch die Nacht.
    private func syncContext() {
        var context = scheduler.context
        context.popoverOpen = popoverOpen
        context.isPlaying = store.phase == .playing
        context.lastFetchFailed = store.lastFetchFailed
        scheduler.update(context)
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

    // MARK: Popover

    /// Das Popover meldet seinen Zustand nicht selbst; sein Fenster (`MenuBarExtraWindow`)
    /// wird Schluesselfenster beim Oeffnen und verliert es beim Schliessen.
    private func observePopover() {
        let center = NotificationCenter.default
        for (name, open) in [(NSWindow.didBecomeKeyNotification, true), (NSWindow.didResignKeyNotification, false)] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let isPopover = (note.object as? NSWindow).map { String(describing: type(of: $0)).contains("MenuBarExtraWindow") } ?? false
                guard isPopover else { return }
                MainActor.assumeIsolated { self?.setPopoverOpen(open) }
            }
            windowObservers.append(token)
        }
    }

    func setPopoverOpen(_ open: Bool) {
        guard open != popoverOpen else { return }
        popoverOpen = open
        syncContext()
        // Der Nutzer hat gerade geklickt, weil er es jetzt wissen will: nicht den Rest des
        // (womoeglich 30 s langen) Wartens abwarten. `update` allein verwirft die Wartezeit nur.
        if open { scheduler.pollNow() }
    }
}

@main
struct SpotiMenuApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            // Platzhalter bis Aufgabe 10 (Popover-Inhalt).
            VStack(spacing: 8) {
                Text("SpotiMenu")
                Button("Beenden") { NSApplication.shared.terminate(nil) }
            }
            .padding()
        } label: {
            MenuBarLabelView(store: model.store, cache: model.artwork)
        }
        .menuBarExtraStyle(.window)
    }
}
