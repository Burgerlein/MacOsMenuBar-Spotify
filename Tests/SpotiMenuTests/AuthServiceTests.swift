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
    private let clearError: TokenStoreError?

    init(refreshToken: String? = nil, loadError: TokenStoreError? = nil, clearError: TokenStoreError? = nil) {
        self.token = refreshToken
        self.loadError = loadError
        self.clearError = clearError
    }

    /// Laesst `save` scheitern (Keychain voll/gesperrt).
    var saveFails: Bool {
        get { lock.withLock { _saveFails } }
        set { lock.withLock { _saveFails = newValue } }
    }
    private var _saveFails = false

    func save(refreshToken: String) throws {
        if saveFails { throw TokenStoreError.keychain(-25308) }
        lock.withLock { token = refreshToken }
    }

    func loadRefreshToken() throws -> String? {
        if let loadError { throw loadError }
        return lock.withLock { token }
    }

    func clear() throws {
        if let clearError { throw clearError }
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

    // C1: Scheitert das Loeschen, darf der naechste Abruf das Token nicht aus der Keychain zurueckholen.
    @Test func nachGescheiterterAbmeldungKommtKeineSitzungAusDerKeychainZurueck() async throws {
        let store = InMemoryStore(refreshToken: "r", clearError: .keychain(-1))
        let fake = FakeTokenEndpoint()
        let a = AuthService(store: store, endpoint: fake)
        await #expect(throws: TokenStoreError.self) { try await a.logout() }
        await #expect(throws: SpotifyError.notAuthenticated) { _ = try await a.validAccessToken() }
        await #expect(throws: SpotifyError.notAuthenticated) { try await a.forceRefresh() }
        #expect(fake.refreshCalls == 0)
    }

    // I1: Scheitert das Speichern des rotierten Tokens, gilt eine dauerhafte Fahne; die naechste Erneuerung versucht es erneut.
    @Test func speicherFehlerSetztFahneUndWirdBeiNaechsterErneuerungWiederholt() async throws {
        let store = InMemoryStore(refreshToken: "r")
        store.saveFails = true
        let flag = InMemorySaveFailureFlag()
        let a = AuthService(store: store, endpoint: FakeTokenEndpoint(), current: gueltigesToken(in: 0), saveFailureFlag: flag)
        _ = try await a.validAccessToken()           // Sitzung funktioniert trotzdem
        #expect(flag.isSet)
        #expect(try store.loadRefreshToken() == "r")  // altes Token liegt noch dort

        store.saveFails = false
        try await a.forceRefresh()                    // Antwort bringt kein neues Token mehr: trotzdem erneut speichern
        #expect(try store.loadRefreshToken() == "r2")
        #expect(!flag.isSet)
    }

    @Test func abmeldenLoeschtDieFahne() async throws {
        let flag = InMemorySaveFailureFlag()
        flag.isSet = true
        let a = AuthService(store: InMemoryStore(refreshToken: "r"), endpoint: FakeTokenEndpoint(), saveFailureFlag: flag)
        try await a.logout()
        #expect(!flag.isSet)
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

    /// Abmelden waehrend einer laufenden Erneuerung: die zurueckkehrende
    /// Erneuerung darf das rotierte Token nicht wieder in die Keychain schreiben.
    @Test func logoutWaehrendErneuerungSchreibtNichtsZurueck() async throws {
        let store = InMemoryStore(refreshToken: "r")
        let fake = FakeTokenEndpoint(delay: .milliseconds(300))
        let a = AuthService(store: store, endpoint: fake, current: gueltigesToken(in: 0))

        let laufend = Task { try await a.validAccessToken() }
        try await Task.sleep(for: .milliseconds(60))   // Erneuerung haengt im Netzaufruf
        try await a.logout()
        _ = try? await laufend.value

        #expect(try store.loadRefreshToken() == nil, "Die Erneuerung hat das Abmelden rueckgaengig gemacht")
        await #expect(throws: SpotifyError.notAuthenticated) { try await a.validAccessToken() }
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

    /// Oeffnet sich der Browser nicht, wartet niemand 180 s: `login()` scheitert sofort
    /// und gibt den Port wieder frei.
    @Test func loginScheitertSofortWennDerBrowserNichtOeffnet() async throws {
        try await portVorbereiten()
        let a = AuthService(store: InMemoryStore(), endpoint: FakeTokenEndpoint(), clientID: "id",
                            openURL: { _ in false })
        await #expect(throws: AuthError.browserOpenFailed) { try await a.login() }
        try await portVorbereiten()   // Port ist wieder frei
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

    /// Die Anfragezeile kommt in zwei TCP-Segmenten. Wer nur einmal liest,
    /// verwirft sie stillschweigend und laesst den Login haengen.
    @Test func geteilteAnfrageWirdTrotzdemZugestellt() async throws {
        try await portVorbereiten()
        let listener = CallbackListener(port: AuthService.callbackPort, path: AuthService.callbackPath)
        try await listener.start()
        let rueckruf = Task { try await listener.waitForCallback() }

        let geteilt = Task.detached {
            RohSocket.sende(
                teil1: "GET /callb",
                teil2: "ack?code=abc&state=st HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",
                port: AuthService.callbackPort)
        }
        _ = await geteilt.value

        let items = try await mitFrist(.seconds(3)) { try await rueckruf.value }
        #expect(items?["code"] == "abc")
        #expect(items?["state"] == "st")

        listener.cancel()
    }

    /// Nach der Zeitueberschreitung muss `awaitCallback` zurueckkehren *und*
    /// den Zuhoerer abbauen — sonst bleibt Port 38402 bis zum Programmende belegt.
    @Test func zeitueberschreitungBeendetDasWartenUndGibtDenPortFrei() async throws {
        try await portVorbereiten()
        let listener = CallbackListener(port: AuthService.callbackPort, path: AuthService.callbackPath)
        try await listener.start()

        let box = ErgebnisBox()
        let aufgabe = Task {
            do {
                _ = try await AuthService.awaitCallback(listener, timeout: .milliseconds(100))
                box.put("kein Fehler")
            } catch {
                box.put("\(error)")
            }
        }
        for _ in 0..<30 where box.value == nil { try await Task.sleep(for: .milliseconds(100)) }
        aufgabe.cancel()

        #expect(box.value == "loginTimedOut", "awaitCallback kehrte nicht mit loginTimedOut zurück")

        // Der Zuhoerer muss abgebaut sein: der Port ist wieder bindbar.
        let frei = try await starteBlocker()
        frei.cancel()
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

    /// Wartet hoechstens `frist` auf ein Ergebnis — damit ein haengender
    /// Aufruf den Test rot macht statt die Testreihe anzuhalten.
    private func mitFrist<T: Sendable>(_ frist: Duration,
                                       _ arbeit: @escaping @Sendable () async throws -> T) async throws -> T? {
        let box = WertBox<T>()
        let aufgabe = Task { box.put(try await arbeit()) }
        let schritte = Int(frist / .milliseconds(50))
        for _ in 0..<schritte where box.value == nil { try await Task.sleep(for: .milliseconds(50)) }
        aufgabe.cancel()
        return box.value
    }
}

/// Schreibt eine HTTP-Anfrage absichtlich in zwei Segmenten auf den Socket.
enum RohSocket {
    static func sende(teil1: String, teil2: String, port: UInt16) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let verbunden = withUnsafePointer(to: &addr) { zeiger in
            zeiger.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard verbunden == 0 else { return }
        _ = teil1.withCString { write(fd, $0, strlen($0)) }
        usleep(80_000)   // zwei getrennte Segmente erzwingen
        _ = teil2.withCString { write(fd, $0, strlen($0)) }
        var puffer = [UInt8](repeating: 0, count: 1024)
        _ = read(fd, &puffer, puffer.count)
    }
}

final class ErgebnisBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: String?
    var value: String? { lock.withLock { _value } }
    func put(_ v: String) { lock.withLock { if _value == nil { _value = v } } }
}

final class WertBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T?
    var value: T? { lock.withLock { _value } }
    func put(_ v: T) { lock.withLock { if _value == nil { _value = v } } }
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

    @Test func invalidGrantBedeutetAbgelehnt() {
        let body = #"{"error":"invalid_grant","error_description":"Refresh token revoked"}"#
        let fehler = SpotifyTokenEndpoint.error(status: 400, body: Data(body.utf8))
        #expect(fehler == .rejected("Refresh token revoked"))
    }

    /// Eine falsch gebaute App meldet 400 invalid_client — das Refresh-Token
    /// ist dabei voellig intakt und darf nicht geloescht werden.
    @Test func falscheClientIDLoeschtDasTokenNicht() {
        let body = #"{"error":"invalid_client","error_description":"Invalid client"}"#
        let fehler = SpotifyTokenEndpoint.error(status: 400, body: Data(body.utf8))
        if case .transport = fehler {} else {
            Issue.record("invalid_client darf das Refresh-Token nicht verwerfen: \(fehler)")
        }
    }

    /// Ein 400 ohne lesbaren Grund ist nicht beweisbar eine Ablehnung.
    @Test func vierhundertOhneGrundVerwirftNicht() {
        if case .transport = SpotifyTokenEndpoint.error(status: 400, body: Data()) {} else {
            Issue.record("400 ohne Fehlercode darf das Refresh-Token nicht verwerfen")
        }
    }

    @Test func serverfehlerIstKeinAblehnen() {
        let fehler = SpotifyTokenEndpoint.error(status: 503, body: Data())
        if case .transport = fehler {} else {
            Issue.record("503 darf das Refresh-Token nicht verwerfen: \(fehler)")
        }
    }
}
