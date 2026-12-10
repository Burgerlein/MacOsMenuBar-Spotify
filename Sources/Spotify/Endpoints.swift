import Foundation

/// Baut die `URLRequest`-Objekte für die Spotify-Web-API. Reine Funktionen,
/// ohne Token: den Bearer-Header setzt der `SpotifyClient`.
enum Endpoints {
    static let base = URL(string: "https://api.spotify.com")!

    static func playbackState() -> URLRequest {
        // Ohne additional_types=episode sind Podcasts nicht auswertbar.
        request("GET", "/v1/me/player", [URLQueryItem(name: "additional_types", value: "episode")])
    }

    static func devices() -> URLRequest { request("GET", "/v1/me/player/devices") }
    static func play() -> URLRequest { request("PUT", "/v1/me/player/play") }
    static func pause() -> URLRequest { request("PUT", "/v1/me/player/pause") }
    static func next() -> URLRequest { request("POST", "/v1/me/player/next") }
    static func previous() -> URLRequest { request("POST", "/v1/me/player/previous") }

    static func seek(toMs ms: Int) -> URLRequest {
        request("PUT", "/v1/me/player/seek", [URLQueryItem(name: "position_ms", value: String(max(0, ms)))])
    }

    static func setVolume(percent: Int) -> URLRequest {
        let clamped = min(100, max(0, percent))
        return request("PUT", "/v1/me/player/volume", [URLQueryItem(name: "volume_percent", value: String(clamped))])
    }

    static func setShuffle(_ on: Bool) -> URLRequest {
        request("PUT", "/v1/me/player/shuffle", [URLQueryItem(name: "state", value: on ? "true" : "false")])
    }

    static func setRepeat(_ mode: RepeatMode) -> URLRequest {
        request("PUT", "/v1/me/player/repeat", [URLQueryItem(name: "state", value: mode.rawValue)])
    }

    static func transfer(toDeviceID id: String) -> URLRequest {
        var r = request("PUT", "/v1/me/player")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["device_ids": [id]])
        return r
    }

    // Die Bibliotheks-Endpunkte erwarten `uris` im Query-String, nicht im Body
    // (Body liefert 400 "Missing required field: uris").
    static func save(uri: String) -> URLRequest {
        request("PUT", "/v1/me/library", [URLQueryItem(name: "uris", value: uri)])
    }

    static func unsave(uri: String) -> URLRequest {
        request("DELETE", "/v1/me/library", [URLQueryItem(name: "uris", value: uri)])
    }

    /// `/v1/me/tracks/contains` ist im Development Mode gesperrt (403);
    /// lesbar ist nur `/v1/me/library/contains`.
    static func isSaved(uri: String) -> URLRequest {
        request("GET", "/v1/me/library/contains", [URLQueryItem(name: "uris", value: uri)])
    }

    private static func request(_ method: String, _ path: String, _ query: [URLQueryItem] = []) -> URLRequest {
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        c.path = path
        if !query.isEmpty { c.queryItems = query }
        var r = URLRequest(url: c.url!)
        r.httpMethod = method
        return r
    }
}
