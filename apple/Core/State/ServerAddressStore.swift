import Foundation

public protocol ServerAddressStore: Sendable {
    func load() -> ServerAddress?
    func save(_ address: ServerAddress)
}

public struct UserDefaultsServerAddressStore: ServerAddressStore {
    private let suiteName: String?

    public init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    public func load() -> ServerAddress? {
        guard let defaults = defaults(),
              let text = defaults.string(forKey: Self.key) else {
            return nil
        }
        return try? ServerAddress(text)
    }

    public func save(_ address: ServerAddress) {
        guard let defaults = defaults() else {
            return
        }
        defaults.set(address.url.absoluteString, forKey: Self.key)
    }

    private func defaults() -> UserDefaults? {
        if let suiteName {
            return UserDefaults(suiteName: suiteName)
        }
        return UserDefaults.standard
    }

    private static let key = "serverAddress"
}
