import Foundation
import Synchronization
@testable import TapsCore

struct ConnectorCreateCall: Equatable, Sendable {
    let connector: ConnectorCreate
    let adminToken: String?
}

struct ConnectorUpdateCall: Equatable, Sendable {
    let id: String
    let patch: ConnectorPatch
    let adminToken: String?
}

struct ConnectorDeleteCall: Equatable, Sendable {
    let id: String
    let adminToken: String?
}

struct ConnectorRefreshCall: Equatable, Sendable {
    let id: String
    let adminToken: String?
}

final class FakeConnectorStore: Sendable {
    private struct State: Sendable {
        var listing = ConnectorListing(
            connectors: [],
            canManageConnectors: true,
            requiresAdminToken: false,
            stdioConnectorsAllowed: false
        )
        var listError: TapsClientError?
        var listGate: AsyncGate?
        var scriptedListingResults: [Result<ConnectorListing, TapsClientError>] = []
        var writeGate: AsyncGate?
        var createError: TapsClientError?
        var createErrorAfterSaving: TapsClientError?
        var updateError: TapsClientError?
        var deleteError: TapsClientError?
        var refreshError: TapsClientError?
        var createResult: Connector?
        var updateResult: Connector?
        var refreshResult: Connector?
        var listCallCount = 0
        var createCalls: [ConnectorCreateCall] = []
        var updateCalls: [ConnectorUpdateCall] = []
        var deleteCalls: [ConnectorDeleteCall] = []
        var refreshCalls: [ConnectorRefreshCall] = []
    }

    private let state = Mutex(State())

    var listCalls: Int {
        state.withLock { $0.listCallCount }
    }

    var createCalls: [ConnectorCreateCall] {
        state.withLock { $0.createCalls }
    }

    var updateCalls: [ConnectorUpdateCall] {
        state.withLock { $0.updateCalls }
    }

    var deleteCalls: [ConnectorDeleteCall] {
        state.withLock { $0.deleteCalls }
    }

    var refreshCalls: [ConnectorRefreshCall] {
        state.withLock { $0.refreshCalls }
    }

    func setListing(_ listing: ConnectorListing) {
        state.withLock { $0.listing = listing }
    }

    func setListError(_ error: TapsClientError?) {
        state.withLock { $0.listError = error }
    }

    func setListGate(_ gate: AsyncGate?) {
        state.withLock { $0.listGate = gate }
    }

    func enqueueListing(_ result: Result<ConnectorListing, TapsClientError>) {
        state.withLock { $0.scriptedListingResults.append(result) }
    }

    func setWriteGate(_ gate: AsyncGate?) {
        state.withLock { $0.writeGate = gate }
    }

    func setCreateError(_ error: TapsClientError?) {
        state.withLock { $0.createError = error }
    }

    func setCreateErrorAfterSaving(_ error: TapsClientError?) {
        state.withLock { $0.createErrorAfterSaving = error }
    }

    func setUpdateError(_ error: TapsClientError?) {
        state.withLock { $0.updateError = error }
    }

    func setDeleteError(_ error: TapsClientError?) {
        state.withLock { $0.deleteError = error }
    }

    func setRefreshError(_ error: TapsClientError?) {
        state.withLock { $0.refreshError = error }
    }

    func setCreateResult(_ connector: Connector?) {
        state.withLock { $0.createResult = connector }
    }

    func setUpdateResult(_ connector: Connector?) {
        state.withLock { $0.updateResult = connector }
    }

    func setRefreshResult(_ connector: Connector?) {
        state.withLock { $0.refreshResult = connector }
    }

    func listConnectors() async throws -> ConnectorListing {
        let outcome = state.withLock { state -> (AsyncGate?, Result<ConnectorListing, TapsClientError>) in
            state.listCallCount += 1
            let gate = state.listGate
            if !state.scriptedListingResults.isEmpty {
                return (gate, state.scriptedListingResults.removeFirst())
            }
            if let error = state.listError {
                return (gate, .failure(error))
            }
            return (gate, .success(state.listing))
        }
        if let gate = outcome.0 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        return try outcome.1.get()
    }

    func createConnector(_ connector: ConnectorCreate, adminToken: String?) async throws -> Connector {
        let outcome = state.withLock { state -> (AsyncGate?, TapsClientError?, TapsClientError?) in
            state.createCalls.append(ConnectorCreateCall(connector: connector, adminToken: adminToken))
            return (state.writeGate, state.createError, state.createErrorAfterSaving)
        }
        if let gate = outcome.0 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.1 {
            throw error
        }
        let created = state.withLock { state -> Connector in
            let created: Connector
            if let override = state.createResult {
                created = override
            } else {
                created = Self.makeConnector(connector, existing: state.listing.connectors)
            }
            let current = state.listing
            var connectors = current.connectors
            if let index = connectors.firstIndex(where: { $0.id == created.id }) {
                connectors[index] = created
            } else {
                connectors.append(created)
            }
            state.listing = ConnectorListing(
                connectors: connectors,
                canManageConnectors: current.canManageConnectors,
                requiresAdminToken: current.requiresAdminToken,
                stdioConnectorsAllowed: current.stdioConnectorsAllowed
            )
            return created
        }
        if let lostError = outcome.2 {
            throw lostError
        }
        return created
    }

