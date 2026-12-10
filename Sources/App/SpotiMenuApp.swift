import AppKit
import SwiftUI

@main
struct SpotiMenuApp: App {
    @State private var model = AppModel.production()

    var body: some Scene {
        MenuBarExtra {
            // Platzhalter bis Aufgabe 10 (Popover-Inhalt).
            VStack(spacing: 8) {
                Text("SpotiMenu")
                Button("Beenden") { NSApplication.shared.terminate(nil) }
            }
            .padding()
            .background(PopoverWindowReader { [model] in model.attachPopoverWindow($0) })
        } label: {
            MenuBarLabelView(store: model.store, cache: model.artwork)
        }
        .menuBarExtraStyle(.window)
    }
}
