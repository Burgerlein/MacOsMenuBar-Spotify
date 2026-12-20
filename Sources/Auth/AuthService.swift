import AppKit
import CryptoKit
import Foundation
import OSLog

// MARK: - PKCE

/// Verifier und der daraus abgeleitete Challenge-Wert (RFC 7636, Methode S256).
struct PKCEPair: Sendable, Equatable {
    let verifier: String
    let challenge: String

    /// 64 Zufallsbytes, base64url ohne Padding -> 86 Zeichen, also innerhalb
    /// der von RFC 7636 erlaubten Spanne von 43 bis 128 Zeichen.
    static func generate() -> PKCEPair {
        let verifier = base64URL(zufall(64))
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        return PKCEPair(verifier: verifier, challenge: challenge)
    }

    /// Kryptographischer Zufall. Ein Fehlschlag darf nicht in einem Puffer
    /// voller Nullen enden: genau Verifier und `state` sollen unvorhersagbar
    /// sein. Deshalb bricht die App hier lieber ab.
    static func zufall(_ anzahl: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: anzahl)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes fehlgeschlagen (\(status))")
        return Data(bytes)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Token

/// Ein Access-Token mit seinem Ablaufzeitpunkt und dem zugehoerigen Refresh-Token.
struct TokenSet: Sendable, Equatable {
    let accessToken: String
    let refreshToken: String?
    let expiresAt: Date

    init(accessToken: String, refreshToken: String?, expiresAt: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }
}

/// Fehler der Anmeldung. Jede Meldung ist so formuliert, dass sie unveraendert
/// im Popover stehen kann.
enum AuthError: Error, Equatable {
    /// Der feste Rueckruf-Port ist von einem anderen Programm belegt.
    case callbackPortUnavailable(UInt16)
    /// Der `state`-Parameter des Rueckrufs passt nicht zur Anfrage.
    case stateMismatch
    /// Der Nutzer hat die Anmeldung abgebrochen.
    case userCancelled
    /// Kein Client-ID im Bundle (`SpotifyClientID`), die App ist nicht fertig gebaut.
    case missingClientID
    /// Der Rueckruf kam ohne `code`.
    case missingAuthorizationCode
    /// Spotify hat die Autorisierung mit diesem Grund abgelehnt.
    case authorizationFailed(String)
    /// Der lokale Zuhoerer liess sich nicht starten.
    case listenerFailed(String)
    /// Innerhalb des Zeitfensters kam kein Rueckruf.
    case loginTimedOut
    /// Der Standardbrowser liess sich nicht oeffnen (`NSWorkspace.open` meldete `false`).
    case browserOpenFailed

