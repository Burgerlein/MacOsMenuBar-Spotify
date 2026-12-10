import Foundation
import Observation

/// Der Anmeldeablauf aus Sicht der Oberflaeche: ruhend, wartet auf den Browser, gescheitert.
///
/// Warten ist ein eigener Zustand mit Ausweg (`cancel()`), und ein nicht geoeffneter Browser
/// kommt als Fehler an (`AuthError.browserOpenFailed`), statt dass der Nutzer die vollen 180 s
/// vor einem leeren Popover sitzt.
@Observable
@MainActor
final class LoginFlow {
    enum State: Equatable {
        case idle
        case waiting
        case failed(String)
    }

    private(set) var state: State = .idle

    @ObservationIgnored private let perform: @Sendable () async throws -> Void
    @ObservationIgnored private let onSuccess: @Sendable () async -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Unterscheidet den eigenen Abbruch (still) von einer Ablehnung im Browser (Meldung).
    @ObservationIgnored private var cancelRequested = false

    init(
        perform: @escaping @Sendable () async throws -> Void,
        onSuccess: @escaping @Sendable () async -> Void
    ) {
        self.perform = perform
        self.onSuccess = onSuccess
    }

    func start() {
        guard state != .waiting else { return }
        state = .waiting
        cancelRequested = false
        let perform = self.perform
        let onSuccess = self.onSuccess
        task = Task { [weak self] in
            do {
                try await perform()
                self?.finish(.idle)
                await onSuccess()
            } catch {
                self?.finish(self?.state(for: error) ?? .idle)
            }
        }
    }

    /// Der Ausweg aus dem Warten: beendet die Anmeldung und gibt den Port frei.
    func cancel() {
        guard state == .waiting else { return }
        cancelRequested = true
        task?.cancel()
    }

    /// Eine Meldung ausserhalb des Anmeldens (z. B. Abmelden gescheitert) im Anmeldebild zeigen.
    func report(_ message: String) {
        guard state != .waiting else { return }
        state = .failed(message)
    }

    /// Wartet auf das Ende des laufenden Versuchs (fuer Tests).
    func finished() async {
        await task?.value
    }

    private func finish(_ new: State) {
        state = new
        task = nil
    }

    private func state(for error: Error) -> State {
        if let auth = error as? AuthError {
            if auth == .userCancelled && cancelRequested { return .idle }
            return .failed(auth.message)
        }
        if error is CancellationError, cancelRequested { return .idle }
        return .failed("Die Anmeldung ist fehlgeschlagen. Bitte erneut versuchen.")
    }
}
