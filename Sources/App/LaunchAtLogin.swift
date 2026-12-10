import ServiceManagement

enum LoginItemStatus: Equatable, Sendable {
    case notRegistered
    case enabled
    /// Angemeldet, aber der Nutzer muss es noch in den Systemeinstellungen freigeben.
    case requiresApproval
    case notFound
}

/// Die Naht zu `SMAppService`: Die Logik unten laeuft in Tests gegen ein Double, nie gegen die
/// echten Anmeldeobjekte des Nutzers.
protocol LoginItemService: Sendable {
    var status: LoginItemStatus { get }
    func register() throws
    func unregister() throws
}

/// Der echte Dienst: `SMAppService.mainApp`. Nur hier wird er angefasst.
struct SystemLoginItem: LoginItemService, @unchecked Sendable {
    private let service = SMAppService.mainApp

    var status: LoginItemStatus {
        switch service.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        default: .notRegistered
        }
    }
    func register() throws { try service.register() }
    func unregister() throws { try service.unregister() }
}

/// Autostart bei der Anmeldung am Mac. Gelesen wird immer der echte Zustand des Dienstes,
/// nie ein gemerkter: Der Nutzer kann ihn in den Systemeinstellungen jederzeit aendern.
enum LaunchAtLogin {
    /// Ausserhalb von Tests der Dienst der laufenden App.
    static var live: any LoginItemService { SystemLoginItem() }

    static func isEnabled(_ service: any LoginItemService = LaunchAtLogin.live) -> Bool {
        service.status == .enabled
    }

    static func needsApproval(_ service: any LoginItemService = LaunchAtLogin.live) -> Bool {
        service.status == .requiresApproval
    }

    static func set(_ on: Bool, service: any LoginItemService = LaunchAtLogin.live) throws {
        let status = service.status
        if on {
            guard status != .enabled else { return }
            try service.register()
        } else {
            // Nichts anzumelden gibt es nicht abzumelden; `requiresApproval` schon.
            guard status == .enabled || status == .requiresApproval else { return }
            try service.unregister()
        }
    }
}
