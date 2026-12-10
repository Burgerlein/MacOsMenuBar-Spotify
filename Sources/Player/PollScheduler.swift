import AppKit
import Foundation

/// Alles, was die Abfragefrequenz bestimmt. Alle Felder haben Standardwerte.
struct PollContext: Equatable {
    var popoverOpen = false
    var isPlaying = false
    var displayAsleep = false
    var screenLocked = false
    var systemAsleep = false
    var backoffUntil: Date? = nil
    /// Die letzte Abfrage bzw. der letzte Abgleich ist gescheitert (`PlayerStore.lastFetchFailed`).
    var lastFetchFailed = false
    /// Abgemeldet: Es gibt nichts zu fragen. Die Anmeldung loest selbst einen Abruf aus.
    var loggedOut = false

    /// Mindestens eines davon heisst: gerade schaut niemand hin oder das System schlaeft.
    var dormant: Bool { systemAsleep || displayAsleep || screenLocked }
}

enum PollInterval: Equatable {
    case seconds(TimeInterval), suspended
}

/// Signale des Betriebssystems, auf die das Abfragen reagiert.
enum SystemSignal: Equatable {
    case systemSleep, systemWake, displaySleep, displayWake, screenLocked, screenUnlocked
}

/// Naht zum Betriebssystem: Die Zustandsmaschine kennt keine echten Mitteilungen.
@MainActor
protocol SystemStateObserving: AnyObject {
    func start(_ handler: @escaping @MainActor (SystemSignal) -> Void)
    func stop()
}

/// Entscheidet, wie oft Spotify gefragt wird, und treibt `onPoll` im Takt.
///
/// Leitregeln: Kein Netz fuer einen Bildschirm, den niemand ansieht (Akku). Und nach
/// einer gescheiterten Abfrage bald wieder fragen, damit unbestaetigter Optimismus des
/// `PlayerStore` nicht lange stehen bleibt (Sicherungsnetz gegen Luegen).
@MainActor
final class PollScheduler {
    // Die Tabelle. Spike: 250 Aufrufe/300 s ohne 429; 2 s sind 15 je 30 s und damit weit darunter.
    static let popoverOpenInterval: TimeInterval = 2
    static let playingInterval: TimeInterval = 8
    static let idleInterval: TimeInterval = 30
    static let unwatchedInterval: TimeInterval = 60
    /// Obergrenze nach gescheiterter Abfrage, solange jemand hinsehen koennte.
    static let retryAfterFailureInterval: TimeInterval = 5
    /// Faktor waehrend eines Rate-Limit-Fensters.
    static let rateLimitFactor: TimeInterval = 2

    /// Rein: Tabelle von Kontext und Zeit auf Intervall. Keine Zeitgeber, keine Seiteneffekte.
    static func interval(for ctx: PollContext, now: Date) -> PollInterval {
        if ctx.systemAsleep || ctx.loggedOut { return .suspended }

        // Ein offenes Popover schlaegt die Bildschirmruhe: Es ist ja sichtbar.
        let unwatched = !ctx.popoverOpen && (ctx.displayAsleep || ctx.screenLocked)
        var seconds: TimeInterval
        if ctx.popoverOpen {
            seconds = popoverOpenInterval
        } else if unwatched {
            seconds = unwatchedInterval
        } else {
            seconds = ctx.isPlaying ? playingInterval : idleInterval
        }

        // Waehrend eines Rate-Limit-Fensters nie schneller (Spotify hat gebeten zu warten);
        // sonst nach einem Fehlschlag bald erneut, aber nie fuer einen unbeachteten Bildschirm.
        let backingOff = ctx.backoffUntil.map { now < $0 } ?? false
        if backingOff {
            seconds *= rateLimitFactor
        } else if ctx.lastFetchFailed && !unwatched {
            seconds = min(seconds, retryAfterFailureInterval)
        }
        return .seconds(seconds)
    }

    /// Aktueller Kontext. Wer `update` ruft, sollte diesen Wert aendern und zurueckgeben,
    /// damit die vom System gesetzten Felder nicht ueberschrieben werden.
    private(set) var context = PollContext()

    private let onPoll: () async -> Void
    private let observer: any SystemStateObserving
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async -> Void

    private var rateLimitedUntil: Date?
    private var task: Task<Void, Never>?
    private var running = false

