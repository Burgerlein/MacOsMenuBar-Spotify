import CryptoKit
import Foundation
import Network
import Testing
@testable import SpotiMenu

// MARK: - Testdoubles

/// Speicher im Arbeitsspeicher. `loadError` erlaubt es, einen Keychain-Fehler
/// nachzustellen, der ausdruecklich nicht als "abgemeldet" gelten darf.
final class InMemoryStore: TokenStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?
    private let loadError: TokenStoreError?

    init(refreshToken: String? = nil, loadError: TokenStoreError? = nil) {
        self.token = refreshToken
        self.loadError = loadError
    }

    func save(refreshToken: String) throws {
        lock.withLock { token = refreshToken }
    }

    func loadRefreshToken() throws -> String? {
        if let loadError { throw loadError }
        return lock.withLock { token }
    }

    func clear() throws {
        lock.withLock { token = nil }
    }
}

/// Token-Endpunkt ohne Netz. Zaehlt Aufrufe und liefert ein festgelegtes Ergebnis.
final class FakeTokenEndpoint: TokenEndpoint, @unchecked Sendable {
    private let lock = NSLock()
    private var _refreshCalls = 0
    private var _exchangeCalls = 0
    private let result: Result<TokenSet, TokenEndpointError>
    private let delay: Duration

    var refreshCalls: Int { lock.withLock { _refreshCalls } }
    var exchangeCalls: Int { lock.withLock { _exchangeCalls } }

    init(
        result: Result<TokenSet, TokenEndpointError> = .success(
            TokenSet(accessToken: "neu", refreshToken: "r2", expiresAt: Date().addingTimeInterval(3600))
        ),
        delay: Duration = .zero
    ) {
        self.result = result
        self.delay = delay
    }

    func exchange(code: String, verifier: String) async throws -> TokenSet {
        lock.withLock { _exchangeCalls += 1 }
        return try result.get()
    }

    func refresh(refreshToken: String) async throws -> TokenSet {
        lock.withLock { _refreshCalls += 1 }
        if delay != .zero { try? await Task.sleep(for: delay) }
        return try result.get()
    }
}

private func gueltigesToken(in sekunden: TimeInterval, refreshToken: String? = "r") -> TokenSet {
    TokenSet(accessToken: "alt", refreshToken: refreshToken, expiresAt: Date().addingTimeInterval(sekunden))
}

// MARK: - PKCE

struct PKCETests {
    @Test func challengeIstBase64URLOhnePaddingVomSHA256DesVerifiers() {
        let p = PKCEPair.generate()
        let erwartet = Data(SHA256.hash(data: Data(p.verifier.utf8)))
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        #expect(p.challenge == erwartet)
        #expect(p.verifier.count >= 43 && p.verifier.count <= 128)
    }

    @Test func verifierEnthaeltNurErlaubteZeichen() {
        let erlaubt = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let p = PKCEPair.generate()
        #expect(p.verifier.unicodeScalars.allSatisfy { erlaubt.contains($0) })
    }

    @Test func jederAufrufLiefertEinenNeuenVerifier() {
        #expect(PKCEPair.generate().verifier != PKCEPair.generate().verifier)
    }
}

// MARK: - Autorisierungs-URL

struct AuthorizationURLTests {
    @Test func authURLTraegtAlleScopesUndS256() {
        let url = AuthService.authorizationURL(
            clientID: "abc", redirectURI: AuthService.redirectURI, challenge: "ch", state: "st")
        #expect(AuthService.redirectURI == "http://127.0.0.1:38402/callback")
        #expect(AuthService.callbackPort == 38402)
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(q.first { $0.name == "code_challenge_method" }?.value == "S256")
        #expect(q.first { $0.name == "scope" }?.value ==
                "user-read-playback-state user-modify-playback-state user-read-currently-playing user-library-read user-library-modify")
    }

    @Test func authURLZeigtAufDenAutorisierungsendpunktMitAllenPflichtfeldern() {
        let url = AuthService.authorizationURL(
            clientID: "abc", redirectURI: AuthService.redirectURI, challenge: "ch", state: "st")
        #expect(url.host == "accounts.spotify.com")
        #expect(url.path == "/authorize")
        let q = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!
            .queryItems!.map { ($0.name, $0.value ?? "") })
        #expect(q["client_id"] == "abc")
        #expect(q["response_type"] == "code")
        #expect(q["redirect_uri"] == "http://127.0.0.1:38402/callback")
        #expect(q["code_challenge"] == "ch")
        #expect(q["state"] == "st")
    }
}

