import Testing
import Foundation
@testable import SpotiMenu

final class FakeTransport: HTTPTransport, @unchecked Sendable {
    enum Reply {
        case ok(Data)
        case status(Int, headers: [String: String] = [:])
        case failure(Error)
    }
    private let lock = NSLock()
    private var replies: [Reply]
    private var sent: [URLRequest] = []

    init(responding replies: Reply...) { self.replies = replies }

    var lastRequest: URLRequest? { lock.withLock { sent.last } }
    var requestCount: Int { lock.withLock { sent.count } }

    func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let reply: Reply = lock.withLock {
            sent.append(r)
            return replies.count > 1 ? replies.removeFirst() : replies[0]
        }
        func make(_ code: Int, _ h: [String: String]) -> HTTPURLResponse {
            HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: nil, headerFields: h)!
        }
        switch reply {
        case .ok(let d): return (d, make(200, [:]))
        case .status(let c, let h): return (Data(), make(c, h))
        case .failure(let e): throw e
        }
    }
}

final class StubAuth: AccessTokenProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var refreshes = 0
    var failRefresh = false
    var forcedRefreshes: Int { lock.withLock { refreshes } }
    func validAccessToken() async throws -> String {
        lock.withLock { refreshes > 0 ? "token-neu" : "token-alt" }
    }
    func forceRefresh() async throws {
        if failRefresh { throw SpotifyError.notAuthenticated }
        lock.withLock { refreshes += 1 }
    }
}

