import Testing
import Foundation
import AppKit
@testable import SpotiMenu

private let coverURL = URL(string: "https://i.scdn.co/image/klein")!
private let bigURL = URL(string: "https://i.scdn.co/image/gross")!

private let song: NowPlaying = .track(Track(
    id: "1", uri: "spotify:track:1", title: "Bohemian Rhapsody", artist: "Queen", album: "A Night at the Opera",
    durationMs: 354_000, artworkURL: bigURL, thumbnailURL: coverURL
))

private let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"

struct MenuBarLabelTests {
    // MARK: Kuerzen

    @Test func kuerztAufFuenfundzwanzigZeichen() {
        #expect(MenuBarLabel.truncate("Kurz") == "Kurz")
        #expect(MenuBarLabel.truncate(String(repeating: "a", count: 25)) == String(repeating: "a", count: 25))
        #expect(MenuBarLabel.truncate(String(repeating: "a", count: 40)).count == 25)
        #expect(MenuBarLabel.truncate(String(repeating: "a", count: 40)).hasSuffix("…"))
    }

    // Review Focus: Cluster bleiben ganz (Variante aus dem Brief).
    @Test func zerschneidetKeineGraphemClusterBriefVariante() {
        let titel = "\(family) Familienlied mit sehr langem Namen"
        let gekuerzt = MenuBarLabel.truncate(titel)
        #expect(gekuerzt.unicodeScalars.last != "\u{200D}")
        #expect(gekuerzt.count <= 25)
        #expect(titel.hasPrefix(String(gekuerzt.dropLast())))
    }

    // Beweis, dass ueber Character gezaehlt wird: 24 Familien sind 24 Zeichen, aber weit
    // ueber 100 Skalare. Wuerde nach Skalaren oder Bytes gekuerzt, bliebe das nicht unveraendert.
    @Test func zaehltZeichenNichtSkalare() {
        let vierundzwanzig = String(repeating: family, count: 24)
        #expect(vierundzwanzig.unicodeScalars.count > 100)
        #expect(MenuBarLabel.truncate(vierundzwanzig) == vierundzwanzig)
    }

    // Der Schnitt faellt mitten in eine Skalarfolge, wenn man falsch zaehlt: hier muss jede
    // verbliebene Familie vollstaendig sein.
    @Test func schneidetZwischenFamilienNieDurchEineFamilie() {
        let gekuerzt = MenuBarLabel.truncate(String(repeating: family, count: 30))
        #expect(gekuerzt.count == 25)
        #expect(gekuerzt.dropLast().allSatisfy { String($0) == family })   // 24 ganze Familien
        #expect(gekuerzt.hasSuffix("…"))
    }

    @Test func schneidetKombinierendeFolgenNichtAuf() {
        let e = "e\u{0301}"                                   // e + kombinierender Akut = 1 Zeichen
        let gekuerzt = MenuBarLabel.truncate(String(repeating: e, count: 40))
        #expect(gekuerzt.count == 25)
        #expect(gekuerzt.dropLast().allSatisfy { String($0) == e })
        #expect(gekuerzt.unicodeScalars.count == 24 * 2 + 1)   // kein verwaister Akzent
    }

    // MARK: Darstellung

    @Test func zustaendeWaehlenDieRichtigeDarstellung() {
        #expect(MenuBarLabel.presentation(for: .playing, item: song) == .artwork(coverURL, title: "Bohemian Rhapsody", dimmed: false))
        #expect(MenuBarLabel.presentation(for: .paused, item: song) == .artwork(coverURL, title: "Bohemian Rhapsody", dimmed: true))
        #expect(MenuBarLabel.presentation(for: .idle, item: nil) == .symbol(opacity: 1.0))
        #expect(MenuBarLabel.presentation(for: .noDevice, item: nil) == .symbol(opacity: 1.0))
        #expect(MenuBarLabel.presentation(for: .loggedOut, item: nil) == .symbol(opacity: 0.5))
    }

    // "Sie luegt" nicht: Die Phase entscheidet, ein veralteter Titel wird nie gezeigt.
    @Test func abgemeldetZeigtNieEinenAlttitel() {
        #expect(MenuBarLabel.presentation(for: .loggedOut, item: song) == .symbol(opacity: 0.5))
        #expect(MenuBarLabel.presentation(for: .idle, item: song) == .symbol(opacity: 1.0))
        #expect(MenuBarLabel.presentation(for: .noDevice, item: song) == .symbol(opacity: 1.0))
    }