// MARK: - Token-Lebenszyklus

struct TokenLifecycleTests {
    @Test func erneuertVorausschauendUnterEinerMinute() async throws {
        let fake = FakeTokenEndpoint()
        let a = AuthService(store: InMemoryStore(refreshToken: "r"), endpoint: fake,
                            current: gueltigesToken(in: 59))
        #expect(try await a.validAccessToken() == "neu")
        #expect(fake.refreshCalls == 1)
    }

    @Test func gibtBestehendesTokenZurueckWennNochLangeGueltig() async throws {
        let fake = FakeTokenEndpoint()
        let a = AuthService(store: InMemoryStore(refreshToken: "r"), endpoint: fake,
                            current: gueltigesToken(in: 600))
        #expect(try await a.validAccessToken() == "alt")
        #expect(fake.refreshCalls == 0)
    }

    @Test func forceRefreshErneuertAuchBeiGueltigemToken() async throws {
        let fake = FakeTokenEndpoint()
        let a = AuthService(store: InMemoryStore(refreshToken: "r"), endpoint: fake,
                            current: gueltigesToken(in: 600))
        try await a.forceRefresh()
        #expect(fake.refreshCalls == 1)
        #expect(try await a.validAccessToken() == "neu")
    }

    @Test func rotiertesRefreshTokenWirdGespeichert() async throws {
        let store = InMemoryStore(refreshToken: "r")
        let a = AuthService(store: store, endpoint: FakeTokenEndpoint(), current: gueltigesToken(in: 0))
        _ = try await a.validAccessToken()
        #expect(try store.loadRefreshToken() == "r2")
    }

    @Test func antwortOhneNeuesRefreshTokenBehaeltDasAlte() async throws {
        let store = InMemoryStore(refreshToken: "r")
        let fake = FakeTokenEndpoint(result: .success(
            TokenSet(accessToken: "neu", refreshToken: nil, expiresAt: Date().addingTimeInterval(3600))))
        let a = AuthService(store: store, endpoint: fake, current: gueltigesToken(in: 0))
        _ = try await a.validAccessToken()
        #expect(try store.loadRefreshToken() == "r")
        // Das alte Refresh-Token muss auch fuer die naechste Erneuerung verfuegbar bleiben.
        try await a.forceRefresh()
        #expect(fake.refreshCalls == 2)
    }

    @Test func ohneRefreshTokenIstManAbgemeldet() async throws {
        let fake = FakeTokenEndpoint()
        let a = AuthService(store: InMemoryStore(refreshToken: nil), endpoint: fake)
        await #expect(throws: SpotifyError.notAuthenticated) { try await a.validAccessToken() }
        #expect(fake.refreshCalls == 0)
    }

    @Test func fehlgeschlageneErneuerungVerwirftToken() async throws {
        let store = InMemoryStore(refreshToken: "r")
        let fake = FakeTokenEndpoint(result: .failure(.rejected("invalid_grant")))
        let a = AuthService(store: store, endpoint: fake, current: gueltigesToken(in: 0))
        await #expect(throws: SpotifyError.notAuthenticated) { try await a.validAccessToken() }
        #expect(try store.loadRefreshToken() == nil)
    }

