import Foundation
import Security

protocol TokenStoring: Sendable {
    func save(refreshToken: String) throws
    func loadRefreshToken() throws -> String?
    func clear() throws
}

enum TokenStoreError: Error, Equatable {
    /// Ein Keychain-Aufruf ist mit diesem `OSStatus` fehlgeschlagen.
    case keychain(OSStatus)
    /// Der gespeicherte Eintrag ist kein gültiger UTF-8-Text.
    case corruptData
}

struct KeychainTokenStore: TokenStoring {
    let service: String
    private let account = "spotify-refresh-token"

    init(service: String = "de.brickmakers.spotimenu") {
        self.service = service
    }

    private var identity: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func save(refreshToken: String) throws {
        let data = Data(refreshToken.utf8)
        let updateStatus = SecItemUpdate(
            identity as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        switch updateStatus {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var attributes = identity
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(attributes as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw TokenStoreError.keychain(addStatus) }
        default:
            throw TokenStoreError.keychain(updateStatus)
        }
    }

    func loadRefreshToken() throws -> String? {
        var query = identity
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, let token = String(data: data, encoding: .utf8) else {
                throw TokenStoreError.corruptData
            }
            return token
        case errSecItemNotFound:
            return nil
        default:
            throw TokenStoreError.keychain(status)
        }
    }

    func clear() throws {
        let status = SecItemDelete(identity as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw TokenStoreError.keychain(status)
        }
    }
}

/// Merkt dauerhaft, dass ein (rotiertes) Refresh-Token nicht gespeichert werden konnte. Ueberlebt den
/// Neustart, damit der Anmeldeschirm erklaeren kann, warum die Anmeldung weg ist.
protocol SaveFailureFlagging: Sendable {
    var isSet: Bool { get nonmutating set }
}

/// Standard (Tests): nur im Arbeitsspeicher, beruehrt nie die Einstellungen des Nutzers.
final class InMemorySaveFailureFlag: SaveFailureFlagging, @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

struct UserDefaultsSaveFailureFlag: SaveFailureFlagging, @unchecked Sendable {
    let key: String
    var defaults: UserDefaults = .standard
    var isSet: Bool {
        get { defaults.bool(forKey: key) }
        nonmutating set { defaults.set(newValue, forKey: key) }
    }
}
