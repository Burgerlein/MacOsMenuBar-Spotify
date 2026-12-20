import Foundation

/// Fehlerabbildung der Spotify-Web-API: HTTP-Antwort -> App-Zustand.
enum SpotifyError: Error, Equatable {
    case nothingPlaying
    case notAuthenticated
    case premiumRequired
    case noActiveDevice
    case rateLimited(retryAfter: TimeInterval)
    case transport(String)

    /// Sekunden, falls `Retry-After` fehlt oder unlesbar ist.
    static let defaultRetryAfter: TimeInterval = 1

    /// Obergrenze, damit ein absurder Header die Abfrage nicht dauerhaft stilllegt.
    static let maxRetryAfter: TimeInterval = 300

    /// Untergrenze, damit `Retry-After: 0` keine Sofort-Wiederholung bei 429 erlaubt.
    static let minRetryAfter: TimeInterval = 1

    /// `nil` bedeutet Erfolg (2xx außer 204).
    static func map(status: Int, headers: [String: String]) -> SpotifyError? {
        switch status {
        case 204: return .nothingPlaying
        case 200..<300: return nil
        case 401: return .notAuthenticated
        case 403: return .premiumRequired
        case 404: return .noActiveDevice
        case 429: return .rateLimited(retryAfter: retryAfter(in: headers))
        default: return .transport("HTTP \(status)")
        }
    }

    private static func retryAfter(in headers: [String: String]) -> TimeInterval {
        let value = headers.first { $0.key.lowercased() == "retry-after" }?.value
        guard let value, let seconds = TimeInterval(value.trimmingCharacters(in: .whitespaces)), seconds.isFinite, seconds >= 0 else {
            return defaultRetryAfter
        }
        return min(max(seconds, minRetryAfter), maxRetryAfter)
    }
}

/// Zustand, auf dem die UI umschaltet.
enum PlayerPhase: Equatable {
    case idle, playing, paused, noDevice, loggedOut

    /// Leitet die Phase aus dem Wiedergabezustand ab. `.loggedOut` ist hier
    /// nicht ableitbar: Es wird von der Auth-Schicht gesetzt (z. B. bei
    /// `SpotifyError.notAuthenticated`), nie aus einer Player-Antwort.
    init(from state: PlaybackState) {
        if state.device == nil {
            self = .noDevice
        } else if state.item == nil {
            // Auch Werbung (is_playing=true, item=null): "nichts aktiv".
            self = .idle
        } else {
            self = state.isPlaying ? .playing : .paused
        }
    }
}
