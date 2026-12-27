import Foundation
import Observation

@MainActor
@Observable
public final class ConnectorsModel {
    public private(set) var listing: ConnectorListing?
    public private(set) var isLoading = false
    public private(set) var isWorking = false
    public private(set) var refreshingIDs: Set<String> = []
    public private(set) var loadProblem: String?
    public private(set) var problem: String?
    public private(set) var needsAdminToken = false
    public var tokenText = ""

    @ObservationIgnored private let address: ServerAddress
    @ObservationIgnored private let service: any TapsService
    @ObservationIgnored private let tokenStore: any AdminTokenStore
    @ObservationIgnored private var loadGeneration = 0

    public init(
        address: ServerAddress,
        service: any TapsService,
        tokenStore: any AdminTokenStore
    ) {
        self.address = address
        self.service = service
        self.tokenStore = tokenStore
    }

    public var connectors: [Connector] {
        listing?.connectors ?? []
    }

    public var canManage: Bool {
        listing?.canManageConnectors ?? false
    }

    public var requiresAdminToken: Bool {
        listing?.requiresAdminToken ?? false
    }

    public var stdioAllowed: Bool {
        listing?.stdioConnectorsAllowed ?? false
    }

    public func canEdit(_ connector: Connector) -> Bool {
        canManage && connector.isManaged
    }

    public func isRefreshing(id: String) -> Bool {
        refreshingIDs.contains(id)
    }

    public func load() async {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        let fetched: ConnectorListing
        do {
            fetched = try await service.listConnectors()
        } catch is CancellationError {
            if generation == loadGeneration {
                isLoading = false
            }
            return
        } catch {
            guard generation == loadGeneration else {
                return
            }
            if Task.isCancelled {
                isLoading = false
                return
            }
            loadProblem = Self.loadProblemText(for: error)
            isLoading = false
            return
        }
        guard generation == loadGeneration else {
            return
        }
        if Task.isCancelled {
            isLoading = false
            return
        }
        listing = fetched
        loadProblem = nil
        let stored = tokenStore.token(for: address)
        needsAdminToken = fetched.requiresAdminToken && Self.isBlank(stored)
        isLoading = false
    }

    public func create(_ connector: ConnectorCreate) async -> Connector? {
        guard !isWorking else {
            return nil
        }
        if listing?.canManageConnectors == false {
            problem = Self.readOnlyProblem
            return nil
        }
        guard let token = makeWriteToken() else {
            return nil
        }
        isWorking = true
        problem = nil
        defer {
            isWorking = false
        }
        do {
            let created = try await service.createConnector(connector, adminToken: token.sent)
            finishTokenSuccess(token)
            putConnector(created, appendIfMissing: true)
            await load()
            return created
        } catch {
            if Task.isCancelled || error is CancellationError {
                return nil
            }
            await handleFailure(error, token: token)
            return nil
        }
    }

    public func update(_ connector: Connector, _ patch: ConnectorPatch) async -> Connector? {
        guard !isWorking else {
            return nil
        }
        if patch.isEmpty {
            return connector
        }
        if listing?.canManageConnectors == false {
            problem = Self.readOnlyProblem
            return nil
        }
        if connector.source == .config && !patch.isApprovalOnly {
            problem = Self.configProblem
            return nil
        }
        guard let token = makeWriteToken() else {
            return nil
        }
        isWorking = true
        problem = nil
        defer {
            isWorking = false
        }
        do {
            let updated = try await service.updateConnector(
                id: connector.id,
                patch,
                adminToken: token.sent
            )
            finishTokenSuccess(token)
            putConnector(updated, appendIfMissing: false)
            await load()
            return updated
        } catch {
            if Task.isCancelled || error is CancellationError {
                return nil
            }
            await handleFailure(error, token: token)
            return nil
        }
    }

    @discardableResult
    public func setApproval(id: String, mode: ConnectorApprovalMode) async -> Connector? {
        guard !isWorking else {
            return nil
        }
        if listing?.canManageConnectors == false {
            problem = Self.readOnlyProblem
            return nil
        }
        guard let connector = connectors.first(where: { $0.id == id }) else {
            problem = "That connector no longer exists."
            return nil
        }
        guard connector.supportsApproval else {
            problem = "This server can't ask before using a connector yet."
            return nil
        }
        guard !mode.isUnknown else {
            return nil
        }
        guard let token = makeWriteToken() else {
            return nil
        }
        isWorking = true
        problem = nil
        defer {
            isWorking = false
        }
        do {
            let updated = try await service.updateConnector(
                id: id,
                ConnectorPatch(approval: mode),
                adminToken: token.sent
            )
            finishTokenSuccess(token)
            putConnector(updated, appendIfMissing: false)
            await load()
            return updated
        } catch {
            if Task.isCancelled || error is CancellationError {
                return nil
            }
            await handleFailure(error, token: token)
            return nil
        }
    }

