import Foundation
import Observation

@MainActor
@Observable
public final class SettingsModel {
    private var addressStorage: String
    private var selectedProviderStorage: String?
    private var modelTextStorage: String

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

    public var selectedProvider: String? {
        get {
            selectedProviderStorage
        }
        set {
            if newValue != selectedProviderStorage {
                problem = nil
                savedNote = false
            }
            selectedProviderStorage = newValue
        }
    }

    public var modelText: String {
        get {
            modelTextStorage
        }
        set {
            if newValue != modelTextStorage {
                problem = nil
                savedNote = false
            }
            modelTextStorage = newValue
        }
    }

    public private(set) var isWorking = false
    public private(set) var problem: ConnectionProblem?
    public private(set) var savedNote = false
    public private(set) var serverVersion: String?
    public private(set) var providers: [Provider]

    @ObservationIgnored private weak var app: AppModel?

    public init(app: AppModel) {
        self.app = app
        let bot = app.session?.assistant.bot
        let provider = bot?.provider
        if let provider, !provider.isEmpty {
            self.providers = [Provider(id: provider)]
        } else {
            self.providers = []
        }
        self.selectedProviderStorage = provider
        self.modelTextStorage = bot?.model ?? ""
        self.addressStorage = app.serverAddress?.url.absoluteString ?? "http://localhost:8787"
    }

    public func clearNote() {
        problem = nil
        savedNote = false
    }

    public func showProviders(_ list: [Provider]) {
        var updated = list
        if let botProvider = app?.session?.assistant.bot.provider,
           !botProvider.isEmpty,
           !updated.contains(where: { $0.id == botProvider }) {
            updated.append(Provider(id: botProvider))
        }
        providers = updated
    }

    public func chooseProvider(_ id: String) {
        guard let provider = providers.first(where: { $0.id == id }) else {
            return
        }
        selectedProvider = id
        if let model = provider.defaultModel,
           !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            modelText = model
        }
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
        if let session = app.session {
            let bot = session.assistant.bot
            if let fetched = try? await session.service.providers() {
                var list = fetched
                if !list.contains(where: { $0.id == bot.provider }) {
                    list.append(Provider(id: bot.provider))
                }
                providers = list
            } else if !providers.contains(where: { $0.id == bot.provider }) {
                providers.append(Provider(id: bot.provider))
            }
            selectedProvider = bot.provider
            modelText = bot.model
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

    public func saveModel() async {
        guard !isWorking, let app, let session = app.session else {
            return
        }
        let bot = session.assistant.bot
        let trimmedModel = modelText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedModel.count >= 1, trimmedModel.count <= 200 else {
            return
        }
        let provider = selectedProvider?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var patch = BotPatch()
        if !provider.isEmpty, provider != bot.provider {
            patch.provider = provider
        }
        if trimmedModel != bot.model {
            patch.model = trimmedModel
        }
        guard patch.provider != nil || patch.model != nil else {
            return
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
                if !providers.contains(where: { $0.id == updated.provider }) {
                    providers.append(Provider(id: updated.provider))
                }
                selectedProvider = updated.provider
                modelText = updated.model
                savedNote = true
            }
        } catch is CancellationError {
            return
        } catch {
            problem = ConnectionProblem(error)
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
