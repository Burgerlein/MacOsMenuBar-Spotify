import AppKit
import ServiceManagement
import SwiftUI

/// Das ⋯-Menü unten rechts im Popover: Autostart, Spotify öffnen, Abmelden, Beenden.
struct OverflowMenu: View {
    let model: AppModel
    @State private var launchEnabled = false
    @State private var needsApproval = false
    @State private var launchError: String?

    nonisolated static let spotifyURL = URL(string: "spotify:")!

    nonisolated static func launchErrorText(_ error: Error) -> String {
        "Autostart ließ sich nicht ändern: \(error.localizedDescription)"
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Menu {
                Toggle("Bei der Anmeldung starten", isOn: Binding(
                    get: { launchEnabled },
                    set: { setLaunch($0) }
                ))
                if needsApproval {
                    Button("Autostart in den Systemeinstellungen freigeben …") {
                        SMAppService.openSystemSettingsLoginItems()
                    }
                }
                Button("In Spotify öffnen") { NSWorkspace.shared.open(Self.spotifyURL) }
                Divider()
                Button("Abmelden") { Task { await model.signOut() } }
                Button("Beenden") { NSApplication.shared.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 24, height: 20)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Mehr")

            if let launchError {
                Text(launchError)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 200, alignment: .trailing)
            }
        }
        .onAppear(perform: refresh)
        // Der Nutzer kann den Eintrag in den Systemeinstellungen ändern, solange das Popover nur ausgeblendet ist.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { _ in refresh() }
    }

    private func refresh() {
        let live = LaunchAtLogin.live
        launchEnabled = LaunchAtLogin.isEnabled(live)
        needsApproval = LaunchAtLogin.needsApproval(live)
    }

    private func setLaunch(_ on: Bool) {
        do {
            try LaunchAtLogin.set(on, service: LaunchAtLogin.live)
            launchError = nil
        } catch {
            launchError = Self.launchErrorText(error)
        }
        refresh()   // Anzeige zeigt, was der Dienst wirklich meldet, nicht was gewünscht war
    }
}