    var message: String {
        switch self {
        case .callbackPortUnavailable(let port):
            return "Port \(port) ist belegt. SpotiMenu braucht genau diesen Port für die Anmeldung. "
                 + "Bitte das Programm beenden, das ihn hält, und erneut anmelden."
        case .stateMismatch:
            return "Die Antwort von Spotify gehört nicht zu dieser Anmeldung. Bitte erneut anmelden."
        case .userCancelled:
            return "Anmeldung abgebrochen."
        case .missingClientID:
            return "Keine Spotify Client ID im Programm hinterlegt. Bitte mit „make install“ neu bauen."
        case .missingAuthorizationCode:
            return "Spotify hat keinen Anmeldecode zurückgegeben. Bitte erneut anmelden."
        case .authorizationFailed(let grund):
            return "Spotify hat die Anmeldung abgelehnt: \(grund)"
        case .listenerFailed(let grund):
            return "Die Anmeldung konnte lokal nichts empfangen: \(grund)"
        case .loginTimedOut:
            return "Keine Antwort von Spotify innerhalb von drei Minuten. Bitte erneut anmelden."
        case .browserOpenFailed:
            return "Der Browser konnte nicht geöffnet werden. Bitte einen Standardbrowser einrichten und erneut anmelden."
        }
    }
}

/// Fehler des Token-Endpunkts. Die Unterscheidung ist wichtig: nur `rejected`
/// heisst, dass das Refresh-Token tot ist und verworfen werden darf.
enum TokenEndpointError: Error, Equatable {
    /// Spotify hat das Token oder den Code abgelehnt (invalid_grant und Verwandte).
    case rejected(String)
    /// Netz- oder Serverproblem. Das Refresh-Token bleibt gueltig.
    case transport(String)
}

/// Der Token-Endpunkt hinter einem Protokoll, damit Tests ohne Netz laufen.
protocol TokenEndpoint: Sendable {
    func exchange(code: String, verifier: String) async throws -> TokenSet
    func refresh(refreshToken: String) async throws -> TokenSet
}

/// Die Naht, an der Aufgabe 6 (HTTP-Client) die Token-Quelle ersetzen kann.
protocol AccessTokenProviding: Sendable {
    func validAccessToken() async throws -> String
    func forceRefresh() async throws
}

// MARK: - AuthService

/// Anmeldung per Authorization Code mit PKCE und der Lebenszyklus des
/// Access-Tokens. Der Rueckruf laeuft ueber einen lokalen Zuhoerer auf dem
/// fest registrierten Port 38402.
actor AuthService: AccessTokenProviding {
    private static let log = Logger(subsystem: "de.brickmakers.spotimenu", category: "Auth")
    static let redirectURI = "http://127.0.0.1:38402/callback"
    static let callbackPort: UInt16 = 38402
    static let callbackPath = "/callback"
    static let scopes = "user-read-playback-state user-modify-playback-state "
                      + "user-read-currently-playing user-library-read user-library-modify"
    /// So lange vor Ablauf wird vorausschauend erneuert.
    static let refreshLeeway: TimeInterval = 60
    /// So lange wird auf den Rueckruf aus dem Browser gewartet.
    static let loginTimeout: Duration = .seconds(180)

    /// Offen lesbar (Sendable, unveraenderlich): Tests pruefen damit, welcher Schluesselbund-Dienst
    /// im Produktionsaufbau wirklich benutzt wird.
    nonisolated let store: TokenStoring
    private let endpoint: TokenEndpoint
    private let clientID: String
    private var tokenSet: TokenSet?
    private var callbackListener: CallbackListener?
    private var refreshInFlight: Task<String, Error>?
    /// Abgemeldet-Riegel: Nach `logout()` darf nichts mehr aus der Keychain nachladen, auch wenn
    /// das Loeschen dort scheiterte. Nur ein erfolgreiches `login()` hebt ihn auf.
    private var signedOut = false
    /// Das neueste Refresh-Token liegt nur im Speicher; das naechste erfolgreiche Erneuern versucht es erneut.
    private var saveOutstanding = false
    nonisolated let saveFailureFlag: SaveFailureFlagging
    /// Zaehlt Abmeldungen. Siehe `logout()`.
    private var generation = 0
    /// Oeffnet die Anmelde-URL im Browser; `false` heisst: nicht geoeffnet.
    private let openURL: @Sendable (URL) async -> Bool

    init(
        store: TokenStoring,
        endpoint: TokenEndpoint? = nil,
        clientID: String = AuthService.bundleClientID(),
        current: TokenSet? = nil,
        saveFailureFlag: SaveFailureFlagging = InMemorySaveFailureFlag(),
        openURL: @escaping @Sendable (URL) async -> Bool = { url in await MainActor.run { NSWorkspace.shared.open(url) } }
    ) {
        self.openURL = openURL
        self.saveFailureFlag = saveFailureFlag
        self.store = store
        self.clientID = clientID
        self.endpoint = endpoint ?? SpotifyTokenEndpoint(clientID: clientID, redirectURI: AuthService.redirectURI)
        self.tokenSet = current
    }

    /// Die Client ID ist kein Geheimnis und kommt zur Laufzeit aus dem Bundle.
    static func bundleClientID() -> String {
        (Bundle.main.object(forInfoDictionaryKey: "SpotifyClientID") as? String) ?? ""
    }

    // MARK: Autorisierungs-URL

    static func authorizationURL(clientID: String, redirectURI: String, challenge: String, state: String) -> URL {
        var components = URLComponents(string: "https://accounts.spotify.com/authorize")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: scopes),
        ]
        return components.url!
    }

    static func randomState() -> String {
        PKCEPair.base64URL(PKCEPair.zufall(16))
    }

    /// Prueft den Rueckruf und liefert den Autorisierungscode.
    static func authorizationCode(from items: [String: String], expectedState: String) throws -> String {
        // Der state wird zuerst geprueft: eine fremde Antwort wird gar nicht erst ausgewertet.
        guard items["state"] == expectedState else { throw AuthError.stateMismatch }
        if let fehler = items["error"] {
            throw fehler == "access_denied" ? AuthError.userCancelled : AuthError.authorizationFailed(fehler)
        }
        guard let code = items["code"], !code.isEmpty else { throw AuthError.missingAuthorizationCode }
        return code
    }

    // MARK: Token-Lebenszyklus

    func validAccessToken() async throws -> String {
        if let tokenSet, tokenSet.expiresAt.timeIntervalSinceNow > Self.refreshLeeway {
            return tokenSet.accessToken
        }
        return try await refreshNow()
    }

    func forceRefresh() async throws {
        _ = try await refreshNow()
    }

    func logout() throws {
        // Die Generation steigt: eine Erneuerung, die noch im Netzaufruf haengt,
        // darf ihr Ergebnis danach weder in `tokenSet` noch in die Keychain
        // schreiben. `Task.isCancelled` allein genuegt nicht, weil
        // `store.save` synchron ist und keine Abbrueche kennt.
        signedOut = true
        saveOutstanding = false
        saveFailureFlag.isSet = false
        generation &+= 1
        refreshInFlight?.cancel()
        refreshInFlight = nil
        tokenSet = nil
        try store.clear()
    }

    /// Buendelt gleichzeitige Anfragen: nur eine Erneuerung laeuft zur Zeit.
    private func refreshNow() async throws -> String {
        if let refreshInFlight { return try await refreshInFlight.value }
        let task = Task { try await self.performRefresh() }
        refreshInFlight = task
        defer { refreshInFlight = nil }
        return try await task.value
    }

    private func performRefresh() async throws -> String {
        // Ein Keychain-Fehler wird bewusst durchgereicht: nur ein *fehlendes*
        // Token heisst "abgemeldet", ein Zugriffsfehler nicht.
        guard !signedOut else {
            tokenSet = nil
            throw SpotifyError.notAuthenticated
        }
        let stored: String?
        if let vorhanden = tokenSet?.refreshToken {
            stored = vorhanden
        } else {
            stored = try store.loadRefreshToken()
        }
        guard let refreshToken = stored, !refreshToken.isEmpty else {
            tokenSet = nil
            throw SpotifyError.notAuthenticated
        }

        let meineGeneration = generation
        do {
            let antwort = try await endpoint.refresh(refreshToken: refreshToken)
            // Wurde zwischenzeitlich abgemeldet, wird nichts zurueckgeschrieben.
            guard meineGeneration == generation else { throw SpotifyError.notAuthenticated }
            // Spotify rotiert das Refresh-Token meist, aber nicht zwingend.
            let effektiv = TokenSet(
                accessToken: antwort.accessToken,
                refreshToken: antwort.refreshToken ?? refreshToken,
                expiresAt: antwort.expiresAt
            )
            tokenSet = effektiv
            let rotiert = antwort.refreshToken.map { $0 != refreshToken } ?? false
            if rotiert || saveOutstanding, let zuSpeichern = effektiv.refreshToken {
                // Scheitert das Schreiben, bleibt die laufende Sitzung gueltig, aber der naechste
                // Programmstart fande ein ueberholtes Token vor. Darum: Fahne (dauerhaft, der
                // Anmeldeschirm erklaert es) und erneuter Versuch bei der naechsten Erneuerung.
                do {
                    try store.save(refreshToken: zuSpeichern)
                    saveOutstanding = false
                } catch {
                    saveOutstanding = true
                    saveFailureFlag.isSet = true
                    Self.log.error("Refresh-Token nicht gespeichert: \(String(describing: error), privacy: .public)")
                }
            }
            if !saveOutstanding { saveFailureFlag.isSet = false }
            return effektiv.accessToken
        } catch let fehler as TokenEndpointError {
            switch fehler {
            case .rejected:
                // Nur hier ist das Refresh-Token wirklich tot. Nach einem
                // zwischenzeitlichen Abmelden gibt es nichts mehr zu loeschen.
                guard meineGeneration == generation else { throw SpotifyError.notAuthenticated }
                tokenSet = nil
                try? store.clear()
                throw SpotifyError.notAuthenticated
            case .transport(let grund):
                // Netzproblem: Token behalten, sonst erzwingt jedes Funkloch eine Neuanmeldung.
                throw SpotifyError.transport(grund)
            }
        }
    }

    // MARK: Rueckruf-Zuhoerer

    /// Startet den lokalen Zuhoerer auf dem festen Port. Ist der Port belegt,
    /// wirft das sofort statt zu haengen.
    func startCallbackListener() async throws {
        await stopCallbackListener()
        let listener = CallbackListener(port: Self.callbackPort, path: Self.callbackPath)
        try await listener.start()
        callbackListener = listener
    }

    func stopCallbackListener() async {
        callbackListener?.cancel()
        callbackListener = nil
    }

    // MARK: Anmeldung (interaktiv, nicht durch Tests abgedeckt)

    func login() async throws {
        guard !clientID.isEmpty else { throw AuthError.missingClientID }
        let pkce = PKCEPair.generate()
        let state = Self.randomState()

        try await startCallbackListener()
        guard let listener = callbackListener else {
            throw AuthError.listenerFailed("Zuhörer wurde nicht gestartet")
        }

        let url = Self.authorizationURL(
            clientID: clientID, redirectURI: Self.redirectURI, challenge: pkce.challenge, state: state)
        // Der Standardbrowser statt ASWebAuthenticationSession: den Ruecksprung
        // auf http://127.0.0.1 koennte die Sitzung ohnehin nicht abfangen, dafuer
        // braucht eine reine Menueleisten-App ein Fenster als Praesentationsanker,
        // das sie nicht hat. Der Nutzer bleibt im Browser angemeldet.
        // Ergebnis pruefen: sonst starrt der Nutzer die vollen 180 s auf ein Fenster, das nie kommt.
        guard await openURL(url) else {
            await stopCallbackListener()
            throw AuthError.browserOpenFailed
        }

        do {
            let items = try await Self.awaitCallback(listener)
            let code = try Self.authorizationCode(from: items, expectedState: state)
            let set = try await endpoint.exchange(code: code, verifier: pkce.verifier)
            // Beim Anmelden muss ein Keychain-Fehler sichtbar werden: sonst
            // waere die Sitzung nur bis zum Beenden gueltig. Scheitert das Speichern, gilt die
            // Anmeldung als gescheitert und nichts davon bleibt zurueck (kein Token im Speicher,
            // Riegel zu): Die Oberflaeche zeigt "abgemeldet" und die Meldung, und das stimmt.
            if let refreshToken = set.refreshToken {
                do { try store.save(refreshToken: refreshToken) } catch {
                    tokenSet = nil
                    signedOut = true
                    throw error
                }
            }
            tokenSet = set
            signedOut = false
            saveOutstanding = false
            saveFailureFlag.isSet = false
            await stopCallbackListener()
        } catch is CancellationError {
            await stopCallbackListener()
            throw AuthError.userCancelled
        } catch {
            await stopCallbackListener()
            throw error
        }
    }

    /// Wartet auf den Rueckruf, aber nicht endlos.
    ///
    /// `waitForCallback()` wird nur von aussen fortgesetzt. Ohne
    /// `withTaskCancellationHandler` wuerde die Gruppe beim Abbruch auf ein
    /// Kind warten, das nie fertig wird — `login()` haette ewig gehangen und
    /// den Port behalten. Deshalb beendet jeder Abbruchweg den Zuhoerer.
    static func awaitCallback(
        _ listener: CallbackListener,
        timeout: Duration = AuthService.loginTimeout
    ) async throws -> [String: String] {
        try await withThrowingTaskGroup(of: [String: String].self) { group in
            group.addTask {
                try await withTaskCancellationHandler {
                    try await listener.waitForCallback()
                } onCancel: {
                    listener.cancel()
                }
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                // Der Zuhoerer wird nicht hier beendet, sondern ueber
                // `cancelAll()` im `defer`: so ist `loginTimedOut` der Fehler,
                // der herauskommt, und nicht das Abbruchsignal des Geschwisterkinds.
                throw AuthError.loginTimedOut
            }
            defer { group.cancelAll() }
            guard let ergebnis = try await group.next() else { throw AuthError.loginTimedOut }
            return ergebnis
        }
    }
}
