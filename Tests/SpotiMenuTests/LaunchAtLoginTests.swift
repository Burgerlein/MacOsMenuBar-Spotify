import Testing
import Foundation
@testable import SpotiMenu

/// Ersetzt `SMAppService.mainApp`. Die Tests duerfen nie die echten Anmeldeobjekte des Nutzers anfassen.
private final class FakeLoginItem: LoginItemService, @unchecked Sendable {
    var status: LoginItemStatus
    var failWith: Error?
    private(set) var registerCalls = 0
    private(set) var unregisterCalls = 0
    init(_ status: LoginItemStatus = .notRegistered, failWith: Error? = nil) {
        self.status = status
        self.failWith = failWith
    }
    func register() throws {
        registerCalls += 1
        if let failWith { throw failWith }
        status = .enabled
    }
    func unregister() throws {
        unregisterCalls += 1
        if let failWith { throw failWith }
        status = .notRegistered
    }
}

private struct Boom: Error {}

struct LaunchAtLoginTests {
    @Test func einschaltenRegistriertUndLiestZurueck() throws {
        let item = FakeLoginItem(.notRegistered)
        #expect(!LaunchAtLogin.isEnabled(item))
        try LaunchAtLogin.set(true, service: item)
        #expect(item.registerCalls == 1)
        #expect(LaunchAtLogin.isEnabled(item))
    }

    @Test func ausschaltenMeldetAb() throws {
        let item = FakeLoginItem(.enabled)
        try LaunchAtLogin.set(false, service: item)
        #expect(item.unregisterCalls == 1)
        #expect(!LaunchAtLogin.isEnabled(item))
    }

    @Test func schonImGewuenschtenZustandRuehrtNichtsAn() throws {
        let an = FakeLoginItem(.enabled)
        try LaunchAtLogin.set(true, service: an)
        #expect(an.registerCalls == 0)
        let aus = FakeLoginItem(.notRegistered)
        try LaunchAtLogin.set(false, service: aus)
        #expect(aus.unregisterCalls == 0)
    }

    @Test func fehlerWirdWeitergereichtUndZustandBleibtWahr() {
        let item = FakeLoginItem(.notRegistered, failWith: Boom())
        #expect(throws: Boom.self) { try LaunchAtLogin.set(true, service: item) }
        #expect(!LaunchAtLogin.isEnabled(item))   // gelesen, nicht angenommen
    }

    @Test func ausstehendeFreigabeGiltNichtAlsAktiv() {
        let item = FakeLoginItem(.requiresApproval)
        #expect(!LaunchAtLogin.isEnabled(item))
        #expect(LaunchAtLogin.needsApproval(item))
    }

    @Test func ausstehendeFreigabeLaesstSichAbmelden() throws {
        let item = FakeLoginItem(.requiresApproval)
        try LaunchAtLogin.set(false, service: item)
        #expect(item.unregisterCalls == 1)
    }

    @Test func spotifyURLIstDasSchema() {
        #expect(OverflowMenu.spotifyURL.absoluteString == "spotify:")
    }

    @Test func fehlertextNenntDenGrund() {
        #expect(OverflowMenu.launchErrorText(Boom()).hasPrefix("Autostart"))
    }
}
