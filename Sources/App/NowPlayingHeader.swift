import AppKit
import SwiftUI

/// Cover (88 pt), Titel, Interpret, Album und der Platzhalter fuer das Herz (Aufgabe 13).
struct NowPlayingHeader: View {
    static let coverSize: CGFloat = 88

    let item: NowPlaying
    let cache: ArtworkCache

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
            // Aufgabe 13 macht daraus das Herz; bis dahin sichtbar, aber nicht bedienbar.
            Image(systemName: "heart")
                .foregroundStyle(.tertiary)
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
