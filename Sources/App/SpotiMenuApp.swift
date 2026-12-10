import AppKit
import SwiftUI

@main
struct SpotiMenuApp: App {
    @State private var model = AppModel.production()

    var body: some Scene {
        MenuBarExtra {
            PopoverView(model: model)
        } label: {
            MenuBarLabelView(store: model.store, cache: model.artwork)
        }
        .menuBarExtraStyle(.window)
    }
}
