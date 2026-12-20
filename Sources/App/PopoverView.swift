import AppKit
import SwiftUI

/// Ob und wie die Lautstaerke eines Geraets einstellbar ist.
enum VolumeAvailability: Equatable {
    case adjustable(Int)
    case unavailable
}

/// Der Inhalt des Popovers. Schaltet nach `PlayerPhase` zwischen vier Zustaenden um.
struct PopoverView: View {
    static let width: CGFloat = 320

    let model: AppModel
    private var store: PlayerStore { model.store }

    enum Screen: Equatable { case player, nothingPlaying, noDevice, loggedOut }

    var body: some View {
        VStack(spacing: 12) {
            switch Self.screen(for: store.phase) {
            case .player:
                if let item = store.nowPlaying {
                    NowPlayingHeader(item: item, cache: model.artwork, isSaved: store.isSaved, saveFailed: store.saveFailed) {
                        Task { await store.toggleSaved() }
                    }
                }
                TransportControls(store: store)
            case .nothingPlaying:
                emptyState(hint: nil)
            case .noDevice:
                emptyState(hint: "Kein Gerät erreichbar. Öffne Spotify auf einem Gerät, damit es hier erscheint.")
            case .loggedOut:
                LoggedOutView(login: model.login, saveFailed: model.auth?.saveFailureFlag.isSet ?? false)
            }

            if let hint = Self.controlHint(for: store.controlError), store.phase != .loggedOut {
                Label(hint, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()
            HStack(alignment: .top, spacing: 8) {
                if store.phase != .loggedOut {
                    DeviceList(store: store)
                } else {
                    Spacer(minLength: 0)
                }
                OverflowMenu(model: model)
            }
        }
        .padding(16)
        .frame(width: Self.width)
        .background(PopoverWindowReader { [model] in model.attachPopoverWindow($0) })
    }

    // MARK: Leerzustaende

    @ViewBuilder
    private func emptyState(hint: String?) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "music.note")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("Gerade läuft nichts").font(.headline)
            if let hint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let text = Self.lastPlayedText(store.lastPlayed) {
                Button {
                    Task { await store.togglePlayPause() }
                } label: {
                    Text(text).font(.callout).lineLimit(1).truncationMode(.tail)
                }
                .buttonStyle(.link)
                .disabled(!store.controlsEnabled)   // ohne Geraet: Klick scheitert sichtbar (404 -> Hinweis)
                .help("Klicken, um fortzusetzen")
            }
            TransportControls(store: store, enabled: false)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    // MARK: Reine Regeln

    nonisolated static func screen(for phase: PlayerPhase) -> Screen {
        switch phase {
        case .playing, .paused: .player
        case .idle: .nothingPlaying
        case .noDevice: .noDevice
        case .loggedOut: .loggedOut
        }
    }

    /// "m:ss"; Stunden zaehlen als Minuten (60:00), nie negativ, abgeschnitten statt gerundet.
    nonisolated static func zeitText(_ ms: Int) -> String {
        let total = max(0, ms) / 1000
        return "\(total / 60):" + (total % 60 < 10 ? "0" : "") + "\(total % 60)"
    }

    /// `supportsVolume` entscheidet, nicht das Vorhandensein eines Wertes.
    nonisolated static func volumeAvailability(for device: Device?) -> VolumeAvailability {
        guard let device, device.supportsVolume else { return .unavailable }
        return .adjustable(max(0, min(device.volumePercent ?? 0, 100)))
    }

    nonisolated static func transportEnabled(phase: PlayerPhase, controlsEnabled: Bool) -> Bool {
        controlsEnabled && (phase == .playing || phase == .paused)
    }

    nonisolated static func controlHint(for error: PlayerStore.ControlError?) -> String? {
        switch error {
        case nil:
            return nil
        case .premiumRequired:
            return "Zum Steuern der Wiedergabe braucht Spotify ein Premium-Konto."
        case .rejected(.noActiveDevice):
            return "Kein aktives Gerät. Starte Spotify auf einem Gerät."
        case .rejected(.rateLimited):
            return "Spotify bremst gerade. Gleich noch einmal versuchen."
        case .rejected(.transport):
            return "Keine Verbindung zu Spotify. Der Befehl wurde nicht ausgeführt."
        case .rejected:
            return "Spotify hat den Befehl nicht angenommen."
        }
    }

    /// Ziel in Millisekunden aus einem Anteil 0...1, begrenzt auf die Laenge.
    nonisolated static func seekTarget(fraction: Double, durationMs: Int) -> Int {
        guard durationMs > 0 else { return 0 }
        return Int((max(0, min(fraction, 1)) * Double(durationMs)).rounded())
    }

    nonisolated static func lastPlayedText(_ item: NowPlaying?) -> String? {
        guard let item else { return nil }
        return item.subtitle.isEmpty ? "Zuletzt: \(item.title)" : "Zuletzt: \(item.title) · \(item.subtitle)"
    }
}

/// Zustand 4: nicht angemeldet.
private struct LoggedOutView: View {
    let login: LoginFlow
    /// Die letzte Anmeldung liess sich nicht im Schluesselbund sichern und ging darum verloren.
    let saveFailed: Bool

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("Mit Spotify verbinden").font(.headline)
            switch login.state {
            case .idle, .failed:
                Button("Anmelden") { login.start() }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .controlSize(.large)
                if case .failed(let message) = login.state {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .waiting:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Warte auf den Browser …")
                }
                Button("Abbrechen") { login.cancel() }
            }
            if saveFailed {
                Text("Die letzte Anmeldung konnte nicht im Schlüsselbund gespeichert werden und ging deshalb verloren.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Einmalig im Browser bei Spotify anmelden. Danach bleibt SpotiMenu verbunden.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}
