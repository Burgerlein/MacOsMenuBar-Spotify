import Foundation
import Testing
@testable import SpotiMenu

/// Diese Tests laufen gegen die echte Keychain. Jeder Test nutzt einen eigenen
/// Service-Namen mit Zufallssuffix und räumt ihn per `defer` wieder ab.
struct TokenStoreTests {
    private func makeStore() -> KeychainTokenStore {
        KeychainTokenStore(service: "de.brickmakers.spotimenu.tests.\(UUID().uuidString)")
    }

    @Test func savesAndLoadsRefreshToken() throws {
        let store = makeStore()
        defer { try? store.clear() }

        try store.save(refreshToken: "token-1")
        #expect(try store.loadRefreshToken() == "token-1")
    }

    @Test func saveOverwritesExistingToken() throws {
        let store = makeStore()
        defer { try? store.clear() }

        try store.save(refreshToken: "alt")
        try store.save(refreshToken: "neu")
        #expect(try store.loadRefreshToken() == "neu")
    }

    @Test func clearRemovesToken() throws {
        let store = makeStore()
        defer { try? store.clear() }

        try store.save(refreshToken: "token-1")
        try store.clear()
        #expect(try store.loadRefreshToken() == nil)
    }

    @Test func loadWithoutSavedTokenReturnsNil() throws {
        let store = makeStore()
        #expect(try store.loadRefreshToken() == nil)
    }

    @Test func clearWithoutSavedTokenDoesNotThrow() throws {
        let store = makeStore()
        try store.clear()
    }
}