    init(
        onPoll: @escaping () async -> Void,
        observer: any SystemStateObserving = SystemNotificationObserver(),
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.onPoll = onPoll
        self.observer = observer
        self.now = now
        self.sleep = sleep
    }

    /// Kontext inklusive des intern gemerkten Rate-Limit-Fensters.
    private var effective: PollContext {
        var c = context
        c.backoffUntil = [c.backoffUntil, rateLimitedUntil].compactMap { $0 }.max()
        return c
    }

    // MARK: Steuerung

    func start() {
        guard !running else { return }
        running = true
        observer.start { [weak self] in self?.handle($0) }
        restart(pollNow: true)
    }

    func stop() {
        running = false
        observer.stop()
        task?.cancel()
        task = nil
    }

    func update(_ ctx: PollContext) {
        let old = effective
        context = ctx
        changed(from: old)
    }

    /// Sofort fragen und danach im Takt weiter (z. B. Popover geoeffnet: der Nutzer will es jetzt
    /// wissen). `update` allein verwirft die bereits gewartete Zeit. Im Ruhezustand: nichts.
    func pollNow() {
        guard running, nextSeconds() != nil else { return }
        restart(pollNow: true)
    }

    func noteRateLimit(retryAfter: TimeInterval) {
        let old = effective
        rateLimitedUntil = now().addingTimeInterval(max(SpotifyError.minRetryAfter, retryAfter))
        changed(from: old)
    }

    // MARK: Intern

    private func handle(_ signal: SystemSignal) {
        let old = effective
        switch signal {
        case .systemSleep: context.systemAsleep = true
        case .systemWake: context.systemAsleep = false
        case .displaySleep: context.displayAsleep = true
        case .displayWake: context.displayAsleep = false
        case .screenLocked: context.screenLocked = true
        case .screenUnlocked: context.screenLocked = false
        }
        changed(from: old)
    }

    private func changed(from old: PollContext) {
        guard running else { return }
        let new = effective
        guard new != old else { return }
        // Aufgewacht: sofort fragen, nicht erst das (womoeglich lange) Intervall abwarten.
        restart(pollNow: old.dormant && !new.dormant)
    }

    /// Naechstes Intervall in Sekunden; `nil` heisst ausgesetzt.
    private func nextSeconds() -> TimeInterval? {
        guard case .seconds(let s) = Self.interval(for: effective, now: now()) else { return nil }
        return s
    }

    private func restart(pollNow: Bool) {
        task?.cancel()
        // Nur schwach auf `self` zeigen: ein fallengelassener Scheduler hoert auf zu fragen.
        let onPoll = self.onPoll
        let sleep = self.sleep
        task = Task { @MainActor [weak self] in
            var immediate = pollNow
            while !Task.isCancelled {
                // Ausgesetzt: Schleife endet, die naechste Aenderung startet sie neu.
                guard let seconds = self?.nextSeconds() else { return }
                if immediate {
                    await onPoll()
                    if Task.isCancelled { return }
                }
                await sleep(.seconds(seconds))
                immediate = true
            }
        }
    }
}

/// Echte Mitteilungen: Ruhe/Aufwachen und Bildschirmruhe ueber `NSWorkspace`,
/// Bildschirmsperre ueber das verteilte Mitteilungszentrum.
@MainActor
final class SystemNotificationObserver: SystemStateObserving {
    private var tokens: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    func start(_ handler: @escaping @MainActor (SystemSignal) -> Void) {
        guard tokens.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let table: [(NotificationCenter, Notification.Name, SystemSignal)] = [
            (workspace, NSWorkspace.willSleepNotification, .systemSleep),
            (workspace, NSWorkspace.didWakeNotification, .systemWake),
            (workspace, NSWorkspace.screensDidSleepNotification, .displaySleep),
            (workspace, NSWorkspace.screensDidWakeNotification, .displayWake),
            (distributed, Notification.Name("com.apple.screenIsLocked"), .screenLocked),
            (distributed, Notification.Name("com.apple.screenIsUnlocked"), .screenUnlocked),
        ]
        for (center, name, signal) in table {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { handler(signal) }
            }
            tokens.append((center, token))
        }
    }

    func stop() {
        for (center, token) in tokens { center.removeObserver(token) }
        tokens = []
    }
}
