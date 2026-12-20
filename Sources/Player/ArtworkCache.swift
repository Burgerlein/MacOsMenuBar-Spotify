import AppKit
import Foundation

/// Haelt die zuletzt benutzten Cover im Speicher (Standard: 20) und laedt sie bei Bedarf.
/// Zwei gleichzeitige Anfragen nach demselben Bild laden es nur einmal. Fehlschlaege werden
/// nicht gemerkt, damit ein kurzer Netzausfall das Cover nicht dauerhaft verhindert.
actor ArtworkCache {
    typealias Loader = @Sendable (URL) async -> NSImage?

    private let limit: Int
    private let load: Loader
    private var images: [URL: NSImage] = [:]
    /// Aelteste zuerst; das zuletzt benutzte Bild steht am Ende.
    private var order: [URL] = []
    private var inFlight: [URL: Task<NSImage?, Never>] = [:]

    init(limit: Int = 20, load: @escaping Loader = ArtworkCache.download) {
        self.limit = max(1, limit)
        self.load = load
    }

    /// Anzahl gehaltener Bilder (fuer Tests).
    var count: Int { images.count }

    func image(for url: URL) async -> NSImage? {
        if let hit = images[url] {
            touch(url)
            return hit
        }
        if let running = inFlight[url] { return await running.value }

        let load = self.load
        let task = Task { await load(url) }
        inFlight[url] = task
        let loaded = await task.value
        inFlight[url] = nil
        if let loaded { insert(loaded, for: url) }
        return loaded
    }

    private func touch(_ url: URL) {
        order.removeAll { $0 == url }
        order.append(url)
    }

    private func insert(_ image: NSImage, for url: URL) {
        images[url] = image
        touch(url)
        while order.count > limit {
            images[order.removeFirst()] = nil
        }
    }

    @Sendable
    static func download(_ url: URL) async -> NSImage? {
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return NSImage(data: data)
    }
}
