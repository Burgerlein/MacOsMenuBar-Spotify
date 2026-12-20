import Foundation
import Testing
@testable import SpotiMenu

@Suite struct SpotifyErrorTests {
    @Test func bildetStatuscodesAb() {
        #expect(SpotifyError.map(status: 200, headers: [:]) == nil)
        #expect(SpotifyError.map(status: 204, headers: [:]) == .nothingPlaying)
        #expect(SpotifyError.map(status: 401, headers: [:]) == .notAuthenticated)
        #expect(SpotifyError.map(status: 403, headers: [:]) == .premiumRequired)
        #expect(SpotifyError.map(status: 404, headers: [:]) == .noActiveDevice)
        #expect(SpotifyError.map(status: 429, headers: ["Retry-After": "7"]) == .rateLimited(retryAfter: 7))
    }

    @Test func retryAfterIstGrossKleinUnempfindlichMitFallback() {
        #expect(SpotifyError.map(status: 429, headers: ["retry-after": "3"]) == .rateLimited(retryAfter: 3))
        #expect(SpotifyError.map(status: 429, headers: [:]) == .rateLimited(retryAfter: 1))
        #expect(SpotifyError.map(status: 429, headers: ["Retry-After": "abc"]) == .rateLimited(retryAfter: 1))
    }

    @Test func uebrigeFehlerSindTransportfehler() {
        #expect(SpotifyError.map(status: 500, headers: [:]) == .transport("HTTP 500"))
        #expect(SpotifyError.map(status: 400, headers: [:]) == .transport("HTTP 400"))
    }

    // Review Focus 1: Werbung liefert is_playing=true, item=null.
    @Test func spielendOhneItemGiltAlsNichtsAktiv() throws {
        let s = try PlaybackState(json: fixture("playing-no-item.json"))
        #expect(s.item == nil)
        #expect(PlayerPhase(from: s) == .idle)
    }

    @Test func zustandsweicheFuerFixtures() throws {
        #expect(PlayerPhase(from: try PlaybackState(json: fixture("playing-track.json"))) == .playing)
        #expect(PlayerPhase(from: try PlaybackState(json: fixture("paused.json"))) == .paused)
        #expect(PlayerPhase(from: try PlaybackState(json: fixture("no-device.json"))) == .noDevice)
    }

    @Test func retryAfterIstBegrenzt() {
        #expect(SpotifyError.map(status: 429, headers: ["Retry-After": "inf"]) == .rateLimited(retryAfter: 1))
        #expect(SpotifyError.map(status: 429, headers: ["Retry-After": "nan"]) == .rateLimited(retryAfter: 1))
        #expect(SpotifyError.map(status: 429, headers: ["Retry-After": "-5"]) == .rateLimited(retryAfter: 1))
        #expect(SpotifyError.map(status: 429, headers: ["Retry-After": "999999"]) == .rateLimited(retryAfter: SpotifyError.maxRetryAfter))
        #expect(SpotifyError.maxRetryAfter == 300)
    }

    @Test func retryAfterNullHatEineUntergrenze() {
        #expect(SpotifyError.map(status: 429, headers: ["Retry-After": "0"]) == .rateLimited(retryAfter: SpotifyError.minRetryAfter))
        #expect(SpotifyError.map(status: 429, headers: ["Retry-After": "0.2"]) == .rateLimited(retryAfter: SpotifyError.minRetryAfter))
    }

    @Test func alle2xxAusser204SindErfolg() {
        #expect(SpotifyError.map(status: 201, headers: [:]) == nil)
        #expect(SpotifyError.map(status: 299, headers: [:]) == nil)
    }

    @Test func loggedOutIstAusPlaybackStateNieAbleitbar() throws {
        let names = ["playing-track", "playing-episode", "playing-no-item", "paused", "no-device", "local-file"]
        for name in names {
            let s = try PlaybackState(json: fixture("\(name).json"))
            #expect(PlayerPhase(from: s) != .loggedOut, "\(name)")
        }
    }

    @Test func keinGeraetHatVorrangVorKeinItem() {
        let s = PlaybackState(item: nil, isPlaying: false, progressMs: 0, device: nil, shuffle: false, repeatMode: .off)
        #expect(PlayerPhase(from: s) == .noDevice)
    }

    @Test func episodeUndLokaleDateiSpielen() throws {
        #expect(PlayerPhase(from: try PlaybackState(json: fixture("playing-episode.json"))) == .playing)
        #expect(PlayerPhase(from: try PlaybackState(json: fixture("local-file.json"))) == .playing)
    }
}
