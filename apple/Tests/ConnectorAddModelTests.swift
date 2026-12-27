import Foundation
import Testing
@testable import TapsCore

@MainActor
struct ConnectorAddModelTests {
    private func makeAddress() throws -> ServerAddress {
        try ServerAddress("http://connectors.test:8787")
    }

    private func makeManager(
        service: FakeTapsService,
        connectors: [Connector] = []
    ) async throws -> ConnectorsModel {
        service.connectors.setListing(ConnectorListing(
            connectors: connectors,
            canManageConnectors: true,
            requiresAdminToken: false,
            stdioConnectorsAllowed: false
        ))
        let model = ConnectorsModel(
            address: try makeAddress(),
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()
        return model
    }

    private func existingConnector(
        id: String = "one",
        name: String = "One",
        url: String = "https://example.com/mcp"
    ) -> Connector {
        Connector(
            id: id,
            name: name,
            transport: .streamableHTTP,
            enabled: true,
            source: .managed,
            status: .connected,
            url: url
        )
    }

    @Test func directInitAndChoosePrefillTargets() async throws {
        let service = FakeTapsService()
        let manager = try await makeManager(service: service)
        let github = try #require(ConnectorService.preset(id: "github"))
        let model = ConnectorAddModel(manager: manager)
        #expect(model.step == .choose)
        #expect(model.target == nil)

        model.choose(.preset(github))
        #expect(model.step == .details(.preset(github)))
        #expect(model.target == .preset(github))
        #expect(model.addressText == "https://api.githubcopilot.com/mcp/")
        #expect(model.nameText == "GitHub")
        #expect(model.keyText.isEmpty)
        #expect(model.preset?.id == "github")
        #expect(!model.isCustom)

        model.choose(.custom)
        #expect(model.step == .details(.custom))
        #expect(model.addressText.isEmpty)
        #expect(model.nameText.isEmpty)
        #expect(model.isCustom)
        #expect(model.preset == nil)

        let direct = ConnectorAddModel(manager: manager, target: .preset(github))
        #expect(direct.step == .details(.preset(github)))
        #expect(direct.addressText == github.url)
        #expect(direct.nameText == "GitHub")

        let custom = ConnectorAddModel(manager: manager, target: .custom)
        #expect(custom.step == .details(.custom))
        #expect(custom.addressText.isEmpty)
    }

    @Test func validationExplainsEveryProblem() async throws {
        let service = FakeTapsService()
        let manager = try await makeManager(service: service)
        let github = try #require(ConnectorService.preset(id: "github"))
        let model = ConnectorAddModel(manager: manager)
        model.choose(.preset(github))
        await model.connect()
        #expect(model.problem == "Enter the key.")
        #expect(service.connectors.createCalls.isEmpty)

        model.choose(.custom)
        await model.connect()
        #expect(model.problem == "Enter the address.")

        model.addressText = "ftp://example.com/mcp"
        let schemeProblem = model.validationProblem()
        #expect(schemeProblem == "Enter an http or https address.")

        model.addressText = "https:///mcp"
        let hostProblem = model.validationProblem()
        #expect(hostProblem == "Enter an address with a host.")

        model.addressText = "https://user:pass@example.com/mcp"
        let userProblem = model.validationProblem()
        #expect(userProblem == "Remove the user name and password from the address.")

        model.addressText = "https://example.com/mcp?x=1"
        let queryProblem = model.validationProblem()
        #expect(queryProblem == "Remove the query or fragment from the address.")

        model.addressText = "https://example.com/mcp#part"
        let fragmentProblem = model.validationProblem()
        #expect(fragmentProblem == "Remove the query or fragment from the address.")

        model.addressText = "https://example.com/mcp"
        model.keyText = "bad\nkey"
        let keyProblem = model.validationProblem()
        #expect(keyProblem == "The key must contain only printable ASCII characters.")

        model.keyText = ""
        model.nameText = String(repeating: "a", count: 101)
        let nameProblem = model.validationProblem()
        #expect(nameProblem == "Keep the name to 100 characters or fewer.")
        _ = model.validationProblem()
        #expect(service.connectors.createCalls.isEmpty)
    }

    @Test func presetConnectSendsBearerHeaderAndClearsKey() async throws {
        let service = FakeTapsService()
        let manager = try await makeManager(service: service)
        let github = try #require(ConnectorService.preset(id: "github"))
        let model = ConnectorAddModel(manager: manager)
        model.choose(.preset(github))
        model.keyText = "  Bearer secret-token  "
        await model.connect()
        let calls = service.connectors.createCalls
        #expect(calls.count == 1)
        #expect(calls.first?.connector == ConnectorCreate(
            name: "GitHub",
            enabled: true,
            connection: .http(
                url: "https://api.githubcopilot.com/mcp/",
                headers: ["Authorization": "Bearer secret-token"]
            )
        ))
        #expect(calls.first?.connector.id == nil)
        #expect(model.keyText.isEmpty)
        let createdResult = try #require(manager.connectors.first)
        #expect(model.step == .connected(createdResult))
        #expect(model.problem == nil)
    }

    @Test func customConnectDefaultsNameFromHostAndKeyIsOptional() async throws {
        let service = FakeTapsService()
        let manager = try await makeManager(service: service)
        let model = ConnectorAddModel(manager: manager)
        model.choose(.custom)
        model.addressText = "  https://mcp.example.com/mcp  "
        await model.connect()
        let calls = service.connectors.createCalls
        #expect(calls.count == 1)
        #expect(calls.first?.connector == ConnectorCreate(
            name: "mcp.example.com",
            enabled: true,
            connection: .http(url: "https://mcp.example.com/mcp", headers: [:])
        ))
        #expect(model.keyText.isEmpty)
        let createdResult = try #require(manager.connectors.first)
        #expect(model.step == .connected(createdResult))
    }

    @Test func customConnectSendsEnteredKey() async throws {
        let service = FakeTapsService()
        let manager = try await makeManager(service: service)
        let model = ConnectorAddModel(manager: manager)
        model.choose(.custom)
        model.addressText = "https://mcp.example.com/mcp"
        model.nameText = " My server "
        model.keyText = "Bearer my-key"
        await model.connect()
        let calls = service.connectors.createCalls
        #expect(calls.first?.connector == ConnectorCreate(
            name: "My server",
            enabled: true,
            connection: .http(
                url: "https://mcp.example.com/mcp",
                headers: ["Authorization": "Bearer my-key"]
            )
        ))
    }

    @Test func homeAssistantNeedsAnAddress() async throws {
        let service = FakeTapsService()
        let manager = try await makeManager(service: service)
        let home = try #require(ConnectorService.preset(id: "home-assistant"))
        let model = ConnectorAddModel(manager: manager)
        model.choose(.preset(home))
        model.keyText = "home-token"
        await model.connect()
        #expect(model.problem == "Enter the address.")
        #expect(service.connectors.createCalls.isEmpty)
        model.addressText = "http://homeassistant.local:8123/api/mcp"
        await model.connect()
        #expect(service.connectors.createCalls.count == 1)
        #expect(service.connectors.createCalls.first?.connector.name == "Home Assistant")
    }

    @Test func errorStatusGoesToNeedsAttentionAndRetryPatches() async throws {
        let service = FakeTapsService()
        let manager = try await makeManager(service: service)
        let github = try #require(ConnectorService.preset(id: "github"))
        let failed = Connector(
            id: "github",
            name: "GitHub",
            transport: .streamableHTTP,
            enabled: true,
            source: .managed,
            status: .error,
            lastError: "The connector refused the credentials.",
            url: "https://api.githubcopilot.com/mcp/",
            headers: [ConnectorKeyPreview(name: "Authorization", preview: "old...key")]
        )
        service.connectors.setCreateResult(failed)
        let model = ConnectorAddModel(manager: manager)
        model.choose(.preset(github))
        model.keyText = "old-key"
        await model.connect()
        #expect(model.step == .needsAttention(failed))
        #expect(model.keyText == "old-key")
        #expect(service.connectors.createCalls.count == 1)

        let corrected = Connector(
            id: "github",
            name: "GitHub",
            transport: .streamableHTTP,
            enabled: true,
            source: .managed,
            status: .connected,
            url: "https://mcp.example.com/mcp",
            headers: [ConnectorKeyPreview(name: "Authorization", preview: "new...key")]
        )
        service.connectors.setUpdateResult(corrected)
        model.addressText = "https://mcp.example.com/mcp"
        model.keyText = "corrected-key"
        await model.connect()
        #expect(service.connectors.createCalls.count == 1)
        #expect(service.connectors.updateCalls == [
            ConnectorUpdateCall(
                id: "github",
                patch: ConnectorPatch(
                    url: "https://mcp.example.com/mcp",
                    headers: .merge(["Authorization": "Bearer corrected-key"])
                ),
                adminToken: nil
            ),
        ])
        #expect(model.step == .connected(corrected))
        #expect(model.keyText.isEmpty)
    }

    @Test func tryingAgainWithoutChangesAsksTheServerToCheck() async throws {
        let service = FakeTapsService()
        let manager = try await makeManager(service: service)
        let waiting = Connector(
            id: "own",
            name: "Own",
            transport: .streamableHTTP,
            enabled: true,
            source: .managed,
            status: .disconnected,
            url: "https://example.com/mcp"
        )
        service.connectors.setCreateResult(waiting)
        let model = ConnectorAddModel(manager: manager, target: .custom)
        model.addressText = "https://example.com/mcp"
        await model.connect()
        #expect(model.step == .needsAttention(waiting))

        let working = existingConnector(id: "own", name: "Own")
        service.connectors.setRefreshResult(working)
        await model.connect()
        #expect(model.step == .connected(working))
        #expect(service.connectors.updateCalls.isEmpty)
        #expect(service.connectors.refreshCalls.count == 1)
    }

    @Test func retryNeedsKeyAgainWhenOriginChanges() async throws {
        let service = FakeTapsService()
        let manager = try await makeManager(service: service)
        let failed = Connector(
            id: "one",
            name: "One",
            transport: .streamableHTTP,
            enabled: true,
            source: .managed,
            status: .error,
            lastError: "The connector refused the credentials.",
            url: "https://example.com/mcp",
            headers: [ConnectorKeyPreview(name: "Authorization", preview: "old...key")]
        )
        service.connectors.setCreateResult(failed)
        let model = ConnectorAddModel(manager: manager, target: .custom)
        model.addressText = "https://example.com/mcp"
        model.keyText = "old-key"
        await model.connect()
        #expect(model.step == .needsAttention(failed))

        model.addressText = "https://new.example.com/mcp"
        model.keyText = ""
        await model.connect()
        #expect(model.problem == "Enter the key again when you change the server.")
        #expect(service.connectors.updateCalls.isEmpty)
        #expect(service.connectors.createCalls.count == 1)
    }

    @Test func lostCreateAdoptsTheOneNewConnectorWithTheSameAddress() async throws {
        let service = FakeTapsService()
        let existing = existingConnector()
        let manager = try await makeManager(service: service, connectors: [existing])
        service.connectors.setCreateErrorAfterSaving(.unreachable(.timedOut))
        let model = ConnectorAddModel(manager: manager)
        model.choose(.custom)
        model.addressText = "https://new.example.com/mcp"
        model.keyText = "new-key"
        await model.connect()
        #expect(service.connectors.createCalls.count == 1)
        let adopted = try #require(manager.connectors.first { $0.id != "one" })
        #expect(adopted.url == "https://new.example.com/mcp")
        #expect(model.step == .connected(adopted))
        #expect(model.keyText.isEmpty)
        #expect(model.problem == nil)
        #expect(manager.problem == nil)
    }

    @Test func failedCreateReturnsToDetailsWithProblem() async throws {
        let service = FakeTapsService()
        let manager = try await makeManager(service: service)
        service.connectors.setCreateError(.server(
            status: 500,
            code: "internal_error",
            message: "Busy now."
        ))
        let model = ConnectorAddModel(manager: manager)
        model.choose(.custom)
        model.addressText = "https://example.com/mcp"
        await model.connect()
        #expect(model.step == .details(.custom))
        #expect(model.problem == "Busy now.")
        #expect(model.keyText.isEmpty)
    }

    @Test func cancelClearsTheKeyAndIgnoresTheLateAnswer() async throws {
        let service = FakeTapsService()
        let manager = try await makeManager(service: service)
        let gate = AsyncGate()
        service.connectors.setWriteGate(gate)
        let github = try #require(ConnectorService.preset(id: "github"))
        let model = ConnectorAddModel(manager: manager)
        model.choose(.preset(github))
        model.keyText = "secret-token"
        let task = Task {
            await model.connect()
        }
        await waitUntil {
            model.isConnecting && service.connectors.createCalls.count == 1
        }
        model.cancel()
        let stepAfterCancel = model.step
        #expect(model.keyText.isEmpty)
        gate.open()
        await task.value
        #expect(model.step == stepAfterCancel)
    }

    @Test func resetReturnsToChooseAndClearsFields() async throws {
        let service = FakeTapsService()
        let manager = try await makeManager(service: service)
        let github = try #require(ConnectorService.preset(id: "github"))
        let model = ConnectorAddModel(manager: manager)
        model.choose(.preset(github))
        model.keyText = "secret-token"
        model.addressText = "not a url"
        let problem = model.validationProblem()
        #expect(problem != nil)
        model.reset()
        #expect(model.step == .choose)
        #expect(model.target == nil)
        #expect(model.keyText.isEmpty)
        #expect(model.addressText.isEmpty)
        #expect(model.nameText.isEmpty)
        #expect(model.problem == nil)
        #expect(!model.isFinished)
    }

    @Test func backFromDetailsClearsKeyAndReturnsToChoose() async throws {
        let service = FakeTapsService()
        let manager = try await makeManager(service: service)
        let github = try #require(ConnectorService.preset(id: "github"))
        let model = ConnectorAddModel(manager: manager)
        model.choose(.preset(github))
        model.keyText = "secret-token"
        let handled = model.back()
        #expect(handled)
        #expect(model.step == .choose)
        #expect(model.keyText.isEmpty)
        #expect(model.target == nil)
        let atRoot = model.back()
        #expect(!atRoot)
    }

    @Test func keepAndRemoveFromNeedsAttention() async throws {
        let service = FakeTapsService()
        let manager = try await makeManager(service: service)
        let failed = Connector(
            id: "github",
            name: "GitHub",
            transport: .streamableHTTP,
            enabled: true,
            source: .managed,
            status: .error,
            lastError: "The connector refused the credentials.",
            url: "https://api.githubcopilot.com/mcp/",
            headers: [ConnectorKeyPreview(name: "Authorization", preview: "old...key")]
        )
        service.connectors.setCreateResult(failed)
        let model = ConnectorAddModel(manager: manager, target: .custom)
        model.addressText = "https://api.githubcopilot.com/mcp/"
        model.keyText = "old-key"
        await model.connect()
        #expect(model.step == .needsAttention(failed))
        model.keep()
        #expect(model.isFinished)
        #expect(model.keyText.isEmpty)
        #expect(service.connectors.deleteCalls.isEmpty)
        #expect(manager.connectors.contains(failed))

        let removeService = FakeTapsService()
        let removeManager = try await makeManager(service: removeService)
        removeService.connectors.setCreateResult(failed)
        let removeModel = ConnectorAddModel(
            manager: removeManager,
            target: .custom
        )
        removeModel.addressText = "https://api.githubcopilot.com/mcp/"
        removeModel.keyText = "old-key"
        await removeModel.connect()
        let removed = await removeModel.remove()
        #expect(removed)
        #expect(removeModel.isFinished)
        #expect(removeModel.keyText.isEmpty)
        #expect(removeService.connectors.deleteCalls == [
            ConnectorDeleteCall(id: "github", adminToken: nil),
        ])
    }
}
