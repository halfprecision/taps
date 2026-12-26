import Foundation
import Observation

@MainActor
@Observable
public final class ProvidersModel {
    public private(set) var listing: ProviderListing?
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

    public var addableCommandProviders: [CommandProvider] {
        guard let listing else {
            return []
        }
        let managedKinds = Set(listing.providers.filter { $0.isManaged }.compactMap { $0.kind })
        return listing.commandProviders.filter { provider in
            provider.available && !managedKinds.contains(provider.kind)
        }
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

    public func save(_ draft: ProviderDraft, editing: Provider?) async -> Provider? {
        guard !isWorking else {
            return nil
        }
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
                saved = try await service.updateProvider(id: editing.id, patch, adminToken: sentToken)
            } else {
                saved = try await service.createProvider(draft.create(), adminToken: sentToken)
            }
            if !typedToken.isEmpty {
                tokenStore.save(typedToken, for: address)
            }
            tokenText = ""
            needsAdminToken = false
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

    public func delete(_ provider: Provider) async -> Bool {
        guard !isWorking else {
            return false
        }
        let typedToken = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        let storedToken = tokenStore.token(for: address)
        let token = !typedToken.isEmpty ? typedToken : storedToken
        let requiresToken = listing?.requiresAdminToken ?? false
        if requiresToken && (token == nil || token?.isEmpty == true) {
            needsAdminToken = true
            problem = "Enter the admin token."
            return false
        }
        let sentToken = requiresToken ? token : nil

        isWorking = true
        problem = nil
        defer {
            isWorking = false
        }
        do {
            try await service.deleteProvider(id: provider.id, adminToken: sentToken)
            if !typedToken.isEmpty {
                tokenStore.save(typedToken, for: address)
            }
            tokenText = ""
            needsAdminToken = false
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
            supportsManagement: current.supportsManagement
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
            supportsManagement: current.supportsManagement
        )
    }

    private func handleFailure(_ error: any Error) {
        if let taps = error as? TapsClientError,
           case .server(status: 401, code: let code, message: let message) = taps,
           code == "admin_token_required" || code == "admin_token_invalid" {
            tokenStore.save(nil, for: address)
            needsAdminToken = true
            if let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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