    /// Ein Netzfehler darf das Refresh-Token nicht loeschen — sonst erzwingt
    /// jede Funkloch-Sekunde eine neue Anmeldung.
    @Test func netzfehlerBehaeltRefreshToken() async throws {
        let store = InMemoryStore(refreshToken: "r")
        let fake = FakeTokenEndpoint(result: .failure(.transport("offline")))
        let a = AuthService(store: store, endpoint: fake, current: gueltigesToken(in: 0))
        await #expect(throws: SpotifyError.transport("offline")) { try await a.validAccessToken() }
        #expect(try store.loadRefreshToken() == "r")
    }

    /// Ein Keychain-Fehler ist kein "abgemeldet": er muss als Fehler sichtbar werden.
    @Test func keychainFehlerWirdNichtAlsAbgemeldetGedeutet() async throws {
        let store = InMemoryStore(loadError: .keychain(errSecAuthFailed))
        let fake = FakeTokenEndpoint()
        let a = AuthService(store: store, endpoint: fake)
        await #expect(throws: TokenStoreError.keychain(errSecAuthFailed)) {
            try await a.validAccessToken()
        }
        #expect(fake.refreshCalls == 0)
    }

    @Test func parallelAnfragenErneuernNurEinmal() async throws {
        let fake = FakeTokenEndpoint(delay: .milliseconds(80))
        let a = AuthService(store: InMemoryStore(refreshToken: "r"), endpoint: fake,
                            current: gueltigesToken(in: 0))
        async let eins = a.validAccessToken()
        async let zwei = a.validAccessToken()
        let (x, y) = try await (eins, zwei)
        #expect(x == "neu" && y == "neu")
        #expect(fake.refreshCalls == 1)
    }

    @Test func logoutLeertSpeicherUndToken() async throws {
        let store = InMemoryStore(refreshToken: "r")
        let fake = FakeTokenEndpoint()
        let a = AuthService(store: store, endpoint: fake, current: gueltigesToken(in: 600))
        try await a.logout()
        #expect(try store.loadRefreshToken() == nil)
        await #expect(throws: SpotifyError.notAuthenticated) { try await a.validAccessToken() }
    }
}

// MARK: - Rueckruf

struct CallbackTests {
    @Test func liestCodeUndStateAusDerAnfragezeile() {
        let items = CallbackRequest.queryItems(requestLine: "GET /callback?code=abc&state=xyz HTTP/1.1")
        #expect(items?["code"] == "abc")
        #expect(items?["state"] == "xyz")
    }

    @Test func dekodiertProzentkodierteWerte() {
        let items = CallbackRequest.queryItems(requestLine: "GET /callback?code=a%2Bb%2Fc&state=s HTTP/1.1")
        #expect(items?["code"] == "a+b/c")
    }

    @Test func ignoriertAnderePfadeUndKaputteZeilen() {
        #expect(CallbackRequest.queryItems(requestLine: "GET /favicon.ico HTTP/1.1") == nil)
        #expect(CallbackRequest.queryItems(requestLine: "POST /callback?code=a HTTP/1.1") == nil)
        #expect(CallbackRequest.queryItems(requestLine: "Unsinn") == nil)
    }

    @Test func abweichenderStateWirdAbgelehnt() {
        #expect(throws: AuthError.stateMismatch) {
            try AuthService.authorizationCode(from: ["code": "abc", "state": "falsch"], expectedState: "st")
        }
    }

    @Test func abbruchDurchNutzerWirdErkannt() {
        #expect(throws: AuthError.userCancelled) {
            try AuthService.authorizationCode(from: ["error": "access_denied", "state": "st"],
                                              expectedState: "st")
        }
    }

    @Test func fehlenderCodeIstEinFehler() {
        #expect(throws: (any Error).self) {
            try AuthService.authorizationCode(from: ["state": "st"], expectedState: "st")
        }
    }

    @Test func gueltigerRueckrufLiefertDenCode() throws {
        let code = try AuthService.authorizationCode(from: ["code": "abc", "state": "st"],
                                                     expectedState: "st")
        #expect(code == "abc")
    }

}

// MARK: - Fester Port

