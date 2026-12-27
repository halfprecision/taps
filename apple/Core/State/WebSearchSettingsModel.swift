import Foundation
import Observation

@MainActor
@Observable
public final class WebSearchSettingsModel {
    public private(set) var config: WebSearchConfigResponse?
    public private(set) var isLoading = false
    public private(set) var isSaving = false
    public private(set) var problem: String?
    public private(set) var savedNote = false
    public private(set) var needsAdminToken = false
    public var tokenText = ""
    public var selectedProvider: WebSearchProvider = .auto
    public var searxngUrlText = ""
    public var braveKeyText = ""
    public var tavilyKeyText = ""
    public var isReplacingBraveKey = false
    public var isReplacingTavilyKey = false
    public var clearsBraveKey = false
    public var clearsTavilyKey = false
    public var clearsSearxngUrl = false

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

    public var activeProvider: WebSearchProvider? {
        config?.search.activeProvider
    }

    public var canSave: Bool {
        guard config?.search.canManage == true, !isSaving else {
            return false
        }
        let patch = buildPatch()
        guard !patch.isEmpty else {
            return false
        }
        switch selectedProvider {
        case .auto, .duckduckgo:
            return true
        case .brave:
            return effectiveBraveKeyExists(patch: patch)
        case .tavily:
            return effectiveTavilyKeyExists(patch: patch)
        case .searxng:
            return effectiveSearxngUrlExists(patch: patch)
        }
    }

    public func load() async {
        isLoading = true
        savedNote = false
        defer {
            isLoading = false
        }
        let typed = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = !typed.isEmpty ? typed : tokenStore.token(for: address)
        do {
            let fetched = try await service.webSearchSettings(adminToken: token)
            if Task.isCancelled {
                return
            }
            apply(fetched)
            problem = nil
            needsAdminToken = false
            if !typed.isEmpty {
                tokenStore.save(typed, for: address)
                tokenText = ""
            }
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled {
                return
            }
            handleFailure(error)
        }
    }

    public func buildPatch() -> WebSearchSettingsPatch {
        var patch = WebSearchSettingsPatch()
        if selectedProvider != (config?.search.configuredProvider ?? .auto) {
            patch.provider = selectedProvider
        }
        if clearsBraveKey {
            patch.braveApiKey = .remove
        } else {
            let trimmed = braveKeyText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                patch.braveApiKey = .set(trimmed)
            }
        }
        if clearsTavilyKey {
            patch.tavilyApiKey = .remove
        } else {
            let trimmed = tavilyKeyText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                patch.tavilyApiKey = .set(trimmed)
            }
        }
        if clearsSearxngUrl {
            patch.searxngUrl = .remove
        } else {
            let trimmed = searxngUrlText.trimmingCharacters(in: .whitespacesAndNewlines)
            let existing = (config?.search.searxngUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != existing {
                patch.searxngUrl = trimmed.isEmpty ? .remove : .set(trimmed)
            }
        }
        return patch
    }

    @discardableResult
    public func save() async -> Bool {
        guard canSave else {
            return false
        }
        let typed = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        let stored = tokenStore.token(for: address)
        let token = !typed.isEmpty ? typed : stored
        if config?.search.requiresAdminToken == true, (token ?? "").isEmpty {
            needsAdminToken = true
            problem = "Enter the admin token."
            return false
        }
        let patch = buildPatch()
        guard !patch.isEmpty else {
            return false
        }
        isSaving = true
        problem = nil
        savedNote = false
        defer {
            isSaving = false
        }
        do {
            let updated = try await service.updateWebSearchSettings(patch, adminToken: token)
            if Task.isCancelled {
                return false
            }
            apply(updated)
            braveKeyText = ""
            tavilyKeyText = ""
            isReplacingBraveKey = false
            isReplacingTavilyKey = false
            clearsBraveKey = false
            clearsTavilyKey = false
            clearsSearxngUrl = false
            if !typed.isEmpty {
                tokenStore.save(typed, for: address)
                tokenText = ""
            }
            needsAdminToken = false
            problem = nil
            savedNote = true
            return true
        } catch is CancellationError {
            return false
        } catch {
            if Task.isCancelled {
                return false
            }
            handleFailure(error)
            return false
        }
    }

    public func clearSecrets() {
        braveKeyText = ""
        tavilyKeyText = ""
        tokenText = ""
    }

    private func apply(_ response: WebSearchConfigResponse) {
        config = response
        selectedProvider = response.search.configuredProvider
        searxngUrlText = response.search.searxngUrl ?? ""
        braveKeyText = ""
        tavilyKeyText = ""
        isReplacingBraveKey = false
        isReplacingTavilyKey = false
        clearsBraveKey = false
        clearsTavilyKey = false
        clearsSearxngUrl = false
    }

    private func effectiveBraveKeyExists(patch: WebSearchSettingsPatch) -> Bool {
        switch patch.braveApiKey {
        case .keep:
            return config?.search.hasBraveApiKey == true
        case .set:
            return true
        case .remove:
            return false
        }
    }

    private func effectiveTavilyKeyExists(patch: WebSearchSettingsPatch) -> Bool {
        switch patch.tavilyApiKey {
        case .keep:
            return config?.search.hasTavilyApiKey == true
        case .set:
            return true
        case .remove:
            return false
        }
    }

    private func effectiveSearxngUrlExists(patch: WebSearchSettingsPatch) -> Bool {
        switch patch.searxngUrl {
        case .keep:
            let existing = config?.search.searxngUrl ?? ""
            return !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .set(let value):
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .remove:
            return false
        }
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
