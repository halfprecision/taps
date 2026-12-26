import Foundation
import Observation

@MainActor
@Observable
public final class SettingsModel {
    private var addressStorage: String

    public var addressText: String {
        get {
            addressStorage
        }
        set {
            if newValue != addressStorage {
                problem = nil
                savedNote = false
            }
            addressStorage = newValue
        }
    }

    public private(set) var isWorking = false
    public private(set) var problem: ConnectionProblem?
    public private(set) var savedNote = false
    public private(set) var serverVersion: String?

    @ObservationIgnored private weak var app: AppModel?

    public init(app: AppModel) {
        self.app = app
        self.addressStorage = app.serverAddress?.url.absoluteString ?? SetupModel.defaultAddress
    }

    public func clearNote() {
        problem = nil
        savedNote = false
    }

    public func load() async {
        problem = nil
        savedNote = false
        guard let app else {
            return
        }
        if let address = app.serverAddress {
            let text = address.url.absoluteString
            if addressText != text {
                addressText = text
            }
        }
        if let health = try? await app.health() {
            serverVersion = health.version
        }
    }

    public func check() async {
        await connectAddress()
    }

    public func saveAddress() async {
        await connectAddress()
    }

    public func use(provider: String, model: String) async -> ConnectionProblem? {
        guard let app else {
            return .notTaps
        }
        guard !isWorking else {
            return .server("Try again in a moment.")
        }
        guard let session = app.session else {
            return .notTaps
        }
        let bot = session.assistant.bot
        let trimmedProvider = provider.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        var patch = BotPatch()
        if !trimmedProvider.isEmpty, trimmedProvider != bot.provider {
            patch.provider = trimmedProvider
        }
        if !trimmedModel.isEmpty, trimmedModel != bot.model {
            patch.model = trimmedModel
        }
        guard patch.provider != nil || patch.model != nil else {
            return nil
        }
        isWorking = true
        problem = nil
        savedNote = false
        defer {
            isWorking = false
        }
        do {
            let updated = try await session.service.updateBot(id: bot.id, patch)
            if let current = app.session, current === session {
                session.updateAssistant(bot: updated)
                savedNote = true
            }
            return nil
        } catch is CancellationError {
            return .server(nil)
        } catch {
            let connection = ConnectionProblem(error)
            problem = connection
            return connection
        }
    }

    private func connectAddress() async {
        guard !isWorking, let app else {
            return
        }
        isWorking = true
        problem = nil
        savedNote = false
        defer {
            isWorking = false
        }
        let result = await app.connect(to: addressText)
        if let result {
            problem = result
            savedNote = false
            return
        }
        guard let parsed = try? ServerAddress(addressText),
              let current = app.serverAddress,
              current.url.absoluteString == parsed.url.absoluteString else {
            savedNote = false
            return
        }
        await load()
        savedNote = true
    }
}