/// Diese Tests teilen sich den einen festen Port 38402 und laufen deshalb
/// nacheinander — parallel wuerden sie sich gegenseitig blockieren.
@Suite(.serialized)
struct CallbackPortTests {
    /// Belegt den Port mit einem echten Socket. Wiederholt, weil `cancel()` den
    /// Socket erst mit kurzer Verzoegerung freigibt — die App selbst wiederholt
    /// bewusst *nicht*, sie meldet den belegten Port sofort.
    private func starteBlocker() async throws -> CallbackListener {
        for _ in 0..<30 {
            let blocker = CallbackListener(port: AuthService.callbackPort, path: AuthService.callbackPath)
            if (try? await blocker.start()) != nil { return blocker }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw AuthError.callbackPortUnavailable(AuthService.callbackPort)
    }

    /// Stellt sicher, dass der Port zu Testbeginn wirklich frei ist.
    private func portVorbereiten() async throws {
        let frei = try await starteBlocker()
        frei.cancel()
        try await Task.sleep(for: .milliseconds(250))
    }

    @Test func freierPortStartetDenZuhoerer() async throws {
        try await portVorbereiten()
        let a = AuthService(store: InMemoryStore(), endpoint: FakeTokenEndpoint())
        try await a.startCallbackListener()
        await a.stopCallbackListener()
    }

    /// Ganzer Weg: echter HTTP-Aufruf auf den Rueckruf-Port, Antwortseite und
    /// ausgelesene Parameter.
    @Test func zuhoererNimmtDenRueckrufEntgegen() async throws {
        try await portVorbereiten()
        let listener = CallbackListener(port: AuthService.callbackPort, path: AuthService.callbackPath)
        try await listener.start()
        async let rueckruf = listener.waitForCallback()

        let url = URL(string: "http://127.0.0.1:\(AuthService.callbackPort)/callback?code=abc&state=st")!
        let (data, response) = try await URLSession.shared.data(from: url)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(data: data, encoding: .utf8)?.contains("schließen") == true)

        let items = try await rueckruf
        #expect(items["code"] == "abc")
        #expect(items["state"] == "st")

        listener.cancel()
    }

    @Test func belegterPortMeldetSichImKlartext() async throws {
        let blocker = try await starteBlocker()
        let a = AuthService(store: InMemoryStore(), endpoint: FakeTokenEndpoint())
        await #expect(throws: AuthError.callbackPortUnavailable(AuthService.callbackPort)) {
            try await a.startCallbackListener()
        }
        blocker.cancel()
    }
}

// MARK: - Token-Antwort

struct TokenResponseTests {
    @Test func dekodiertAntwortMitRefreshToken() throws {
        let json = #"{"access_token":"at","token_type":"Bearer","expires_in":3600,"refresh_token":"rt"}"#
        let antwort = try JSONDecoder().decode(TokenResponse.self, from: Data(json.utf8))
        let jetzt = Date()
        let set = antwort.tokenSet(now: jetzt)
        #expect(set.accessToken == "at")
        #expect(set.refreshToken == "rt")
        #expect(abs(set.expiresAt.timeIntervalSince(jetzt) - 3600) < 0.001)
    }

    @Test func dekodiertAntwortOhneRefreshToken() throws {
        let json = #"{"access_token":"at","token_type":"Bearer","expires_in":3600}"#
        let antwort = try JSONDecoder().decode(TokenResponse.self, from: Data(json.utf8))
        #expect(antwort.tokenSet(now: Date()).refreshToken == nil)
    }

    @Test func vierhundertBedeutetAbgelehnt() {
        let body = #"{"error":"invalid_grant","error_description":"Refresh token revoked"}"#
        let fehler = SpotifyTokenEndpoint.error(status: 400, body: Data(body.utf8))
        #expect(fehler == .rejected("Refresh token revoked"))
    }

    @Test func serverfehlerIstKeinAblehnen() {
        let fehler = SpotifyTokenEndpoint.error(status: 503, body: Data())
        if case .transport = fehler {} else {
            Issue.record("503 darf das Refresh-Token nicht verwerfen: \(fehler)")
        }
    }
}