    @Test func spielenOhneTitelZeigtDasSymbol() {
        #expect(MenuBarLabel.presentation(for: .playing, item: nil) == .symbol(opacity: 1.0))
        #expect(MenuBarLabel.presentation(for: .paused, item: nil) == .symbol(opacity: 1.0))
    }

    @Test func titelInDerDarstellungIstGekuerzt() {
        let lang: NowPlaying = .localFile(LocalFile(title: String(repeating: "x", count: 60), artist: nil, durationMs: 1))
        guard case .artwork(let url, let title, _) = MenuBarLabel.presentation(for: .playing, item: lang) else {
            Issue.record("erwartet .artwork")
            return
        }
        #expect(url == nil)
        #expect(title.count == 25)
    }

    // Breitenregel: nur der Titel bestimmt die Breite, nie Pause oder Fortschritt.
    @Test func breiteHaengtNurAmTitel() {
        let a = MenuBarLabel.presentation(for: .playing, item: song)
        let b = MenuBarLabel.presentation(for: .paused, item: song)
        #expect(a.titleForWidth == "Bohemian Rhapsody")
        #expect(a.titleForWidth == b.titleForWidth)
        #expect(MenuBarLabel.presentation(for: .idle, item: nil).titleForWidth == nil)
        #expect(MenuBarLabel.presentation(for: .loggedOut, item: nil).titleForWidth == nil)
    }

    // Die Ansicht rendert `titleForWidth`; Cover-URL und Abdunkeln duerfen sie nie beruehren.
    @Test func urlUndAbdunkelnAendernDieBreiteNicht() {
        let a = MenuBarPresentation.artwork(coverURL, title: "Lied", dimmed: false)
        let b = MenuBarPresentation.artwork(bigURL, title: "Lied", dimmed: true)
        let c = MenuBarPresentation.artwork(nil, title: "Lied", dimmed: true)
        #expect(a != b)
        #expect(a.titleForWidth == "Lied")
        #expect(a.titleForWidth == b.titleForWidth)
        #expect(a.titleForWidth == c.titleForWidth)
    }

    @Test func zweiTitelErgebenZweiBreiten() {
        let other: NowPlaying = .localFile(LocalFile(title: "Anderes", artist: nil, durationMs: 1))
        #expect(MenuBarLabel.presentation(for: .playing, item: song).titleForWidth
                != MenuBarLabel.presentation(for: .playing, item: other).titleForWidth)
    }
}

// MARK: - Bildspeicher

private final class CountingLoader: @unchecked Sendable {
    private let lock = NSLock()
    private var _urls: [URL] = []
    var urls: [URL] { lock.withLock { _urls } }
    func load(_ url: URL) async -> NSImage? {
        lock.withLock { _urls.append(url) }
        return NSImage(size: NSSize(width: 1, height: 1))
    }
}

struct ArtworkCacheTests {
    private func url(_ n: Int) -> URL { URL(string: "https://i.scdn.co/image/\(n)")! }

    @Test func ladetJedesBildNurEinmal() async {
        let loader = CountingLoader()
        let cache = ArtworkCache(limit: 20, load: { await loader.load($0) })
        _ = await cache.image(for: url(1))
        _ = await cache.image(for: url(1))
        #expect(loader.urls == [url(1)])
    }

    @Test func haeltNurDieLetztenZwanzig() async {
        let loader = CountingLoader()
        let cache = ArtworkCache(limit: 20, load: { await loader.load($0) })
        for n in 0..<21 { _ = await cache.image(for: url(n)) }     // 0 faellt heraus
        #expect(await cache.count == 20)
        _ = await cache.image(for: url(0))                         // muss neu geladen werden
        #expect(loader.urls.filter { $0 == url(0) }.count == 2)
    }

    @Test func zuletztBenutztesBleibt() async {
        let loader = CountingLoader()
        let cache = ArtworkCache(limit: 3, load: { await loader.load($0) })
        for n in 0..<3 { _ = await cache.image(for: url(n)) }
        _ = await cache.image(for: url(0))                         // 0 ist jetzt frisch
        _ = await cache.image(for: url(3))                         // verdraengt 1
        _ = await cache.image(for: url(0))
        #expect(loader.urls.filter { $0 == url(0) }.count == 1)
        _ = await cache.image(for: url(1))
        #expect(loader.urls.filter { $0 == url(1) }.count == 2)
    }

    @Test func fehlschlagWirdNichtZwischengespeichert() async {
        let calls = CountingLoader()
        let cache = ArtworkCache(limit: 20, load: { u in _ = await calls.load(u); return nil })
        #expect(await cache.image(for: url(1)) == nil)
        _ = await cache.image(for: url(1))
        #expect(calls.urls.count == 2)
    }
}
