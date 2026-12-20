import Foundation

/// Antwort von `POST https://accounts.spotify.com/api/token`.
struct TokenResponse: Decodable, Sendable {
    let accessToken: String
    let tokenType: String?
    let expiresIn: TimeInterval
    let refreshToken: String?
    let scope: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case tokenType = "token_type"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
        case scope
    }

    func tokenSet(now: Date) -> TokenSet {
        TokenSet(accessToken: accessToken, refreshToken: refreshToken,
                 expiresAt: now.addingTimeInterval(expiresIn))
    }
}

/// Der echte Token-Endpunkt. PKCE braucht kein Client-Secret, nur die Client ID.
struct SpotifyTokenEndpoint: TokenEndpoint {
    static let url = URL(string: "https://accounts.spotify.com/api/token")!

    private let clientID: String
    private let redirectURI: String
    private let session: URLSession

    init(clientID: String, redirectURI: String, session: URLSession = .shared) {
        self.clientID = clientID
        self.redirectURI = redirectURI
        self.session = session
    }

    func exchange(code: String, verifier: String) async throws -> TokenSet {
        try await post([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirectURI,
            "client_id": clientID,
            "code_verifier": verifier,
        ])
    }

    func refresh(refreshToken: String) async throws -> TokenSet {
        try await post([
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": clientID,
        ])
    }

    private func post(_ felder: [String: String]) async throws -> TokenSet {
        var request = URLRequest(url: Self.url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.formBody(felder).utf8)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw TokenEndpointError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw TokenEndpointError.transport("Unerwartete Antwort")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw Self.error(status: http.statusCode, body: data)
        }
        do {
            return try JSONDecoder().decode(TokenResponse.self, from: data).tokenSet(now: Date())
        } catch {
            throw TokenEndpointError.transport("Unlesbare Token-Antwort")
        }
    }

    static func formBody(_ felder: [String: String]) -> String {
        var erlaubt = CharacterSet.alphanumerics
        erlaubt.insert(charactersIn: "-._~")
        return felder.keys.sorted().map { schluessel in
            let wert = felder[schluessel]!.addingPercentEncoding(withAllowedCharacters: erlaubt) ?? ""
            return "\(schluessel)=\(wert)"
        }.joined(separator: "&")
    }

    /// Verworfen werden darf das Refresh-Token nur, wenn Spotify es
    /// ausdruecklich ablehnt. Der Status allein genuegt dafuer nicht: eine
    /// falsch gebaute App bekommt ebenfalls 400, dann mit `invalid_client` —
    /// und ihr Refresh-Token ist voellig intakt.
    static let rejectionCodes: Set<String> = ["invalid_grant", "unauthorized_client"]

    static func error(status: Int, body: Data) -> TokenEndpointError {
        let (code, beschreibung) = felder(body)
        let grund = beschreibung ?? code ?? "HTTP \(status)"
        if let code, rejectionCodes.contains(code), status == 400 || status == 401 {
            return .rejected(grund)
        }
        return .transport(grund)
    }

    private static func felder(_ body: Data) -> (code: String?, beschreibung: String?) {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return (nil, nil)
        }
        return (json["error"] as? String, json["error_description"] as? String)
    }
}
