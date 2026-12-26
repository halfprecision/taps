import Foundation
import Security
import Synchronization

public protocol AdminTokenStore: Sendable {
    func token(for address: ServerAddress) -> String?
    func save(_ token: String?, for address: ServerAddress)
}

public struct KeychainAdminTokenStore: AdminTokenStore {
    private let service: String

    public init(service: String = "com.halfprecision.taps.admin-token") {
        self.service = service
    }

    public func token(for address: ServerAddress) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: address.url.absoluteString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public func save(_ token: String?, for address: ServerAddress) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: address.url.absoluteString,
        ]
        _ = SecItemDelete(query as CFDictionary)
        guard let token else {
            return
        }
        var attributes = query
        attributes[kSecValueData as String] = Data(token.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        _ = SecItemAdd(attributes as CFDictionary, nil)
    }
}

public final class MemoryAdminTokenStore: AdminTokenStore, Sendable {
    private let state = Mutex<[ServerAddress: String]>([:])

    public init() {}

    public func token(for address: ServerAddress) -> String? {
        state.withLock { $0[address] }
    }

    public func save(_ token: String?, for address: ServerAddress) {
        state.withLock { state in
            if let token {
                state[address] = token
            } else {
                state.removeValue(forKey: address)
            }
        }
    }
}
