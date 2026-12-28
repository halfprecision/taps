import Foundation
import Observation
import TapsCore

@MainActor
@Observable
final class DemoSettings: SettingsContract {
    var addressText: String {
        didSet {
            if addressText != oldValue {
                problem = nil
                savedNote = false
            }
        }
    }
    private(set) var serverVersion: String?
    private(set) var isReachable: Bool?
    private(set) var isWorking = false
    private(set) var problem: String?
    private(set) var savedNote = false
    private(set) var pendingAddress: String?
    private(set) var addressWarning: String?
    private(set) var availableProviders: [Provider] = []
    private(set) var availableModels: [String] = []

    let webSearch: WebSearchSettingsModel
    let connectors: ConnectorsModel

    @ObservationIgnored private let service: DemoService
    @ObservationIgnored private let session: SessionModel
    @ObservationIgnored private var currentAddress: String

    init(
        address: ServerAddress,
        service: DemoService,
        session: SessionModel,
        connectors: ConnectorsModel,
        webSearch: WebSearchSettingsModel
    ) {
        self.service = service
        self.session = session
        self.connectors = connectors
        self.webSearch = webSearch
        let text = address.url.absoluteString
        self.currentAddress = text
        self.addressText = text
    }

    func load() async {
        problem = nil
        savedNote = false
        await readHealth()
        if webSearch.config == nil {
            await webSearch.load()
        }
        do {
            let listing = try await service.providerListing()
            availableProviders = listing.providers
            var models: [String] = []
            for provider in listing.providers {
                if let model = provider.defaultModel, !model.isEmpty {
                    models.append(model)
                }
            }
            if models.isEmpty {
                models.append(DemoSeed.modelID)
            }
            availableModels = models
        } catch is CancellationError {
            return
        } catch {
            if problem == nil {
                problem = Self.problemText(for: error)
            }
        }
    }

    func check() async {
        problem = nil
        await readHealth()
    }

    private func readHealth() async {
        do {
            serverVersion = try await service.health().version
            isReachable = true
        } catch is CancellationError {
            return
        } catch {
            serverVersion = nil
            isReachable = false
        }
    }

    func use(provider: String, model: String) async -> String? {
        guard !isWorking else {
            return "Try again in a moment."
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
            let updated = try await service.updateBot(id: bot.id, patch)
            guard !Task.isCancelled else {
                return nil
            }
            session.updateAssistant(bot: updated)
            savedNote = true
            return nil
        } catch is CancellationError {
            let message = "The server didn't answer. Try again."
            problem = message
            return message
        } catch {
            let message = Self.problemText(for: error)
            problem = message
            return message
        }
    }

    @discardableResult
    func requestAddressChange() -> String? {
        let trimmed = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            let message = "That address doesn't look right. Use an http or https address."
            problem = message
            return message
        }
        let parsed: ServerAddress
        do {
            parsed = try ServerAddress(trimmed)
        } catch {
            let message = "That address doesn't look right. Use an http or https address."
            problem = message
            return message
        }
        let normalized = parsed.url.absoluteString
        guard normalized != currentAddress else {
            pendingAddress = nil
            addressWarning = nil
            return nil
        }
        pendingAddress = normalized
        addressWarning = "This stops any answer that is running."
        return addressWarning
    }

    func confirmAddressChange() async -> String? {
        guard let pending = pendingAddress, !isWorking else {
            return problem
        }
        isWorking = true
        problem = nil
        savedNote = false
        defer {
            isWorking = false
        }
        session.stopAll()
        await service.cancelAllActiveTurns()
        let parsed: ServerAddress
        do {
            parsed = try ServerAddress(pending)
        } catch {
            let message = "That address doesn't look right. Use an http or https address."
            problem = message
            return message
        }
        currentAddress = parsed.url.absoluteString
        addressText = currentAddress
        pendingAddress = nil
        addressWarning = nil
        await readHealth()
        if isReachable != true {
            let message = "Can't reach the server. Check that it is running and that this device is on the same network."
            problem = message
            return message
        }
        savedNote = true
        return nil
    }

    func cancelAddressChange() {
        pendingAddress = nil
        addressWarning = nil
        addressText = currentAddress
        problem = nil
    }

    private static func problemText(for error: any Error) -> String {
        if let taps = error as? TapsClientError,
           case .server(status: _, code: _, message: let message) = taps,
           let message,
           !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return message
        }
        let connection = ConnectionProblem(error)
        return "\(connection.title). \(connection.advice)"
    }
}
