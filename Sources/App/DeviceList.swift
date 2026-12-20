import AppKit
import SwiftUI

/// Die Zeile "● Läuft auf  Tims iPhone  ▾". Klappt inline zu einer Liste auf; ein Tipp auf ein
/// anderes Gerät überträgt die Wiedergabe.
///
/// Bewusst inline und kein `NSMenu`/`Menu`: Ein Menü nähme dem Popover den Schlüsselstatus
/// und könnte als Schließen-und-neu-Öffnen gelesen werden (Ladeauslöser der Geräteliste).
/// Die Ansicht bleibt im selben Fenster; Sichtbarkeit und Okklusion ändern sich nicht.
struct DeviceList: View {
    let store: PlayerStore
    @State private var expanded = false

    /// Wählbar ist nur, was eine Spotify-ID hat und nicht schon aktiv ist.
    nonisolated static func canSelect(_ device: Device) -> Bool {
        device.spotifyID != nil && !device.isActive
    }

    /// Das Gerät der Wiedergabe; sonst das als aktiv gemeldete aus der Liste.
    nonisolated static func current(state: Device?, list: [Device]) -> Device? {
        state ?? list.first(where: \.isActive)
    }

    /// Die Zeile bleibt, solange es etwas zu waehlen gibt: Gerade wenn nichts aktiv ist,
    /// braucht man sie, um ueberhaupt anzufangen.
    nonisolated static func showsRow(current: Device?, list: [Device]) -> Bool {
        current != nil || !list.isEmpty
    }

    /// Beschriftung ohne Behauptung: "Laeuft auf" nur bei laufender Wiedergabe.
    nonisolated static func caption(phase: PlayerPhase, hasCurrent: Bool) -> String {
        guard hasCurrent else { return "Gerät wählen" }
        switch phase {
        case .playing: return "Läuft auf"
        case .paused: return "Pausiert auf"
        default: return "Gerät"
        }
    }

    private var current: Device? { Self.current(state: store.state?.device, list: store.devices) }

    var body: some View {
        if Self.showsRow(current: current, list: store.devices) {
            VStack(spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(current != nil && store.phase == .playing ? Color.green : Color.secondary.opacity(0.4))
                            .frame(width: 7, height: 7)
                        Text(Self.caption(phase: store.phase, hasCurrent: current != nil)).foregroundStyle(.secondary)
                        if let current {
                            Text(current.name).lineLimit(1).truncationMode(.tail)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(Self.caption(phase: store.phase, hasCurrent: current != nil)) \(current?.name ?? "")")
                .accessibilityHint(expanded ? "Geräteliste schließen" : "Geräteliste öffnen")

                if expanded {
                    list
                }
            }
            .onDisappear { expanded = false }
            // Das Popover wird nur ausgeblendet, die Ansicht bleibt: beim Schliessen einklappen.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
                if let window = note.object as? NSWindow, !window.occlusionState.contains(.visible) { expanded = false }
            }
        }
    }

    // `ForEach` bekommt eindeutige Schlüssel: `PlayerStore.uniqueDevices` entfernt Duplikate
    // beim Laden (gleichnamige Geräte ohne Spotify-ID hätten sonst dieselbe `id`).
    private var list: some View {
        VStack(spacing: 2) {
            ForEach(store.devices) { device in
                let selectable = Self.canSelect(device)
                Button {
                    expanded = false
                    Task { await store.transfer(to: device) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: device.isActive ? "checkmark" : "circle.fill")
                            .font(.system(size: device.isActive ? 10 : 4))
                            .frame(width: 12)
                            .foregroundStyle(device.isActive ? .green : .clear)
                        Text(device.name).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        if device.spotifyID == nil {
                            Text("nicht wählbar").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .font(.callout)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!selectable || !store.controlsEnabled)
                .opacity(device.spotifyID == nil ? 0.5 : 1)
            }
        }
        .padding(.leading, 2)
    }
}
