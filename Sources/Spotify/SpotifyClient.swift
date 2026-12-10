import Foundation

/// Die Naht zum Netz: Tests ersetzen sie durch ein Fake.
protocol HTTPTransport: Sendable {
    func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionTransport: HTTPTransport {
    var session: URLSession = .shared

    func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: r)
        guard let http = response as? HTTPURLResponse else {
            throw SpotifyError.transport("Keine HTTP-Antwort")
        }
        return (data, http)
    }
}

protocol SpotifyControlling: Sendable {
    func playbackState() async throws -> PlaybackState
    func devices() async throws -> [Device]
    func play() async throws
    func pause() async throws
    func next() async throws
    func previous() async throws
    func seek(toMs: Int) async throws
    func setVolume(percent: Int) async throws
    func setShuffle(_ on: Bool) async throws
    func setRepeat(_ mode: RepeatMode) async throws
    func transfer(toDeviceID: String) async throws
    func save(uri: String) async throws
    func unsave(uri: String) async throws
    func isSaved(uri: String) async throws -> Bool
}

struct SpotifyClient: SpotifyControlling {
    private let auth: any AccessTokenProviding
    private let transport: any HTTPTransport

    init(auth: any AccessTokenProviding, transport: any HTTPTransport = URLSessionTransport()) {
        self.auth = auth
        self.transport = transport
    }

    // MARK: Lesen

    func playbackState() async throws -> PlaybackState {
        let data = try await perform(Endpoints.playbackState(), noContentIsSuccess: false)
        do { return try PlaybackState(json: data) } catch {
            throw SpotifyError.transport("Antwort nicht lesbar")
        }
    }

    func devices() async throws -> [Device] {
        struct Envelope: Decodable { let devices: [Device] }
        let data = try await perform(Endpoints.devices(), noContentIsSuccess: false)
        do { return try JSONDecoder().decode(Envelope.self, from: data).devices } catch {
            throw SpotifyError.transport("Antwort nicht lesbar")
        }
    }

    func isSaved(uri: String) async throws -> Bool {
        let data = try await perform(Endpoints.isSaved(uri: uri), noContentIsSuccess: false)
        guard let flags = try? JSONDecoder().decode([Bool].self, from: data), let first = flags.first else {
            throw SpotifyError.transport("Antwort nicht lesbar")
        }
        return first
    }

    // MARK: Steuern

    func play() async throws { try await command(Endpoints.play()) }
    func pause() async throws { try await command(Endpoints.pause()) }
    func next() async throws { try await command(Endpoints.next()) }
    func previous() async throws { try await command(Endpoints.previous()) }
    func seek(toMs: Int) async throws { try await command(Endpoints.seek(toMs: toMs)) }
    func setVolume(percent: Int) async throws { try await command(Endpoints.setVolume(percent: percent)) }
    func setShuffle(_ on: Bool) async throws { try await command(Endpoints.setShuffle(on)) }
    func setRepeat(_ mode: RepeatMode) async throws { try await command(Endpoints.setRepeat(mode)) }
    func transfer(toDeviceID: String) async throws { try await command(Endpoints.transfer(toDeviceID: toDeviceID)) }
    func save(uri: String) async throws { try await command(Endpoints.save(uri: uri)) }
    func unsave(uri: String) async throws { try await command(Endpoints.unsave(uri: uri)) }

    // MARK: Ausführung

    /// Steuerbefehle antworten mit 200 oder 204; beides ist Erfolg.
    private func command(_ request: URLRequest) async throws {
        _ = try await perform(request, noContentIsSuccess: true)
    }

    /// Führt aus und wiederholt bei 401 genau einmal nach erzwungener Token-Erneuerung.
    private func perform(_ request: URLRequest, noContentIsSuccess: Bool) async throws -> Data {
        let (data, status, headers) = try await execute(request)
        if status == 401 {
            try await auth.forceRefresh()
            let (data2, status2, headers2) = try await execute(request)
            return try check(data2, status2, headers2, noContentIsSuccess)
        }
        return try check(data, status, headers, noContentIsSuccess)
    }

    private func check(_ data: Data, _ status: Int, _ headers: [String: String], _ noContentIsSuccess: Bool) throws -> Data {
        if status == 204 && noContentIsSuccess { return data }
        if let error = SpotifyError.map(status: status, headers: headers) { throw error }
        return data
    }

    private func execute(_ request: URLRequest) async throws -> (Data, Int, [String: String]) {
        var authorized = request
        let token = try await auth.validAccessToken()
        authorized.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await transport.send(authorized)
            var headers: [String: String] = [:]
            for (key, value) in response.allHeaderFields {
                if let k = key as? String, let v = value as? String { headers[k] = v }
            }
            return (data, response.statusCode, headers)
        } catch let error as SpotifyError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SpotifyError.transport(error.localizedDescription)
        }
    }
}
