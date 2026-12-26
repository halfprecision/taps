import Foundation
import Observation

@MainActor
@Observable
public final class ProvidersModel {
    public private(set) var listing: ProviderListing?
    public private(set) var isDetecting = false
    public private(set) var detected: [DetectedProvider] = []
    public private(set) var isLoading = false
    public private(set) var isWorking = false
    public private(set) var problem: String?
    public private(set) var needsAdminToken = false
    public var tokenText = ""

    @ObservationIgnored private let address: ServerAddress
    @ObservationIgnored private let service: any TapsService
    @ObservationIgnored private let tokenStore: any AdminTokenStore

    public init(
        address: ServerAddress,
        service: any TapsService,
        tokenStore: any AdminTokenStore
    ) {
        self.address = address
        self.service = service
        self.tokenStore = tokenStore
    }

    public var managed: [Provider] {
        listing?.providers.filter { $0.isManaged } ?? []
    }

    public var configured: [Provider] {
        listing?.providers.filter { !$0.isManaged } ?? []
    }

    public var canManage: Bool {
        listing?.canManageProviders ?? false
    }

    public var supportsManagement: Bool {
        listing?.supportsManagement ?? false
    }

    public var supportsSetup: Bool {
        listing?.supportsSetup ?? false
    }

    public var presets: [ProviderPreset] {
        listing?.presets ?? []
    }

    public var canCheck: Bool {
        canManage && (listing?.supportsSetup ?? false)
    }

    public func load() async {
        isLoading = true
        defer {
            isLoading = false
        }
        do {
            let fetched = try await service.providerListing()
            if Task.isCancelled {
                return
            }
            listing = fetched
            problem = nil
            let stored = tokenStore.token(for: address)
            needsAdminToken = fetched.requiresAdminToken && (stored == nil || stored?.isEmpty == true)
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled {
                return
            }
            problem = Self.problemText(for: error)
        }
    }

    public func loadDetected() async {
        guard canCheck else {
            detected = []
            return
        }
        isDetecting = true
        defer {
            isDetecting = false
        }
        do {
            let fetched = try await service.detectedProviders()
            if Task.isCancelled {
                return
            }
            detected = fetched
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled {
                return
            }
            detected = []
        }
    }

    public func check(_ check: ProviderCheck) async -> ProviderCheckOutcome {
        guard let token = makeWriteToken() else {
            return .needsAdminToken
        }
        problem = nil
        do {
            let reply = try await service.checkProvider(check, adminToken: token.sent)
            switch reply {
            case .passed(let result):
                finishTokenSuccess(token)
                return .passed(result)
            case .refused(let code, let message):
                finishTokenSuccess(token)
                return .refused(code: code, message: message)
            }
        } catch is CancellationError {
            return .cancelled
        } catch {
            if Task.isCancelled {
                return .cancelled
            }
            handleFailure(error)
            if Self.isAdminTokenError(error) {
                return .needsAdminToken
            }
            return .failed(problem ?? Self.problemText(for: error))
        }
    }

    public func save(_ draft: ProviderDraft, editing: Provider?) async -> Provider? {
        guard !isWorking else {
            return nil
        }
        guard let token = makeWriteToken() else {
            return nil
        }
        let patch = editing.map { draft.patch(from: $0) }
        if let editing, let patch, patch.isEmpty {
            return editing
        }

        isWorking = true
        problem = nil
        defer {
            isWorking = false
        }
        do {
            let saved: Provider
            if let editing, let patch {
                saved = try await service.updateProvider(id: editing.id, patch, adminToken: token.sent)
            } else {
                saved = try await service.createProvider(draft.create(), adminToken: token.sent)
            }
            finishTokenSuccess(token)
            putProvider(saved)
            await load()
            return saved
        } catch {
            if Task.isCancelled || error is CancellationError {
                return nil
            }
            handleFailure(error)
            return nil
        }
    }