    func updateConnector(
        id: String,
        _ patch: ConnectorPatch,
        adminToken: String?
    ) async throws -> Connector {
        let outcome = state.withLock { state -> (AsyncGate?, TapsClientError?) in
            state.updateCalls.append(
                ConnectorUpdateCall(id: id, patch: patch, adminToken: adminToken)
            )
            return (state.writeGate, state.updateError)
        }
        if let gate = outcome.0 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.1 {
            throw error
        }
        return try state.withLock { state in
            let current = state.listing
            let existingIndex = current.connectors.firstIndex(where: { $0.id == id })
            let updated: Connector
            if let override = state.updateResult {
                updated = override
            } else {
                guard let existingIndex else {
                    throw TapsClientError.server(
                        status: 404,
                        code: "not_found",
                        message: "Not found."
                    )
                }
                updated = Self.applying(patch, to: current.connectors[existingIndex])
            }
            if let existingIndex {
                var connectors = current.connectors
                connectors[existingIndex] = updated
                state.listing = ConnectorListing(
                    connectors: connectors,
                    canManageConnectors: current.canManageConnectors,
                    requiresAdminToken: current.requiresAdminToken,
                    stdioConnectorsAllowed: current.stdioConnectorsAllowed
                )
            }
            return updated
        }
    }

    func deleteConnector(id: String, adminToken: String?) async throws {
        let outcome = state.withLock { state -> (AsyncGate?, TapsClientError?) in
            state.deleteCalls.append(ConnectorDeleteCall(id: id, adminToken: adminToken))
            return (state.writeGate, state.deleteError)
        }
        if let gate = outcome.0 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.1 {
            throw error
        }
        try state.withLock { state in
            let current = state.listing
            guard current.connectors.contains(where: { $0.id == id }) else {
                throw TapsClientError.server(
                    status: 404,
                    code: "not_found",
                    message: "Not found."
                )
            }
            state.listing = ConnectorListing(
                connectors: current.connectors.filter { $0.id != id },
                canManageConnectors: current.canManageConnectors,
                requiresAdminToken: current.requiresAdminToken,
                stdioConnectorsAllowed: current.stdioConnectorsAllowed
            )
        }
    }

    func refreshConnector(id: String, adminToken: String?) async throws -> Connector {
        let outcome = state.withLock { state -> (AsyncGate?, TapsClientError?) in
            state.refreshCalls.append(ConnectorRefreshCall(id: id, adminToken: adminToken))
            return (state.writeGate, state.refreshError)
        }
        if let gate = outcome.0 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.1 {
            throw error
        }
        return try state.withLock { state in
            let current = state.listing
            let existingIndex = current.connectors.firstIndex(where: { $0.id == id })
            let refreshed: Connector
            if let override = state.refreshResult {
                refreshed = override
            } else {
                guard let existingIndex else {
                    throw TapsClientError.server(
                        status: 404,
                        code: "not_found",
                        message: "Not found."
                    )
                }
                let existing = current.connectors[existingIndex]
                refreshed = Connector(
                    id: existing.id,
                    name: existing.name,
                    transport: existing.transport,
                    enabled: existing.enabled,
                    approval: existing.approval,
                    supportsApproval: existing.supportsApproval,
                    source: existing.source,
                    status: existing.enabled ? .connected : .disabled,
                    lastError: nil,
                    tools: existing.tools,
                    url: existing.url,
                    headers: existing.headers,
                    command: existing.command,
                    args: existing.args,
                    env: existing.env,
                    createdAt: existing.createdAt,
                    updatedAt: testDate(9999)
                )
            }
            if let existingIndex {
                var connectors = current.connectors
                connectors[existingIndex] = refreshed
                state.listing = ConnectorListing(
                    connectors: connectors,
                    canManageConnectors: current.canManageConnectors,
                    requiresAdminToken: current.requiresAdminToken,
                    stdioConnectorsAllowed: current.stdioConnectorsAllowed
                )
            }
            return refreshed
        }
    }

