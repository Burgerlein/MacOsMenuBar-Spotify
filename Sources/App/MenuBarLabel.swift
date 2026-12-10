import AppKit
import SwiftUI

/// Was die Leiste zeigt. Rein, damit die Regeln ohne Oberflaeche pruefbar sind.
enum MenuBarPresentation: Equatable {
    case artwork(URL?, title: String, dimmed: Bool)
    case symbol(opacity: Double)

    /// Nur der Titel bestimmt die Breite der Leiste; Pause, Fortschritt und Abfragen nie.
    /// Beim Symbol gibt es keinen Titel (schmal).
    var titleForWidth: String? {
        switch self {
        case .artwork(_, let title, _): title
        case .symbol: nil
        }
    }
}

/// Reine Regeln der Leistenanzeige (Namensraum, bewusst ohne `View`-Konformitaet,
/// damit nichts davon an den Hauptakteur gebunden wird).
enum MenuBarLabel {
    static let titleLimit = 25
    static let coverSize: CGFloat = 16
    static let coverCornerRadius: CGFloat = 3
    static let pausedCoverOpacity: Double = 0.55
    static let loggedOutSymbolOpacity: Double = 0.5

    /// Kuerzt auf `limit` Zeichen inklusive `…`. Zaehlt und schneidet ueber `Character`
    /// (Graphem-Cluster), nie ueber Skalare oder Bytes: Emoji-Familien und kombinierende
    /// Folgen bleiben ganz.
    static func truncate(_ title: String, limit: Int = titleLimit) -> String {
        guard limit > 0 else { return "" }
        guard title.count > limit else { return title }
        return String(title.prefix(limit - 1)) + "…"
    }

    /// Die Phase entscheidet; ein Titel wird nur gezeigt, wenn der Store wirklich spielt
    /// oder pausiert ("Sie luegt" nicht: kein Alttitel bei Abmeldung oder ohne Geraet).
    static func presentation(for phase: PlayerPhase, item: NowPlaying?) -> MenuBarPresentation {
        switch phase {
        case .playing, .paused:
            guard let item else { return .symbol(opacity: 1) }
            return .artwork(item.thumbnailURL, title: truncate(item.title), dimmed: phase == .paused)
        case .idle, .noDevice:
            return .symbol(opacity: 1)
        case .loggedOut:
            return .symbol(opacity: loggedOutSymbolOpacity)
        }
    }
}

/// Die Ansicht in der Leiste. Liest nur `phase` und das aktuelle Stueck; der Fortschritt
/// wird hier absichtlich nicht gelesen, damit die Leiste davon nie neu gezeichnet wird.
struct MenuBarLabelView: View {
    let store: PlayerStore
    let cache: ArtworkCache

    @State private var cover: NSImage?

    var body: some View {
        let presentation = MenuBarLabel.presentation(for: store.phase, item: store.state?.item)
        switch presentation {
        case .artwork(let url, let title, let dimmed):
            HStack(spacing: 4) {
                Image(nsImage: Self.coverImage(cover, dimmed: dimmed))
                Text(title).lineLimit(1).fixedSize()
            }
            .task(id: url) {
                cover = nil
                guard let url else { return }
                cover = await cache.image(for: url)
            }
        case .symbol(let opacity):
            Image(nsImage: Self.symbolImage(opacity: opacity))
        }
    }

    /// Vorgerendert statt per Modifier: Menueleisten-Beschriftungen uebernehmen Zuschnitt und
    /// Deckkraft von SwiftUI-Modifiern nicht zuverlaessig. Ohne Bild bleibt die Flaeche leer,
    /// aber gleich gross, damit die Leiste nicht springt.
    private static func coverImage(_ source: NSImage?, dimmed: Bool) -> NSImage {
        let size = NSSize(width: MenuBarLabel.coverSize, height: MenuBarLabel.coverSize)
        let fraction = dimmed ? MenuBarLabel.pausedCoverOpacity : 1
        let image = NSImage(size: size, flipped: false) { rect in
            guard let source else { return true }
            NSBezierPath(roundedRect: rect, xRadius: MenuBarLabel.coverCornerRadius, yRadius: MenuBarLabel.coverCornerRadius).addClip()
            source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: fraction)
            return true
        }
        image.isTemplate = false
        return image
    }

    /// Einfarbiges Symbol (Vorlagenbild: folgt dem Erscheinungsbild der Leiste).
    private static func symbolImage(opacity: Double) -> NSImage {
        let symbol = NSImage(systemSymbolName: "music.note", accessibilityDescription: "SpotiMenu")
            ?? NSImage(size: NSSize(width: MenuBarLabel.coverSize, height: MenuBarLabel.coverSize))
        let image = NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: opacity)
            return true
        }
        image.isTemplate = true
        return image
    }
}