    public func delete(_ connector: Connector) async -> Bool {
        guard !isWorking else {
            return false
        }
        if listing?.canManageConnectors == false {
            problem = Self.readOnlyProblem
            return false
        }
        if connector.source == .config {
            problem = Self.configProblem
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
            try await service.deleteConnector(id: connector.id, adminToken: token.sent)
            finishTokenSuccess(token)
            removeConnector(id: connector.id)
            await load()
            return true
        } catch {
            if Task.isCancelled || error is CancellationError {
                return false
            }
            await handleFailure(error, token: token)
            return false
        }
    }

    public func refresh(_ connector: Connector) async -> Connector? {
        guard !refreshingIDs.contains(connector.id) else {
            return nil
        }
        if listing?.canManageConnectors == false {
            problem = Self.readOnlyProblem
            return nil
        }
        guard let token = makeWriteToken() else {
            return nil
        }
        refreshingIDs.insert(connector.id)
        problem = nil
        defer {
            refreshingIDs.remove(connector.id)
        }
        do {
            let refreshed = try await service.refreshConnector(
                id: connector.id,
                adminToken: token.sent
            )
            finishTokenSuccess(token)
            putConnector(refreshed, appendIfMissing: false)
            await load()
            return refreshed
        } catch {
            if Task.isCancelled || error is CancellationError {
                return nil
            }
            await handleFailure(error, token: token)
            return nil
        }
    }

    public func clearProblem() {
        problem = nil
    }

    private struct WriteToken {
        let typed: String
        let sent: String?
    }

    private static let readOnlyProblem = "Connector settings are read-only on this server."
    private static let configProblem = "This connector is set in the server's configuration and can only be changed there."

    private func makeWriteToken() -> WriteToken? {
        let typed = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        let stored = tokenStore.token(for: address)
        let storedToken: String? = Self.isBlank(stored) ? nil : stored
        let token = !typed.isEmpty ? typed : storedToken
        let requires = (listing?.requiresAdminToken ?? false) || needsAdminToken
        if requires && token == nil {
            needsAdminToken = true
            problem = "Enter the admin token."
            return nil
        }
        let sent: String?
        if requires || listing == nil || !typed.isEmpty {
            sent = token
        } else {
            sent = nil
        }
        return WriteToken(typed: typed, sent: sent)
    }

    private func finishTokenSuccess(_ token: WriteToken) {
        if !token.typed.isEmpty {
            tokenStore.save(token.typed, for: address)
        }
        let current = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        if current == (token.sent ?? "") {
            tokenText = ""
        }
        needsAdminToken = false
    }

    private func handleFailure(_ error: any Error, token: WriteToken) async {
        if let taps = error as? TapsClientError {
            switch taps {
            case .server(status: 401, code: let code, message: let message)
                where code == "admin_token_required" || code == "admin_token_invalid":
                if let sent = token.sent, tokenStore.token(for: address) == sent {
                    tokenStore.save(nil, for: address)
                }
                needsAdminToken = true
                if let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    problem = message
                } else {
                    problem = "Enter the admin token."
                }
                return
            case .server(status: 404, code: _, message: _):
                problem = "That connector no longer exists."
                await load()
                return
            case .unreachable(let code)
                where code == .timedOut || code == .networkConnectionLost:
                problem = Self.problemText(for: error)
                await load()
                return
            default:
                break
            }
        }
        problem = Self.problemText(for: error)
    }

    private func putConnector(_ connector: Connector, appendIfMissing: Bool) {
        guard let current = listing else {
            return
        }
        var connectors = current.connectors
        if let index = connectors.firstIndex(where: { $0.id == connector.id }) {
            connectors[index] = connector
        } else if appendIfMissing {
            connectors.append(connector)
        } else {
            return
        }
        listing = ConnectorListing(
            connectors: connectors,
            canManageConnectors: current.canManageConnectors,
            requiresAdminToken: current.requiresAdminToken,
            stdioConnectorsAllowed: current.stdioConnectorsAllowed
        )
    }

    private func removeConnector(id: String) {
        guard let current = listing else {
            return
        }
        listing = ConnectorListing(
            connectors: current.connectors.filter { $0.id != id },
            canManageConnectors: current.canManageConnectors,
            requiresAdminToken: current.requiresAdminToken,
            stdioConnectorsAllowed: current.stdioConnectorsAllowed
        )
    }

    private static func isBlank(_ text: String?) -> Bool {
        guard let text else {
            return true
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func loadProblemText(for error: any Error) -> String {
        if let taps = error as? TapsClientError {
            if case .server(status: 404, code: _, message: _) = taps {
                return "This server doesn't support connectors yet."
            }
        }
        return problemText(for: error)
    }

    private static func problemText(for error: any Error) -> String {
        if let taps = error as? TapsClientError {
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