    public func saveChecked(_ draft: ProviderDraft, editing: Provider) async -> Provider? {
        guard !isWorking else {
            return nil
        }
        let patch = draft.patch(from: editing)
        let keyChanged: Bool
        switch patch.apiKey {
        case .keep:
            keyChanged = false
        case .set, .remove:
            keyChanged = true
        }
        let addressChanged = patch.baseUrl != nil
        if canCheck && draft.enabled && (keyChanged || addressChanged) {
            var providerCheck = ProviderCheck(providerId: editing.id)
            providerCheck.baseUrl = patch.baseUrl
            providerCheck.apiKey = patch.apiKey
            let keySent: Bool
            if case .set = patch.apiKey {
                keySent = true
            } else {
                keySent = false
            }
            isWorking = true
            let outcome = await check(providerCheck)
            isWorking = false
            switch outcome {
            case .passed:
                break
            case .refused(let code, let message):
                let described = ProviderProblemText.describe(
                    code: code,
                    message: message,
                    name: draft.name,
                    keySent: keySent
                )
                problem = described.text
                return nil
            case .failed(let message):
                problem = message
                return nil
            case .needsAdminToken, .cancelled:
                return nil
            }
        }
        return await save(draft, editing: editing)
    }

    public func delete(_ provider: Provider) async -> Bool {
        guard !isWorking else {
            return false
        }
        guard let token = makeWriteToken() else {
            return false
        }

        isWorking = true
        problem = nil
        defer {
            isWorking = false
        }
        do {
            try await service.deleteProvider(id: provider.id, adminToken: token.sent)
            finishTokenSuccess(token)
            removeProvider(id: provider.id)
            await load()
            return true
        } catch {
            if Task.isCancelled || error is CancellationError {
                return false
            }
            handleFailure(error)
            return false
        }
    }

    public func clearProblem() {
        problem = nil
    }

    private struct WriteToken {
        let typed: String
        let sent: String?
    }

    private func makeWriteToken() -> WriteToken? {
        let typedToken = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        let storedToken = tokenStore.token(for: address)
        let token = !typedToken.isEmpty ? typedToken : storedToken
        let requiresToken = listing?.requiresAdminToken ?? false
        if requiresToken && (token == nil || token?.isEmpty == true) {
            needsAdminToken = true
            problem = "Enter the admin token."
            return nil
        }
        let sentToken = requiresToken ? token : nil
        return WriteToken(typed: typedToken, sent: sentToken)
    }

    private func finishTokenSuccess(_ token: WriteToken) {
        if !token.typed.isEmpty {
            tokenStore.save(token.typed, for: address)
        }
        tokenText = ""
        needsAdminToken = false
    }

    private func putProvider(_ provider: Provider) {
        guard let current = listing else {
            listing = ProviderListing(
                providers: [provider],
                canManageProviders: true,
                requiresAdminToken: false,
                commandProviders: [],
                supportsManagement: true
            )
            return
        }
        var providers = current.providers
        if let index = providers.firstIndex(where: { $0.id == provider.id }) {
            providers[index] = provider
        } else {
            providers.append(provider)
        }
        listing = ProviderListing(
            providers: providers,
            canManageProviders: current.canManageProviders,
            requiresAdminToken: current.requiresAdminToken,
            commandProviders: current.commandProviders,
            supportsManagement: current.supportsManagement,
            presets: current.presets,
            supportsSetup: current.supportsSetup
        )
    }

    private func removeProvider(id: String) {
        guard let current = listing else {
            return
        }
        listing = ProviderListing(
            providers: current.providers.filter { $0.id != id },
            canManageProviders: current.canManageProviders,
            requiresAdminToken: current.requiresAdminToken,
            commandProviders: current.commandProviders,
            supportsManagement: current.supportsManagement,
            presets: current.presets,
            supportsSetup: current.supportsSetup
        )
    }

    private static func isAdminTokenError(_ error: any Error) -> Bool {
        if let taps = error as? TapsClientError,
           case .server(status: 401, code: let code, message: _) = taps,
           code == "admin_token_required" || code == "admin_token_invalid" {
            return true
        }
        return false
    }

    private func handleFailure(_ error: any Error) {
        if Self.isAdminTokenError(error) {
            tokenStore.save(nil, for: address)
            needsAdminToken = true
            if let taps = error as? TapsClientError,
               case .server(status: 401, code: _, message: let message) = taps,
               let message,
               !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                problem = message
            } else {
                problem = "Enter the admin token."
            }
            return
        }
        problem = Self.problemText(for: error)
    }

    private static func problemText(for error: any Error) -> String {
        if let taps = error as? TapsClientError {
            if case .server(status: 404, code: _, message: _) = taps {
                return "That provider no longer exists."
            }
            if case .server(status: _, code: _, message: let message) = taps,
               let message,
               !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return message
            }
        }
        let connection = ConnectionProblem(error)
        return "\(connection.title). \(connection.advice)"
    }
}
