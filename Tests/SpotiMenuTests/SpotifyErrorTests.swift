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
}