struct SpotifyClientTests {
    private func client(_ t: FakeTransport, _ a: StubAuth = StubAuth()) -> SpotifyClient {
        SpotifyClient(auth: a, transport: t)
    }
    private func body(_ t: FakeTransport) -> [String: Any]? {
        t.lastRequest?.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    @Test func zustandsabrufSendetAdditionalTypes() async throws {
        let t = FakeTransport(responding: .ok(fixture("playing-track.json")))
        let s = try await client(t).playbackState()
        #expect(t.lastRequest!.url!.path == "/v1/me/player")
        #expect(t.lastRequest!.httpMethod == "GET")
        #expect(t.lastRequest!.url!.query!.contains("additional_types=episode"))
        #expect(s.isPlaying)
    }

    @Test func tokenWirdAlsBearerAngehaengt() async throws {
        let t = FakeTransport(responding: .ok(fixture("playing-track.json")))
        _ = try await client(t).playbackState()
        #expect(t.lastRequest!.value(forHTTPHeaderField: "Authorization") == "Bearer token-alt")
    }

    @Test func wiederholtEinmalNach401() async throws {
        let t = FakeTransport(responding: .status(401), .ok(fixture("playing-track.json")))
        let a = StubAuth()
        _ = try await client(t, a).playbackState()
        #expect(t.requestCount == 2)
        #expect(a.forcedRefreshes == 1)
        #expect(t.lastRequest!.value(forHTTPHeaderField: "Authorization") == "Bearer token-neu")
    }

    @Test func wiederholtNichtZweimal() async throws {
        let t = FakeTransport(responding: .status(401))
        let a = StubAuth()
        await #expect(throws: SpotifyError.notAuthenticated) { try await client(t, a).playbackState() }
        #expect(t.requestCount == 2)
        #expect(a.forcedRefreshes == 1)
    }

    @Test func fehlgeschlageneErneuerungWirdWeitergereicht() async throws {
        let t = FakeTransport(responding: .status(401))
        let a = StubAuth()
        a.failRefresh = true
        await #expect(throws: SpotifyError.notAuthenticated) { try await client(t, a).pause() }
        #expect(t.requestCount == 1)
    }

    @Test func geraetewechselSendetDeviceIDs() async throws {
        let t = FakeTransport(responding: .status(204))
        try await client(t).transfer(toDeviceID: "dev1")
        #expect(t.lastRequest!.httpMethod == "PUT")
        #expect(t.lastRequest!.url!.path == "/v1/me/player")
        #expect(body(t)?["device_ids"] as? [String] == ["dev1"])
        #expect(t.lastRequest!.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test(arguments: [(140, "100"), (-5, "0"), (42, "42")])
    func lautstaerkeWirdBegrenzt(input: Int, expected: String) async throws {
        let t = FakeTransport(responding: .status(204))
        try await client(t).setVolume(percent: input)
        #expect(t.lastRequest!.httpMethod == "PUT")
        #expect(t.lastRequest!.url!.path == "/v1/me/player/volume")
        #expect(t.lastRequest!.url!.query == "volume_percent=\(expected)")
    }

    @Test func steuerbefehleNutzenRichtigeMethodeUndPfad() async throws {
        let cases: [(String, String, @Sendable (SpotifyClient) async throws -> Void)] = [
            ("PUT", "/v1/me/player/play", { try await $0.play() }),
            ("PUT", "/v1/me/player/pause", { try await $0.pause() }),
            ("POST", "/v1/me/player/next", { try await $0.next() }),
            ("POST", "/v1/me/player/previous", { try await $0.previous() }),
        ]
        for (method, path, call) in cases {
            let t = FakeTransport(responding: .status(204))
            try await call(client(t))
            #expect(t.lastRequest!.httpMethod == method)
            #expect(t.lastRequest!.url!.path == path)
        }
    }

    @Test func seekShuffleRepeatSendenQueryParameter() async throws {
        var t = FakeTransport(responding: .status(204))
        try await client(t).seek(toMs: 12345)
        #expect(t.lastRequest!.url!.path == "/v1/me/player/seek")
        #expect(t.lastRequest!.url!.query == "position_ms=12345")

        t = FakeTransport(responding: .status(204))
        try await client(t).setShuffle(true)
        #expect(t.lastRequest!.url!.path == "/v1/me/player/shuffle")
        #expect(t.lastRequest!.url!.query == "state=true")

        t = FakeTransport(responding: .status(204))
        try await client(t).setRepeat(.context)
        #expect(t.lastRequest!.url!.path == "/v1/me/player/repeat")
        #expect(t.lastRequest!.url!.query == "state=context")
    }

    @Test func negativeSeekPositionWirdAufNullGesetzt() async throws {
        let t = FakeTransport(responding: .status(204))
        try await client(t).seek(toMs: -10)
        #expect(t.lastRequest!.url!.query == "position_ms=0")
    }

    @Test func speichernUndEntfernenNutzenQueryString() async throws {
        let uri = "spotify:track:abc123"
        var t = FakeTransport(responding: .status(200))
        try await client(t).save(uri: uri)
        #expect(t.lastRequest!.httpMethod == "PUT")
        #expect(t.lastRequest!.url!.path == "/v1/me/library")
        #expect(t.lastRequest!.url!.query == "uris=spotify:track:abc123"
                || t.lastRequest!.url!.query == "uris=spotify%3Atrack%3Aabc123")
        #expect(t.lastRequest!.httpBody == nil)

        t = FakeTransport(responding: .status(200))
        try await client(t).unsave(uri: uri)
        #expect(t.lastRequest!.httpMethod == "DELETE")
        #expect(t.lastRequest!.url!.path == "/v1/me/library")
        #expect(t.lastRequest!.httpBody == nil)
    }

    @Test func gespeichertAbfrageNutztLibraryContains() async throws {
        let t = FakeTransport(responding: .ok(Data("[true]".utf8)))
        let saved = try await client(t).isSaved(uri: "spotify:track:abc123")
        #expect(saved)
        #expect(t.lastRequest!.httpMethod == "GET")
        #expect(t.lastRequest!.url!.path == "/v1/me/library/contains")
        #expect(t.lastRequest!.url!.query!.contains("uris="))
    }

    @Test func geraeteListeWirdDekodiert() async throws {
        let t = FakeTransport(responding: .ok(fixture("devices.json")))
        let d = try await client(t).devices()
        #expect(t.lastRequest!.url!.path == "/v1/me/player/devices")
        #expect(!d.isEmpty)
    }

    @Test func fehlerstatusWerdenAbgebildet() async throws {
        let t403 = FakeTransport(responding: .status(403))
        await #expect(throws: SpotifyError.premiumRequired) { try await client(t403).pause() }
        let t404 = FakeTransport(responding: .status(404))
        await #expect(throws: SpotifyError.noActiveDevice) { try await client(t404).next() }
        let t429 = FakeTransport(responding: .status(429, headers: ["Retry-After": "7"]))
        await #expect(throws: SpotifyError.rateLimited(retryAfter: 7)) { try await client(t429).play() }
    }

    @Test func status204BeimZustandsabrufIstNichtsSpielt() async throws {
        let t = FakeTransport(responding: .status(204))
        await #expect(throws: SpotifyError.nothingPlaying) { try await client(t).playbackState() }
    }

    @Test func transportfehlerWirdAbgebildet() async throws {
        let t = FakeTransport(responding: .failure(URLError(.notConnectedToInternet)))
        await #expect(throws: SpotifyError.transport(URLError(.notConnectedToInternet).localizedDescription)) {
            try await client(t).playbackState()
        }
    }
}