    private static func makeConnector(_ create: ConnectorCreate, existing: [Connector]) -> Connector {
        let id = Self.makeID(name: create.name, explicit: create.id, existing: existing)
        let enabled = create.enabled ?? true
        let status: ConnectorStatus = enabled ? .connected : .disabled
        switch create.connection {
        case .http(let url, let headers):
            return Connector(
                id: id,
                name: create.name,
                transport: .streamableHTTP,
                enabled: enabled,
                approval: create.approval ?? .changes,
                source: .managed,
                status: status,
                tools: [],
                url: url,
                headers: headers.keys.sorted().map { name in
                    ConnectorKeyPreview(
                        name: name,
                        preview: Self.preview(for: headers[name] ?? "")
                    )
                },
                createdAt: testDate(100),
                updatedAt: testDate(100)
            )
        case .stdio(let command, let args, let env):
            return Connector(
                id: id,
                name: create.name,
                transport: .stdio,
                enabled: enabled,
                approval: create.approval ?? .changes,
                source: .managed,
                status: status,
                tools: [],
                command: command,
                args: args,
                env: env.keys.sorted().map { name in
                    ConnectorKeyPreview(
                        name: name,
                        preview: Self.preview(for: env[name] ?? "")
                    )
                },
                createdAt: testDate(100),
                updatedAt: testDate(100)
            )
        }
    }

    private static func makeID(name: String, explicit: String?, existing: [Connector]) -> String {
        if let explicit {
            return explicit
        }
        let lowered = name.lowercased()
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789")
        let parts = lowered.components(separatedBy: allowed.inverted).filter { !$0.isEmpty }
        var base = parts.joined(separator: "-")
        if base.count > 20 {
            base = String(base.prefix(20))
        }
        if base.isEmpty {
            base = "connector"
        }
        let taken = Set(existing.map(\.id))
        var id = base
        var number = 2
        while taken.contains(id) {
            id = "\(base)-\(number)"
            number += 1
        }
        return id
    }

    private static func applying(_ patch: ConnectorPatch, to existing: Connector) -> Connector {
        let enabled = patch.enabled ?? existing.enabled
        let status: ConnectorStatus
        if !enabled {
            status = .disabled
        } else if !existing.enabled {
            status = .disconnected
        } else {
            status = existing.status
        }
        return Connector(
            id: existing.id,
            name: patch.name ?? existing.name,
            transport: existing.transport,
            enabled: enabled,
            approval: patch.approval ?? existing.approval,
            supportsApproval: existing.supportsApproval,
            source: existing.source,
            status: status,
            lastError: existing.lastError,
            tools: existing.tools,
            url: patch.url ?? existing.url,
            headers: Self.merged(patch.headers, into: existing.headers),
            command: patch.command ?? existing.command,
            args: patch.args ?? existing.args,
            env: Self.merged(patch.env, into: existing.env),
            createdAt: existing.createdAt,
            updatedAt: testDate(9999)
        )
    }

    private static func merged(
        _ values: ConnectorPatch.Values,
        into existing: [ConnectorKeyPreview]?
    ) -> [ConnectorKeyPreview]? {
        switch values {
        case .keep:
            return existing
        case .removeAll:
            return []
        case .merge(let entries):
            if entries.isEmpty {
                return existing
            }
            var order: [String] = []
            var previews: [String: String] = [:]
            for item in existing ?? [] {
                order.append(item.name)
                previews[item.name] = item.preview
            }
            for (name, value) in entries.sorted(by: { $0.key < $1.key }) {
                if let value {
                    if !order.contains(name) {
                        order.append(name)
                    }
                    previews[name] = Self.preview(for: value)
                } else {
                    previews.removeValue(forKey: name)
                    order.removeAll { $0 == name }
                }
            }
            return order.compactMap { name in
                guard let preview = previews[name] else {
                    return nil
                }
                return ConnectorKeyPreview(name: name, preview: preview)
            }
        }
    }

    private static func preview(for value: String) -> String {
        if value.count >= 16 {
            return "\(value.prefix(3))...\(value.suffix(4))"
        }
        return "..."
    }
}

extension FakeTapsService {
    func listConnectors() async throws -> ConnectorListing {
        try await connectors.listConnectors()
    }

    func createConnector(
        _ connector: ConnectorCreate,
        adminToken: String?
    ) async throws -> Connector {
        try await connectors.createConnector(connector, adminToken: adminToken)
    }

    func updateConnector(
        id: String,
        _ patch: ConnectorPatch,
        adminToken: String?
    ) async throws -> Connector {
        try await connectors.updateConnector(id: id, patch, adminToken: adminToken)
    }

    func deleteConnector(id: String, adminToken: String?) async throws {
        try await connectors.deleteConnector(id: id, adminToken: adminToken)
    }

    func refreshConnector(id: String, adminToken: String?) async throws -> Connector {
        try await connectors.refreshConnector(id: id, adminToken: adminToken)
    }
}
