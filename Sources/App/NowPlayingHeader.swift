import AppKit
import SwiftUI

/// Cover (88 pt), Titel, Interpret, Album und das Herz (Lieblingssongs).
struct NowPlayingHeader: View {
    static let coverSize: CGFloat = 88

    let item: NowPlaying
    let cache: ArtworkCache
    /// `nil` = unbekannt: Das Herz wird dann nie gefuellt gezeigt.
    var isSaved: Bool?
    var saveFailed = false
    var onToggleSaved: () -> Void = {}

    /// Wie in der Leiste: Das Cover zaehlt nur, wenn seine URL zur aktuellen passt.
    @State private var loaded: (url: URL, image: NSImage)?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            cover
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.headline).lineLimit(2)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                if let tertiary = item.tertiary, !tertiary.isEmpty {
                    Text(tertiary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            heart
        }
    }

    private var heart: some View {
        let enabled = Self.heartEnabled(for: item)
        return Button(action: onToggleSaved) {
            Image(systemName: Self.heartSymbol(isSaved: isSaved))
                .foregroundStyle(Self.heartStyle(isSaved: isSaved, failed: saveFailed))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(Self.heartLabel(isSaved: isSaved, enabled: enabled, failed: saveFailed))
        .help(Self.heartLabel(isSaved: isSaved, enabled: enabled, failed: saveFailed))
    }

    /// Nur Songs lassen sich in Lieblingssongs legen; Episoden und lokale Dateien nicht.
    static func heartEnabled(for item: NowPlaying) -> Bool { item.saveableURI != nil }

    /// Gefuellt nur bei bekanntem "gespeichert"; unbekannt sieht aus wie nicht gespeichert.
    static func heartSymbol(isSaved: Bool?) -> String { isSaved == true ? "heart.fill" : "heart" }

    /// Unbekannt ist abgeblendet, damit es nicht wie "nicht gespeichert" aussieht.
    static func heartStyle(isSaved: Bool?, failed: Bool) -> AnyShapeStyle {
        if failed { return AnyShapeStyle(Color.orange) }
        switch isSaved {
        case true?: return AnyShapeStyle(Color.green)
        case false?: return AnyShapeStyle(.secondary)
        case nil: return AnyShapeStyle(.tertiary)
        }
    }

    static func heartLabel(isSaved: Bool?, enabled: Bool, failed: Bool = false) -> String {
        guard enabled else { return "Nur Songs lassen sich zu Lieblingssongs hinzufügen" }
        if failed { return "Speichern fehlgeschlagen, erneut versuchen" }
        switch isSaved {
        case true?: return "Aus Lieblingssongs entfernen"
        case false?: return "Zu Lieblingssongs hinzufügen"
        case nil: return "Status unbekannt, erneut laden"
        }
    }

    private var cover: some View {
        let url = item.artworkURL
        return Group {
            if let loaded, loaded.url == url {
                Image(nsImage: loaded.image).resizable().scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
                    .overlay(Image(systemName: "music.note").foregroundStyle(.secondary))
            }
        }
        .frame(width: Self.coverSize, height: Self.coverSize)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: url) {
            guard let url, let image = await cache.image(for: url) else { return }
            loaded = (url, image)
        }
    }
}
