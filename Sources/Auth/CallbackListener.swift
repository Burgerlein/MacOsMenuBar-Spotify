import Foundation
import Network

/// Zerlegt die erste Zeile einer HTTP-Anfrage ("GET /callback?... HTTP/1.1").
enum CallbackRequest {
    static func queryItems(requestLine: String, path: String = AuthService.callbackPath) -> [String: String]? {
        let teile = requestLine.split(separator: " ")
        guard teile.count >= 2, teile[0] == "GET" else { return nil }
        guard let components = URLComponents(string: String(teile[1])), components.path == path else { return nil }
        let items = components.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { erster, _ in erster })
    }

    /// Die Seite, die der Browser nach dem Rueckruf anzeigt.
    static func httpResponse(success: Bool) -> Data {
        let text = success
            ? "Geschafft. Du kannst dieses Fenster schließen."
            : "Die Anmeldung ist fehlgeschlagen. Du kannst dieses Fenster schließen."
        let html = "<!doctype html><html lang=\"de\"><meta charset=\"utf-8\">"
                 + "<title>SpotiMenu</title><body style=\"font:16px -apple-system;padding:3em\">\(text)</body></html>"
        let body = Data(html.utf8)
        let header = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
                   + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return Data(header.utf8) + body
    }
}

/// Lokaler Zuhoerer fuer den OAuth-Rueckruf auf genau einem Port. Der Port ist
/// im Spotify-Dashboard fest registriert, also ist "belegt" ein echter,
/// benennbarer Fehler und kein Grund, einen anderen Port zu nehmen.
final class CallbackListener: @unchecked Sendable {
    private let port: UInt16
    private let path: String
    private let queue = DispatchQueue(label: "de.brickmakers.spotimenu.callback")
    private let lock = NSLock()

    private var listener: NWListener?
    private var startContinuation: CheckedContinuation<Void, Error>?
    private var callbackContinuation: CheckedContinuation<[String: String], Error>?
    private var pending: [String: String]?
    private var cancelled = false

    init(port: UInt16, path: String) {
        self.port = port
        self.path = path
    }

    /// Kehrt erst zurueck, wenn der Zuhoerer wirklich lauscht — oder wirft.
    /// `timeout` haelt die Zusage „meldet sich sofort“ auch dann ein, wenn
    /// `NWListener` den Zustand `.setup` nie verlaesst.
    func start(timeout: Duration = .seconds(5)) async throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = false
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)

        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw AuthError.callbackPortUnavailable(port)
        }
        lock.withLock { self.listener = listener }

        let wachhund = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.finishStart(with: AuthError.listenerFailed(
                "Der lokale Zuhörer wurde nicht bereit (Zeitüberschreitung)"))
        }
        defer { wachhund.cancel() }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.withLock { startContinuation = cont }
            listener.stateUpdateHandler = { [weak self] state in self?.handle(state: state) }
            listener.newConnectionHandler = { [weak self] connection in self?.handle(connection: connection) }
            listener.start(queue: queue)
        }
    }

    /// Wartet auf den eingehenden Rueckruf.
    func waitForCallback() async throws -> [String: String] {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[String: String], Error>) in
            enum Sofort { case wert([String: String]), abgebrochen, warten }
            let sofort: Sofort = lock.withLock {
                if let pending {
                    self.pending = nil
                    return .wert(pending)
                }
                // Nach cancel() kommt nichts mehr: nicht endlos warten.
                if cancelled { return .abgebrochen }
                callbackContinuation = cont
                return .warten
            }
            switch sofort {
            case .wert(let items): cont.resume(returning: items)
            case .abgebrochen: cont.resume(throwing: CancellationError())
            case .warten: break
            }
        }
    }

    func cancel() {
        let (start, callback, offen): (CheckedContinuation<Void, Error>?,
                                       CheckedContinuation<[String: String], Error>?,
                                       NWListener?) = lock.withLock {
            cancelled = true
            let offen = listener
            let start = startContinuation
            let callback = callbackContinuation
            startContinuation = nil
            callbackContinuation = nil
            listener = nil
            return (start, callback, offen)
        }
        offen?.cancel()
        start?.resume(throwing: CancellationError())
        callback?.resume(throwing: CancellationError())
    }

    // MARK: Intern

    private func handle(state: NWListener.State) {
        switch state {
        case .ready:
            finishStart(with: nil)
        case .failed(let fehler), .waiting(let fehler):
            // `waiting` ist bei einem festen Port keine Hoffnung auf Besserung:
            // "Address already in use" bleibt bestehen, bis jemand den Port freigibt.
            finishStart(with: Self.map(fehler, port: port))
        case .cancelled:
            finishStart(with: CancellationError())
        default:
            break
        }
    }

    private static func map(_ fehler: NWError, port: UInt16) -> Error {
        if case .posix(let code) = fehler, code == .EADDRINUSE || code == .EACCES {
            return AuthError.callbackPortUnavailable(port)
        }
        return AuthError.listenerFailed(fehler.localizedDescription)
    }

    private func finishStart(with fehler: Error?) {
        let cont: CheckedContinuation<Void, Error>? = lock.withLock {
            defer { startContinuation = nil }
            return startContinuation
        }
        guard let cont else { return }
        if let fehler {
            lock.withLock { listener }?.cancel()
            cont.resume(throwing: fehler)
        } else {
            cont.resume()
        }
    }

    /// Obergrenze fuer die gesammelte Anfragezeile, damit ein Dauersender den
    /// Speicher nicht fuellt.
    private static let maxRequestBytes = 16 * 1024

    private func handle(connection: NWConnection) {
        connection.start(queue: queue)
        empfange(connection: connection, bisher: Data())
    }

    /// TCP kennt keine Nachrichtengrenzen: die Anfragezeile kann ueber mehrere
    /// Segmente verteilt ankommen. Erst sammeln, bis das Zeilenende da ist.
    private func empfange(connection: NWConnection, bisher: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) {
            [weak self] data, _, istFertig, fehler in
            guard let self else {
                connection.cancel()
                return
            }
            var puffer = bisher
            if let data { puffer.append(data) }

            let text = String(decoding: puffer, as: UTF8.self)
            if let zeilenende = text.range(of: "\r\n") {
                let zeile = String(text[text.startIndex..<zeilenende.lowerBound])
                let items = CallbackRequest.queryItems(requestLine: zeile, path: self.path)
                let erfolg = items?["code"] != nil && items?["error"] == nil
                connection.send(
                    content: CallbackRequest.httpResponse(success: erfolg),
                    completion: .contentProcessed { _ in connection.cancel() })
                if let items { self.deliver(items) }
                return
            }

            guard fehler == nil, !istFertig, puffer.count <= Self.maxRequestBytes else {
                connection.cancel()
                return
            }
            self.empfange(connection: connection, bisher: puffer)
        }
    }

    private func deliver(_ items: [String: String]) {
        let cont: CheckedContinuation<[String: String], Error>? = lock.withLock {
            guard !cancelled else { return nil }
            if let callbackContinuation {
                self.callbackContinuation = nil
                return callbackContinuation
            }
            pending = items
            return nil
        }
        cont?.resume(returning: items)
    }
}
