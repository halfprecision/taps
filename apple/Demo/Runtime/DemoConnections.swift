import Foundation
import TapsCore

enum DemoConnections {
    static func approvalChangeNeedsConfirmation(
        from: ConnectorApprovalMode,
        to: ConnectorApprovalMode
    ) -> Bool {
        to == .never && from != .never
    }

    static func addressProblem(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "Enter the address."
        }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return "Enter an http or https address."
        }
        guard let host = components.host, !host.isEmpty else {
            return "Enter an address with a host."
        }
        if components.user != nil || components.password != nil {
            return "Remove the user name and password from the address."
        }
        if trimmed.contains("?") || trimmed.contains("#") {
            return "Remove the query or fragment from the address."
        }
        return nil
    }

    static func maskedPreview(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 4 {
            return "••••"
        }
        return "••••" + String(trimmed.suffix(4))
    }
}

extension DemoService {
    func listConnectors() async throws -> ConnectorListing {
        try await warmUp()
        try ensureOnline()
        return ConnectorListing(
            connectors: connectors,
            canManageConnectors: true,
            requiresAdminToken: false,
            stdioConnectorsAllowed: false
        )
    }

    func createConnector(
        _ connector: ConnectorCreate,
        adminToken: String?
    ) async throws -> Connector {
        try await warmUp()
        try ensureOnline()
        let name = connector.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw serverError(status: 400, code: "invalid_request", message: "Enter a name.")
        }
        guard name.count <= 100 else {
            throw serverError(
                status: 400,
                code: "invalid_request",
                message: "Keep the name to 100 characters or fewer."
            )
        }
        let url: String
        var previews: [ConnectorKeyPreview] = []
        switch connector.connection {
        case .http(let address, let headers):
            if let problem = DemoConnections.addressProblem(address) {
                throw serverError(status: 400, code: "invalid_request", message: problem)
            }
            url = address.trimmingCharacters(in: .whitespacesAndNewlines)
            previews = headers
                .sorted { $0.key < $1.key }
                .map { key, value in
                    ConnectorKeyPreview(
                        name: key,
                        preview: DemoConnections.maskedPreview(value)
                    )
                }
        case .stdio:
            throw serverError(
                status: 400,
                code: "unsupported",
                message: "This demo connects with an address only."
            )
        }
        if let approval = connector.approval, approval.isUnknown {
            throw serverError(status: 400, code: "invalid_request", message: "Choose an approval setting.")
        }
        let now = await clock.now()
        let id = "conn-new-\(nextConnectorID)"
        nextConnectorID += 1
        let created = Connector(
            id: id,
            name: name,
            transport: .streamableHTTP,
            enabled: connector.enabled ?? true,
            approval: connector.approval ?? .changes,
            supportsApproval: true,
            source: .managed,
            status: .connected,
            lastError: nil,
            tools: [
                ConnectorTool(
                    name: "lookup",
                    description: "Look up items from this connector.",
                    offeredAs: "\(id)_lookup",
                    access: "read"
                ),
            ],
            url: url,
            headers: previews,
            command: nil,
            args: nil,
            env: nil,
            createdAt: now,
            updatedAt: now
        )
        connectors.append(created)
        return created
    }

    func updateConnector(
        id: String,
        _ patch: ConnectorPatch,
        adminToken: String?
    ) async throws -> Connector {
        try await warmUp()
        try ensureOnline()
        guard let index = connectors.firstIndex(where: { $0.id == id }) else {
            throw serverError(status: 404, code: "not_found", message: "That connector no longer exists.")
        }
        let current = connectors[index]
        if current.source == .config && !patch.isApprovalOnly {
            throw serverError(
                status: 403,
                code: "forbidden",
                message: "This connector is set in the server's configuration and can only be changed there."
            )
        }
        if patch.approval != nil && !current.supportsApproval {
            throw serverError(
                status: 409,
                code: "approval_unsupported",
                message: "This server can't ask before using a connector yet."
            )
        }
        if let approval = patch.approval, approval.isUnknown {
            throw serverError(status: 400, code: "invalid_request", message: "Choose an approval setting.")
        }
        let newName: String
        if let name = patch.name {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw serverError(status: 400, code: "invalid_request", message: "Enter a name.")
            }
            guard trimmed.count <= 100 else {
                throw serverError(
                    status: 400,
                    code: "invalid_request",
                    message: "Keep the name to 100 characters or fewer."
                )
            }
            newName = trimmed
        } else {
            newName = current.name
        }
        let newURL: String?
        if let url = patch.url {
            if let problem = DemoConnections.addressProblem(url) {
                throw serverError(status: 400, code: "invalid_request", message: problem)
            }
            newURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            newURL = current.url
        }
        let newHeaders = Self.applyValuePatch(
            patch.headers,
            existing: current.headers ?? []
        )
        let newEnv = Self.applyValuePatch(
            patch.env,
            existing: current.env ?? []
        )
        let now = await clock.now()
        let urlChanged = newURL != current.url
        let updated = Connector(
            id: current.id,
            name: newName,
            transport: current.transport,
            enabled: patch.enabled ?? current.enabled,
            approval: patch.approval ?? current.approval,
            supportsApproval: current.supportsApproval,
            source: current.source,
            status: urlChanged ? .connected : current.status,
            lastError: urlChanged ? nil : current.lastError,
            tools: current.tools,
            url: newURL,
            headers: newHeaders,
            command: patch.command ?? current.command,
            args: patch.args ?? current.args,
            env: newEnv,
            createdAt: current.createdAt,
            updatedAt: now
        )
        connectors[index] = updated
        return updated
    }

    func deleteConnector(id: String, adminToken: String?) async throws {
        try await warmUp()
        try ensureOnline()
        guard let index = connectors.firstIndex(where: { $0.id == id }) else {
            throw serverError(status: 404, code: "not_found", message: "That connector no longer exists.")
        }
        let current = connectors[index]
        if current.source == .config {
            throw serverError(
                status: 403,
                code: "forbidden",
                message: "This connector is set in the server's configuration and can only be changed there."
            )
        }
        connectors.remove(at: index)
    }

    func refreshConnector(id: String, adminToken: String?) async throws -> Connector {
        try await warmUp()
        try ensureOnline()
        guard let index = connectors.firstIndex(where: { $0.id == id }) else {
            throw serverError(status: 404, code: "not_found", message: "That connector no longer exists.")
        }
        let current = connectors[index]
        let now = await clock.now()
        let status: ConnectorStatus
        let errorText: String?
        if current.status == .error || current.id == "stock-room" {
            status = .error
            let trimmed = current.lastError?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            errorText = trimmed.isEmpty ? "Connection timed out" : trimmed
        } else {
            status = .connected
            errorText = nil
        }
        let refreshed = Connector(
            id: current.id,
            name: current.name,
            transport: current.transport,
            enabled: current.enabled,
            approval: current.approval,
            supportsApproval: current.supportsApproval,
            source: current.source,
            status: status,
            lastError: errorText,
            tools: current.tools,
            url: current.url,
            headers: current.headers,
            command: current.command,
            args: current.args,
            env: current.env,
            createdAt: current.createdAt,
            updatedAt: now
        )
        connectors[index] = refreshed
        return refreshed
    }

    func providers() async throws -> [Provider] {
        try await warmUp()
        try ensureOnline()
        return [provider]
    }

    func providerListing() async throws -> ProviderListing {
        try await warmUp()
        try ensureOnline()
        return ProviderListing(
            providers: [provider],
            canManageProviders: false,
            requiresAdminToken: false,
            commandProviders: [],
            supportsManagement: false,
            presets: [],
            supportsSetup: false
        )
    }

    func detectedProviders() async throws -> [DetectedProvider] {
        try await warmUp()
        try ensureOnline()
        return []
    }

    func checkProvider(
        _ check: ProviderCheck,
        adminToken: String?
    ) async throws -> ProviderCheckReply {
        try await warmUp()
        try ensureOnline()
        if check.providerId == provider.id || check.kind == provider.kind {
            return .passed(
                ProviderCheckResult(
                    keyVerified: true,
                    replied: true,
                    models: [
                        ProviderModelInfo(id: DemoSeed.modelID, name: DemoSeed.modelName),
                    ],
                    suggestedModel: DemoSeed.modelID
                )
            )
        }
        return .refused(
            code: "provider_unreachable",
            message: "This demo has one local provider."
        )
    }

    func createProvider(
        _ provider: ProviderCreate,
        adminToken: String?
    ) async throws -> Provider {
        try ensureOnline()
        throw DemoServiceError.unsupported("Provider settings are not part of this demo.")
    }

    func updateProvider(
        id: String,
        _ patch: ProviderPatch,
        adminToken: String?
    ) async throws -> Provider {
        try ensureOnline()
        throw DemoServiceError.unsupported("Provider settings are not part of this demo.")
    }

    func deleteProvider(id: String, adminToken: String?) async throws {
        try ensureOnline()
        throw DemoServiceError.unsupported("Provider settings are not part of this demo.")
    }

    func webSearchSettings(adminToken: String?) async throws -> WebSearchConfigResponse {
        try await warmUp()
        try ensureOnline()
        return WebSearchConfigResponse(search: webSearchStatus)
    }

    func updateWebSearchSettings(
        _ patch: WebSearchSettingsPatch,
        adminToken: String?
    ) async throws -> WebSearchConfigResponse {
        try await warmUp()
        try ensureOnline()
        let selected = patch.provider ?? webSearchStatus.configuredProvider
        webSearchStatus = WebSearchStatus(
            activeProvider: selected,
            configuredProvider: selected,
            provider: selected,
            canManage: webSearchStatus.canManage,
            requiresAdminToken: webSearchStatus.requiresAdminToken
        )
        return WebSearchConfigResponse(search: webSearchStatus)
    }

    private static func applyValuePatch(
        _ values: ConnectorPatch.Values,
        existing: [ConnectorKeyPreview]
    ) -> [ConnectorKeyPreview] {
        switch values {
        case .keep:
            return existing
        case .removeAll:
            return []
        case .merge(let entries):
            var byName: [String: String] = [:]
            for item in existing {
                byName[item.name] = item.preview
            }
            for (key, value) in entries {
                if let value {
                    byName[key] = DemoConnections.maskedPreview(value)
                } else {
                    byName.removeValue(forKey: key)
                }
            }
            return byName
                .map { ConnectorKeyPreview(name: $0.key, preview: $0.value) }
                .sorted { $0.name < $1.name }
        }
    }
}
