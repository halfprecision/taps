import Foundation

public struct MainChatChoice: Codable, Equatable, Sendable {
    public let botId: String
    public let chatId: String

    public init(botId: String, chatId: String) {
        self.botId = botId
        self.chatId = chatId
    }
}

public protocol MainChatStore: Sendable {
    func choice(for address: ServerAddress) -> MainChatChoice?
    func save(_ choice: MainChatChoice, for address: ServerAddress)
}

public struct UserDefaultsMainChatStore: MainChatStore {
    private let suiteName: String?

    public init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    public func choice(for address: ServerAddress) -> MainChatChoice? {
        guard let defaults = defaults(),
              let data = defaults.data(forKey: Self.key(for: address)) else {
            return nil
        }
        return try? JSONDecoder().decode(MainChatChoice.self, from: data)
    }

    public func save(_ choice: MainChatChoice, for address: ServerAddress) {
        guard let defaults = defaults(),
              let data = try? JSONEncoder().encode(choice) else {
            return
        }
        defaults.set(data, forKey: Self.key(for: address))
    }

    private func defaults() -> UserDefaults? {
        if let suiteName {
            return UserDefaults(suiteName: suiteName)
        }
        return UserDefaults.standard
    }

    private static func key(for address: ServerAddress) -> String {
        "mainChat." + address.url.absoluteString
    }
}
