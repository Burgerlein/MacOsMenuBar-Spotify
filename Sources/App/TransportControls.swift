import SwiftUI

/// Fortschrittsbalken, Zeiten, Transporttasten und Lautstaerke.
/// Fortschritt und Lautstaerke werden erst beim Loslassen gesendet, nie waehrend des Ziehens.
struct TransportControls: View {
    let store: PlayerStore
    /// Erzwingt "ausgegraut" (Leerzustaende zeigen die Tasten nur als Platzhalter).
    var enabled: Bool? = nil

    @State private var scrubFraction: Double?
    @State private var volumeDraft: Double?

    private var active: Bool {
        enabled ?? PopoverView.transportEnabled(phase: store.phase, controlsEnabled: store.controlsEnabled)
    }

    private var durationMs: Int { store.nowPlaying?.durationMsValue ?? 0 }

    var body: some View {
        VStack(spacing: 10) {
            progress
            buttons
            volume
        }
        .disabled(!active)
        .opacity(active ? 1 : 0.4)
    }

    // MARK: Fortschritt

    private var progress: some View {
        let fraction = durationMs > 0 ? Double(store.displayedProgressMs) / Double(durationMs) : 0
        let shownMs = scrubFraction.map { PopoverView.seekTarget(fraction: $0, durationMs: durationMs) } ?? store.displayedProgressMs
        return VStack(spacing: 2) {
            Slider(
                value: Binding(get: { scrubFraction ?? min(max(fraction, 0), 1) }, set: { scrubFraction = $0 }),
                in: 0...1
            ) { editing in
                guard !editing, let target = scrubFraction else { return }
                let ms = PopoverView.seekTarget(fraction: target, durationMs: durationMs)
                // Entwurf behalten, bis der optimistische Wert im Store steht (kein Zurueckspringen).
                Task {
                    await store.seek(toMs: ms)
                    scrubFraction = nil
                }
            }
            .controlSize(.small)
            .disabled(durationMs == 0)
            HStack {
                Text(PopoverView.zeitText(shownMs))
                Spacer()
                Text(PopoverView.zeitText(durationMs))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    // MARK: Tasten

    private var buttons: some View {
        let state = store.state
        return HStack(spacing: 22) {
            symbolButton("shuffle", tint: (state?.shuffle ?? false) ? .green : .primary, label: "Zufällig") {
                await store.toggleShuffle()
            }
            symbolButton("backward.fill", label: "Zurück") { await store.previous() }
            symbolButton(store.phase == .playing ? "pause.circle.fill" : "play.circle.fill", size: 38,
                         label: store.phase == .playing ? "Pause" : "Wiedergabe") {
                await store.togglePlayPause()
            }
            symbolButton("forward.fill", label: "Weiter") { await store.next() }
            symbolButton(state?.repeatMode == .track ? "repeat.1" : "repeat",
                         tint: (state?.repeatMode ?? .off) == .off ? .primary : .green, label: "Wiederholen") {
                await store.cycleRepeat()
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func symbolButton(_ name: String, size: CGFloat = 16, tint: Color = .primary, label: String,
                              action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: {
            Image(systemName: name).font(.system(size: size)).foregroundStyle(tint)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: Lautstaerke

    @ViewBuilder
    private var volume: some View {
        let availability = PopoverView.volumeAvailability(for: store.state?.device)
        let current: Double = {
            if case .adjustable(let v) = availability { return Double(v) }
            return 0
        }()
        let adjustable = availability != .unavailable
        HStack(spacing: 8) {
            Image(systemName: "speaker.wave.2.fill").foregroundStyle(.secondary).font(.caption)
            Slider(
                value: Binding(get: { volumeDraft ?? current }, set: { volumeDraft = $0 }),
                in: 0...100
            ) { editing in
                guard !editing, let target = volumeDraft else { return }
                Task {
                    await store.setVolume(percent: Int(target.rounded()))
                    volumeDraft = nil
                }
            }
            .controlSize(.small)
            .disabled(!adjustable)
            Text(adjustable ? "\(Int((volumeDraft ?? current).rounded()))" : "–")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 28, alignment: .trailing)
        }
        .opacity(adjustable ? 1 : 0.4)
        .help(adjustable ? "" : "Dieses Gerät lässt sich nicht von hier lauter oder leiser stellen.")
    }
}

private extension NowPlaying {
    var durationMsValue: Int {
        switch self {
        case .track(let t): t.durationMs
        case .episode(let e): e.durationMs
        case .localFile(let f): f.durationMs
        }
    }
}
