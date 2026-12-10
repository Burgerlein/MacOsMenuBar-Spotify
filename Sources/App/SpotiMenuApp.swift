import SwiftUI

@main
struct SpotiMenuApp: App {
    var body: some Scene {
        MenuBarExtra("SpotiMenu", systemImage: "music.note") {
            Text("Platzhalter")
        }
        .menuBarExtraStyle(.window)
    }
}
