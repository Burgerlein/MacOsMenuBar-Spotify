import Foundation

// MARK: - Öffentliches Modell

struct Track: Equatable {
    let id: String
    let uri: String
    let title: String
    let artist: String
    let album: String
    let durationMs: Int
    let artworkURL: URL?
    /// Kleinste von Spotify angebotene Größe (für die Menüleiste).
    var thumbnailURL: URL? = nil
}

struct Episode: Equatable {
    let id: String
    let uri: String
    let title: String
    let showName: String
    let durationMs: Int
    let artworkURL: URL?
    /// Kleinste von Spotify angebotene Größe (für die Menüleiste).
    var thumbnailURL: URL? = nil
}

struct LocalFile: Equatable {
    let title: String
    let artist: String?
    let durationMs: Int
}

enum NowPlaying: Equatable {
    case track(Track)
    case episode(Episode)
    case localFile(LocalFile)

    var title: String {
        switch self {
        case .track(let t): t.title
        case .episode(let e): e.title
        case .localFile(let f): f.title
        }
    }

    /// Zeile 2: Interpret bzw. Show.
    var subtitle: String {
        switch self {
        case .track(let t): t.artist
        case .episode(let e): e.showName
        case .localFile(let f): f.artist ?? ""
        }
    }

    /// Zeile 3: Album; bei Episoden und lokalen Dateien leer.
    var tertiary: String? {
        switch self {
        case .track(let t): t.album
        case .episode, .localFile: nil
        }
    }

    var artworkURL: URL? {
        switch self {
        case .track(let t): t.artworkURL
        case .episode(let e): e.artworkURL
        case .localFile: nil
        }
    }

    /// Kleinstes Cover; fällt auf `artworkURL` zurück, falls keine Größenangaben da waren.
    var thumbnailURL: URL? {
        switch self {
        case .track(let t): t.thumbnailURL ?? t.artworkURL
        case .episode(let e): e.thumbnailURL ?? e.artworkURL
        case .localFile: nil
        }
    }

    /// Nur echte Spotify-Songs lassen sich in „Lieblingssongs“ speichern.
    var saveableURI: String? {
        switch self {
        case .track(let t): t.uri
        case .episode, .localFile: nil
        }
    }
}

struct Device: Identifiable, Equatable, Decodable {
    /// Spotify liefert für eingeschränkte Geräte `id: null`. Ein Gerät ohne
    /// `spotifyID` ist kein gültiges Ziel für einen Wiedergabe-Transfer
    /// (muss eine spätere Aufgabe berücksichtigen).
    let spotifyID: String?
    let name: String
    let type: String
    let isActive: Bool
    let supportsVolume: Bool
    let volumePercent: Int?

    /// Stabiler Schlüssel für SwiftUI-Listen; fällt ohne Spotify-ID auf den Namen zurück.
    var id: String { spotifyID ?? name }

    private enum CodingKeys: String, CodingKey {
        case name, type
        case spotifyID = "id"
        case isActive = "is_active"
        case supportsVolume = "supports_volume"
        case volumePercent = "volume_percent"
    }
}

enum RepeatMode: String, Equatable {
    case off, context, track
}

struct PlaybackState: Equatable {
    let item: NowPlaying?
    let isPlaying: Bool
    let progressMs: Int
    let device: Device?
    let shuffle: Bool
    let repeatMode: RepeatMode
}

// MARK: - Dekodierung

extension PlaybackState {
    /// Dekodiert die Antwort von `GET /v1/me/player`.
    init(json: Data) throws {
        let dto = try JSONDecoder().decode(PlaybackDTO.self, from: json)
        self.init(
            item: dto.item?.nowPlaying,
            isPlaying: dto.isPlaying,
            progressMs: dto.progressMs ?? 0,
            device: dto.device,
            shuffle: dto.shuffleState ?? false,
            repeatMode: dto.repeatState.flatMap(RepeatMode.init(rawValue:)) ?? .off
        )
    }
}

private struct PlaybackDTO: Decodable {
    let device: Device?
    let isPlaying: Bool
    let progressMs: Int?
    let shuffleState: Bool?
    let repeatState: String?
    let item: ItemDTO?

    private enum CodingKeys: String, CodingKey {
        case device, item
        case isPlaying = "is_playing"
        case progressMs = "progress_ms"
        case shuffleState = "shuffle_state"
        case repeatState = "repeat_state"
    }
}

/// Track und Episode haben unterschiedliche Formen (Episode: `images` direkt am
/// Item, `show` statt `album`/`artists`). Darum sind alle Felder optional und die
/// Weiche läuft über `type` / `is_local`.
private struct ItemDTO: Decodable {
    struct Image: Decodable {
        let url: String
        let width: Int?
    }
    struct Artist: Decodable { let name: String }
    struct Album: Decodable {
        let name: String?
        let images: [Image]?
    }
    struct Show: Decodable { let name: String }

    let type: String?
    let id: String?
    let uri: String?
    let name: String
    let durationMs: Int
    let isLocal: Bool?
    let artists: [Artist]?
    let album: Album?
    let images: [Image]?
    let show: Show?

    private enum CodingKeys: String, CodingKey {
        case type, id, uri, name, artists, album, images, show
        case durationMs = "duration_ms"
        case isLocal = "is_local"
    }

    /// Nach Breite, nicht nach Reihenfolge; Bilder ohne Breite zählen als größer als alle mit.
    private static func smallest(_ images: [Image]?) -> URL? {
        images?.min { ($0.width ?? .max) < ($1.width ?? .max) }.flatMap { URL(string: $0.url) }
    }

    var nowPlaying: NowPlaying? {
        if isLocal == true {
            return .localFile(LocalFile(
                title: name,
                artist: artists.map { $0.map(\.name).joined(separator: ", ") },
                durationMs: durationMs
            ))
        }
        guard let id, let uri else { return nil }
        switch type {
        case "track":
            return .track(Track(
                id: id,
                uri: uri,
                title: name,
                artist: (artists ?? []).map(\.name).joined(separator: ", "),
                album: album?.name ?? "",
                durationMs: durationMs,
                artworkURL: album?.images?.first.flatMap { URL(string: $0.url) },
                thumbnailURL: Self.smallest(album?.images)
            ))
        case "episode":
            return .episode(Episode(
                id: id,
                uri: uri,
                title: name,
                showName: show?.name ?? "",
                durationMs: durationMs,
                artworkURL: images?.first.flatMap { URL(string: $0.url) },
                thumbnailURL: Self.smallest(images)
            ))
        default:
            return nil
        }
    }
}
