import Foundation
import Testing
@testable import TapsCore

@MainActor
struct ConnectorsModelTests {
    private func makeAddress() throws -> ServerAddress {
        try ServerAddress("http://connectors.test:8787")
    }

    private func fixtureConnector(
        id: String = "one",
        name: String = "One",
        source: ConnectorSource = .managed,
        status: ConnectorStatus = .connected,
        tools: [ConnectorTool] = [],
        approval: ConnectorApprovalMode? = nil
    ) -> Connector {
        Connector(
            id: id,
            name: name,
            transport: .streamableHTTP,
            enabled: true,
            approval: approval ?? .changes,
            supportsApproval: approval != nil,
            source: source,
            status: status,
            tools: tools
        )
    }

    private func makeListing(
        connectors: [Connector] = [],
        canManage: Bool = true,
        requiresToken: Bool = false,
        stdio: Bool = false
    ) -> ConnectorListing {
        ConnectorListing(
            connectors: connectors,
            canManageConnectors: canManage,
            requiresAdminToken: requiresToken,
            stdioConnectorsAllowed: stdio
        )
    }

    private func makeHTTPCreate(
        name: String = "New Connector",
        id: String? = nil,
        headers: [String: String] = [:]
    ) -> ConnectorCreate {
        ConnectorCreate(
            name: name,
            id: id,
            enabled: true,
            connection: .http(url: "https://example.com/mcp", headers: headers)
        )
    }

    @Test func loadBuildsStateAndFlags() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let managed = fixtureConnector(id: "managed", name: "Managed")
        let config = fixtureConnector(id: "config", name: "Config", source: .config)
        service.connectors.setListing(makeListing(
            connectors: [config, managed],
            canManage: true,
            requiresToken: true,
            stdio: true
        ))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        #expect(model.connectors.isEmpty)
        #expect(!model.canManage)
        #expect(!model.requiresAdminToken)
        #expect(!model.stdioAllowed)
        #expect(!model.canEdit(managed))

        await model.load()
        #expect(!model.isLoading)
        #expect(model.loadProblem == nil)
        #expect(model.problem == nil)
        #expect(model.needsAdminToken)
        #expect(model.connectors == [config, managed])
        #expect(model.canManage)
        #expect(model.requiresAdminToken)
        #expect(model.stdioAllowed)
        #expect(model.canEdit(managed))
        #expect(!model.canEdit(config))
        #expect(!model.isRefreshing(id: "managed"))
        #expect(service.connectors.listCalls == 1)
    }

    @Test func loadSetsNeedsAdminTokenFromStoredToken() async throws {
        let address = try makeAddress()
        let listing = makeListing(requiresToken: true)
        let cases: [(String?, Bool)] = [
            (nil, true),
            ("   ", true),
            ("stored-token", false),
        ]
        for (stored, expected) in cases {
            let service = FakeTapsService()
            service.connectors.setListing(listing)
            let tokenStore = MemoryAdminTokenStore()
            if let stored {
                tokenStore.save(stored, for: address)
            }
            let model = ConnectorsModel(
                address: address,
                service: service,
                tokenStore: tokenStore
            )
            await model.load()
            #expect(model.needsAdminToken == expected)
        }

        let openService = FakeTapsService()
        openService.connectors.setListing(makeListing(requiresToken: false))
        let openModel = ConnectorsModel(
            address: address,
            service: openService,
            tokenStore: MemoryAdminTokenStore()
        )
        await openModel.load()
        #expect(!openModel.needsAdminToken)
    }

    @Test func loadFailureKeepsOldListingAndUsesProblemTexts() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let one = fixtureConnector()
        let initial = makeListing(connectors: [one], stdio: true)
        service.connectors.setListing(initial)
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()

        service.connectors.setListError(.server(
            status: 404,
            code: "not_found",
            message: "Gone."
        ))
        await model.load()
        #expect(model.listing == initial)
        #expect(model.loadProblem == "This server doesn't support connectors yet.")
        #expect(model.problem == nil)

        service.connectors.setListError(.server(
            status: 500,
            code: "internal_error",
            message: "Busy now."
        ))
        await model.load()
        #expect(model.listing == initial)
        #expect(model.loadProblem == "Busy now.")

        service.connectors.setListError(.server(
            status: 500,
            code: "internal_error",
            message: "  "
        ))
        await model.load()
        #expect(model.loadProblem == "The server had a problem. Try again in a moment.")

        service.connectors.setListError(.unreachable(.notConnectedToInternet))
        await model.load()
        #expect(model.loadProblem == "You're offline. Taps will be here when you're back.")

        service.connectors.setListError(.unreachable(.cannotConnectToHost))
        await model.load()
        #expect(model.loadProblem == "Can't reach the server. Check that it is running and that this device is on the same network.")

        service.connectors.setListError(nil)
        await model.load()
        #expect(model.loadProblem == nil)
        #expect(model.listing == initial)
    }

    @Test func supersededLoadKeepsNewerResult() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let old = makeListing(connectors: [fixtureConnector(id: "old", name: "Old")])
        let new = makeListing(connectors: [fixtureConnector(id: "new", name: "New")])
        service.connectors.enqueueListing(.success(old))
        let gate = AsyncGate()
        service.connectors.setListGate(gate)
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        let slow = Task {
            await model.load()
        }
        await waitUntil { service.connectors.listCalls == 1 && model.isLoading }
        service.connectors.setListGate(nil)
        service.connectors.enqueueListing(.success(new))
        await model.load()
        #expect(model.connectors.map(\.id) == ["new"])
        #expect(!model.isLoading)
        gate.open()
        await slow.value
        #expect(model.connectors.map(\.id) == ["new"])
        #expect(model.loadProblem == nil)
        #expect(!model.isLoading)
    }

    @Test func supersededLoadFailureDoesNotSetLoadProblem() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let new = makeListing(connectors: [fixtureConnector(id: "new", name: "New")])
        service.connectors.enqueueListing(.failure(.server(
            status: 500,
            code: "internal_error",
            message: "Old failed."
        )))
        let gate = AsyncGate()
        service.connectors.setListGate(gate)
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        let slow = Task {
            await model.load()
        }
        await waitUntil { service.connectors.listCalls == 1 && model.isLoading }
        service.connectors.setListGate(nil)
        service.connectors.enqueueListing(.success(new))
        await model.load()
        #expect(model.connectors.map(\.id) == ["new"])
        gate.open()
        await slow.value
        #expect(model.connectors.map(\.id) == ["new"])
        #expect(model.loadProblem == nil)
        #expect(!model.isLoading)
    }

    @Test func cancelledLoadOnlyStopsLoading() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let gate = AsyncGate()
        service.connectors.setListGate(gate)
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        let task = Task {
            await model.load()
        }
        await waitUntil { model.isLoading }
        task.cancel()
        gate.open()
        await task.value
        #expect(!model.isLoading)
        #expect(model.listing == nil)
        #expect(model.loadProblem == nil)
        #expect(model.problem == nil)
    }

    @Test func createUpdateDeleteAndRefreshUpdateTheListing() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let one = fixtureConnector(id: "one", name: "One")
        let two = fixtureConnector(id: "two", name: "Two", status: .disconnected)
        service.connectors.setListing(makeListing(connectors: [one, two]))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()
        #expect(service.connectors.listCalls == 1)

        let create = makeHTTPCreate(name: "Three", id: "three")
        let createdResult = await model.create(create)
        let created = try #require(createdResult)
        #expect(created.id == "three")
        #expect(model.connectors.map(\.id) == ["one", "two", "three"])
        #expect(service.connectors.createCalls == [
            ConnectorCreateCall(connector: create, adminToken: nil),
        ])
        #expect(service.connectors.listCalls == 2)

        let updatedResult = await model.update(one, ConnectorPatch(name: "Renamed"))
        let updated = try #require(updatedResult)
        #expect(updated.name == "Renamed")
        #expect(model.connectors.first { $0.id == "one" }?.name == "Renamed")
        #expect(model.connectors.map(\.id) == ["one", "two", "three"])
        #expect(service.connectors.updateCalls == [
            ConnectorUpdateCall(
                id: "one",
                patch: ConnectorPatch(name: "Renamed"),
                adminToken: nil
            ),
        ])
        #expect(service.connectors.listCalls == 3)

        let refreshedResult = await model.refresh(two)
        let refreshed = try #require(refreshedResult)
        #expect(refreshed.id == "two")
        #expect(refreshed.status == .connected)
        #expect(model.connectors.first { $0.id == "two" }?.status == .connected)
        #expect(service.connectors.refreshCalls == [
            ConnectorRefreshCall(id: "two", adminToken: nil),
        ])
        #expect(service.connectors.listCalls == 4)

        let deleted = await model.delete(created)
        #expect(deleted)
        #expect(model.connectors.map(\.id) == ["one", "two"])
        #expect(service.connectors.deleteCalls == [
            ConnectorDeleteCall(id: "three", adminToken: nil),
        ])
        #expect(service.connectors.listCalls == 5)
        #expect(model.problem == nil)
        #expect(!model.isWorking)
        #expect(model.refreshingIDs.isEmpty)
    }

    @Test func createReplacesExistingConnector() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let one = fixtureConnector(id: "one", name: "One")
        let two = fixtureConnector(id: "two", name: "Two")
        service.connectors.setListing(makeListing(connectors: [one, two]))
        let replacement = fixtureConnector(id: "one", name: "Replaced")
        service.connectors.setCreateResult(replacement)
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()

        let result = await model.create(makeHTTPCreate(name: "Ignored", id: "one"))
        #expect(result == replacement)
        #expect(model.connectors.map(\.id) == ["one", "two"])
        #expect(model.connectors.first?.name == "Replaced")
    }

    @Test func updateAndRefreshDoNotAddUnlistedConnectors() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let one = fixtureConnector(id: "one", name: "One")
        let ghost = fixtureConnector(id: "ghost", name: "Ghost")
        service.connectors.setListing(makeListing(connectors: [one]))
        service.connectors.setUpdateResult(ghost)
        service.connectors.setRefreshResult(ghost)
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()

        let updated = await model.update(ghost, ConnectorPatch(name: "Changed"))
        #expect(updated == ghost)
        #expect(model.connectors.map(\.id) == ["one"])

        let refreshed = await model.refresh(ghost)
        #expect(refreshed == ghost)
        #expect(model.connectors.map(\.id) == ["one"])
    }

    @Test func successfulWriteWithErrorStatusIsNotAProblem() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let one = fixtureConnector(id: "one", name: "One")
        service.connectors.setListing(makeListing(connectors: [one]))
        let errored = fixtureConnector(id: "bad", name: "Bad", status: .error)
        service.connectors.setCreateResult(errored)
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()

        let result = await model.create(makeHTTPCreate(name: "Bad", id: "bad"))
        #expect(result == errored)
        #expect(model.problem == nil)
        #expect(model.loadProblem == nil)
        #expect(model.connectors.contains(errored))
    }

    @Test func writeResultReturnedWhenReloadFails() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let one = fixtureConnector(id: "one", name: "One")
        service.connectors.setListing(makeListing(connectors: [one]))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()

        service.connectors.setListError(.server(
            status: 500,
            code: "internal_error",
            message: "List broke."
        ))
        let result = await model.create(makeHTTPCreate(name: "Two", id: "two"))
        let created = try #require(result)
        #expect(created.id == "two")
        #expect(model.problem == nil)
        #expect(model.loadProblem == "List broke.")
        #expect(model.connectors.map(\.id) == ["one", "two"])
        #expect(service.connectors.listCalls == 2)
    }

    @Test func emptyPatchReturnsConnectorWithoutRequest() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let one = fixtureConnector(id: "one", name: "One")
        service.connectors.setListing(makeListing(connectors: [one]))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()

        let result = await model.update(one, ConnectorPatch())
        #expect(result == one)
        #expect(service.connectors.updateCalls.isEmpty)
        #expect(service.connectors.listCalls == 1)
        #expect(model.problem == nil)
    }

    @Test func nilListingStaysNilUntilReload() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let gate = AsyncGate()
        service.connectors.setListGate(gate)
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        let task = Task {
            await model.create(makeHTTPCreate(name: "First", id: "first"))
        }
        await waitUntil { model.isLoading && service.connectors.createCalls.count == 1 }
        #expect(model.listing == nil)
        #expect(model.problem == nil)
        gate.open()
        let result = await task.value
        #expect(result?.id == "first")
        #expect(model.listing?.connectors.map(\.id) == ["first"])
    }

    @Test func sharedWorkingFlagBlocksOtherWrites() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let one = fixtureConnector(id: "one", name: "One")
        service.connectors.setListing(makeListing(connectors: [one]))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()
        let gate = AsyncGate()
        service.connectors.setWriteGate(gate)

        let task = Task {
            await model.create(makeHTTPCreate(name: "Gated", id: "gated"))
        }
        await waitUntil { model.isWorking && service.connectors.createCalls.count == 1 }
        #expect(model.isWorking)

        let secondCreate = await model.create(makeHTTPCreate(name: "Other", id: "other"))
        let updated = await model.update(one, ConnectorPatch(name: "Changed"))
        let deleted = await model.delete(one)
        #expect(secondCreate == nil)
        #expect(updated == nil)
        #expect(!deleted)
        #expect(service.connectors.createCalls.count == 1)
        #expect(service.connectors.updateCalls.isEmpty)
        #expect(service.connectors.deleteCalls.isEmpty)

        gate.open()
        let created = await task.value
        #expect(created != nil)
        #expect(!model.isWorking)
    }

    @Test func refreshGuardIsPerConnector() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let one = fixtureConnector(id: "one", name: "One")
        let two = fixtureConnector(id: "two", name: "Two")
        service.connectors.setListing(makeListing(connectors: [one, two]))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()
        let gate = AsyncGate()
        service.connectors.setWriteGate(gate)

        let first = Task {
            await model.refresh(one)
        }
        await waitUntil {
            service.connectors.refreshCalls.count == 1 && model.isRefreshing(id: "one")
        }
        #expect(model.isRefreshing(id: "one"))
        #expect(!model.isRefreshing(id: "two"))
        let duplicate = await model.refresh(one)
        #expect(duplicate == nil)
        #expect(service.connectors.refreshCalls.count == 1)
        #expect(model.problem == nil)

        let second = Task {
            await model.refresh(two)
        }
        await waitUntil {
            service.connectors.refreshCalls.count == 2 && model.isRefreshing(id: "two")
        }
        #expect(model.isRefreshing(id: "one"))
        #expect(model.refreshingIDs == Set(["one", "two"]))

        gate.open()
        let firstResult = await first.value
        let secondResult = await second.value
        #expect(firstResult != nil)
        #expect(secondResult != nil)
        #expect(model.refreshingIDs.isEmpty)
        #expect(!model.isRefreshing(id: "one"))
        #expect(!model.isRefreshing(id: "two"))
    }

    @Test func readOnlyServerRefusesAllWritesWithoutRequests() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let one = fixtureConnector(id: "one", name: "One")
        service.connectors.setListing(makeListing(
            connectors: [one],
            canManage: false,
            requiresToken: false
        ))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()

        let created = await model.create(makeHTTPCreate())
        #expect(created == nil)
        #expect(model.problem == "Connector settings are read-only on this server.")

        let updated = await model.update(one, ConnectorPatch(name: "New"))
        #expect(updated == nil)
        #expect(model.problem == "Connector settings are read-only on this server.")

        let deleted = await model.delete(one)
        #expect(!deleted)
        #expect(model.problem == "Connector settings are read-only on this server.")

        let refreshed = await model.refresh(one)
        #expect(refreshed == nil)
        #expect(model.problem == "Connector settings are read-only on this server.")

        #expect(service.connectors.createCalls.isEmpty)
        #expect(service.connectors.updateCalls.isEmpty)
        #expect(service.connectors.deleteCalls.isEmpty)
        #expect(service.connectors.refreshCalls.isEmpty)
        #expect(service.connectors.listCalls == 1)
    }

    @Test func configConnectorRefusedForUpdateAndDeleteButNotRefresh() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let config = fixtureConnector(id: "config", name: "Config", source: .config)
        let one = fixtureConnector(id: "one", name: "One")
        service.connectors.setListing(makeListing(connectors: [config, one]))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()

        let updated = await model.update(config, ConnectorPatch(name: "New"))
        #expect(updated == nil)
        #expect(model.problem == "This connector is set in the server's configuration and can only be changed there.")

        let deleted = await model.delete(config)
        #expect(!deleted)
        #expect(model.problem == "This connector is set in the server's configuration and can only be changed there.")
        #expect(service.connectors.updateCalls.isEmpty)
        #expect(service.connectors.deleteCalls.isEmpty)

        let refreshed = await model.refresh(config)
        #expect(refreshed?.id == "config")
        #expect(service.connectors.refreshCalls == [
            ConnectorRefreshCall(id: "config", adminToken: nil),
        ])
        #expect(model.problem == nil)
        #expect(service.connectors.listCalls == 2)
    }

    @Test func setApprovalUpdatesManagedAndConfigConnectors() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let managed = fixtureConnector(
            id: "one",
            name: "One",
            approval: .changes
        )
        let config = fixtureConnector(
            id: "config",
            name: "Config",
            source: .config,
            approval: .changes
        )
        service.connectors.setListing(makeListing(connectors: [managed, config]))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()

        let updated = await model.setApproval(id: "one", mode: .always)
        #expect(updated?.approval == .always)
        #expect(model.connectors.first { $0.id == "one" }?.approval == .always)
        #expect(service.connectors.updateCalls == [
            ConnectorUpdateCall(
                id: "one",
                patch: ConnectorPatch(approval: .always),
                adminToken: nil
            ),
        ])

        let configUpdated = await model.setApproval(id: "config", mode: .never)
        #expect(configUpdated?.approval == .never)
        #expect(service.connectors.updateCalls.last == ConnectorUpdateCall(
            id: "config",
            patch: ConnectorPatch(approval: .never),
            adminToken: nil
        ))
        #expect(model.problem == nil)
    }

    @Test func setApprovalShowsWhatTheServerReturned() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let one = fixtureConnector(id: "one", name: "One", approval: .changes)
        service.connectors.setListing(makeListing(connectors: [one]))
        let serverAnswer = fixtureConnector(id: "one", name: "One", approval: .never)
        service.connectors.setUpdateResult(serverAnswer)
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()

        let result = await model.setApproval(id: "one", mode: .always)
        #expect(service.connectors.updateCalls.first?.patch == ConnectorPatch(approval: .always))
        #expect(result?.approval == .never)
        #expect(model.connectors.first?.approval == .never)
    }

    @Test func setApprovalRefusesUnsupportedAndUnknownWithoutRequest() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let oldServer = fixtureConnector(id: "old", name: "Old", approval: nil)
        let known = fixtureConnector(id: "new", name: "New", approval: .changes)
        service.connectors.setListing(makeListing(connectors: [oldServer, known]))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()

        let refused = await model.setApproval(id: "old", mode: .always)
        #expect(refused == nil)
        #expect(model.problem == "This server can't ask before using a connector yet.")
        #expect(service.connectors.updateCalls.isEmpty)

        model.clearProblem()
        let unknown = await model.setApproval(id: "new", mode: .unknown("sometimes"))
        #expect(unknown == nil)
        #expect(model.problem == nil)
        #expect(service.connectors.updateCalls.isEmpty)

        let missing = await model.setApproval(id: "missing", mode: .always)
        #expect(missing == nil)
        #expect(model.problem == "That connector no longer exists.")
        #expect(service.connectors.updateCalls.isEmpty)
    }

    @Test func missingTokenStopsWritesWithoutRequest() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let one = fixtureConnector(id: "one", name: "One")
        service.connectors.setListing(makeListing(
            connectors: [one],
            requiresToken: true
        ))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()
        #expect(model.needsAdminToken)

        let created = await model.create(makeHTTPCreate())
        #expect(created == nil)
        #expect(model.problem == "Enter the admin token.")

        let updated = await model.update(one, ConnectorPatch(name: "New"))
        #expect(updated == nil)
        #expect(model.problem == "Enter the admin token.")

        let deleted = await model.delete(one)
        #expect(!deleted)
        #expect(model.problem == "Enter the admin token.")

        let refreshed = await model.refresh(one)
        #expect(refreshed == nil)
        #expect(model.problem == "Enter the admin token.")

        #expect(model.needsAdminToken)
        #expect(service.connectors.createCalls.isEmpty)
        #expect(service.connectors.updateCalls.isEmpty)
        #expect(service.connectors.deleteCalls.isEmpty)
        #expect(service.connectors.refreshCalls.isEmpty)
        #expect(service.connectors.listCalls == 1)
    }

    @Test func typedTokenIsStoredSentAndCleared() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let tokenStore = MemoryAdminTokenStore()
        let one = fixtureConnector(id: "one", name: "One")
        service.connectors.setListing(makeListing(
            connectors: [one],
            requiresToken: true
        ))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: tokenStore
        )
        await model.load()
        #expect(model.needsAdminToken)

        model.tokenText = "  secret-token  "
        let result = await model.create(makeHTTPCreate(name: "GitHub", id: "github"))
        let created = try #require(result)
        #expect(created.id == "github")
        #expect(service.connectors.createCalls.first?.adminToken == "secret-token")
        #expect(tokenStore.token(for: address) == "secret-token")
        #expect(model.tokenText.isEmpty)
        #expect(!model.needsAdminToken)
        #expect(model.problem == nil)

        let deleted = await model.delete(created)
        #expect(deleted)
        #expect(service.connectors.deleteCalls.first?.adminToken == "secret-token")
    }

    @Test func typedTokenIsSentEvenWhenNotRequired() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let tokenStore = MemoryAdminTokenStore()
        let one = fixtureConnector(id: "one", name: "One")
        service.connectors.setListing(makeListing(
            connectors: [one],
            requiresToken: false
        ))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: tokenStore
        )
        await model.load()
        #expect(!model.needsAdminToken)

        model.tokenText = "typed-token"
        let result = await model.create(makeHTTPCreate(name: "GitHub", id: "github"))
        #expect(result != nil)
        #expect(service.connectors.createCalls.first?.adminToken == "typed-token")
        #expect(tokenStore.token(for: address) == "typed-token")
        #expect(model.tokenText.isEmpty)
        #expect(!model.needsAdminToken)
    }

    @Test func storedTokenIsOnlySentWhenNeededOrListingMissing() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let tokenStore = MemoryAdminTokenStore()
        tokenStore.save("stored-token", for: address)
        let one = fixtureConnector(id: "one", name: "One")
        service.connectors.setListing(makeListing(
            connectors: [one],
            requiresToken: false
        ))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: tokenStore
        )
        await model.load()
        #expect(!model.needsAdminToken)

        let created = await model.create(makeHTTPCreate(name: "GitHub", id: "github"))
        #expect(created != nil)
        #expect(service.connectors.createCalls.first?.adminToken == nil)
        #expect(tokenStore.token(for: address) == "stored-token")

        let deleted = await model.delete(one)
        #expect(deleted)
        #expect(service.connectors.deleteCalls.first?.adminToken == nil)
        #expect(tokenStore.token(for: address) == "stored-token")

        let unloaded = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: tokenStore
        )
        let second = await unloaded.create(makeHTTPCreate(name: "Unloaded", id: "unloaded"))
        #expect(second != nil)
        #expect(service.connectors.createCalls.last?.adminToken == "stored-token")
    }

    @Test func unauthorizedDropsMatchingStoredTokenAndKeepsOther() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let tokenStore = MemoryAdminTokenStore()
        tokenStore.save("stored-token", for: address)
        let one = fixtureConnector(id: "one", name: "One")
        service.connectors.setListing(makeListing(
            connectors: [one],
            requiresToken: true
        ))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: tokenStore
        )
        await model.load()
        #expect(!model.needsAdminToken)

        service.connectors.setDeleteError(.server(
            status: 401,
            code: "admin_token_required",
            message: "This server needs an admin token to change connectors."
        ))
        let deleted = await model.delete(one)
        #expect(!deleted)
        #expect(service.connectors.deleteCalls.first?.adminToken == "stored-token")
        #expect(tokenStore.token(for: address) == nil)
        #expect(model.needsAdminToken)
        #expect(model.problem == "This server needs an admin token to change connectors.")

        tokenStore.save("stored-token", for: address)
        service.connectors.setUpdateError(.server(
            status: 401,
            code: "admin_token_invalid",
            message: "   "
        ))
        model.tokenText = "typed-token"
        let updated = await model.update(one, ConnectorPatch(name: "Changed"))
        #expect(updated == nil)
        #expect(service.connectors.updateCalls.first?.adminToken == "typed-token")
        #expect(tokenStore.token(for: address) == "stored-token")
        #expect(model.tokenText == "typed-token")
        #expect(model.needsAdminToken)
        #expect(model.problem == "Enter the admin token.")
    }

    @Test func overlappingWriteDoesNotClearNewerTypedToken() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let tokenStore = MemoryAdminTokenStore()
        let one = fixtureConnector(id: "one", name: "One")
        service.connectors.setListing(makeListing(
            connectors: [one],
            requiresToken: true
        ))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: tokenStore
        )
        await model.load()
        let gate = AsyncGate()
        service.connectors.setWriteGate(gate)

        model.tokenText = "first-token"
        let task = Task {
            await model.refresh(one)
        }
        await waitUntil {
            service.connectors.refreshCalls.count == 1 && model.isRefreshing(id: "one")
        }
        model.tokenText = "second-token"
        gate.open()
        let result = await task.value
        #expect(result != nil)
        #expect(tokenStore.token(for: address) == "first-token")
        #expect(model.tokenText == "second-token")
    }

    @Test func notFoundAndLostResponsesReloadTheListing() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let one = fixtureConnector(id: "one", name: "One")
        let two = fixtureConnector(id: "two", name: "Two")
        service.connectors.setListing(makeListing(connectors: [one]))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()
        #expect(service.connectors.listCalls == 1)

        let replacement = makeListing(connectors: [two])
        service.connectors.setListing(replacement)
        service.connectors.setDeleteError(.server(
            status: 404,
            code: "not_found",
            message: "Gone."
        ))
        let deleted = await model.delete(one)
        #expect(!deleted)
        #expect(model.problem == "That connector no longer exists.")
        #expect(service.connectors.listCalls == 2)
        #expect(model.listing == replacement)

        let renamed = fixtureConnector(id: "two", name: "Two Renamed")
        service.connectors.setListing(makeListing(connectors: [renamed]))
        service.connectors.setDeleteError(nil)
        service.connectors.setUpdateError(.unreachable(.timedOut))
        let timedOut = await model.update(two, ConnectorPatch(name: "New"))
        #expect(timedOut == nil)
        #expect(model.problem == "Can't reach the server. Check that it is running and that this device is on the same network.")
        #expect(service.connectors.listCalls == 3)
        #expect(model.connectors.map(\.name) == ["Two Renamed"])

        service.connectors.setUpdateError(.unreachable(.networkConnectionLost))
        let lost = await model.update(two, ConnectorPatch(name: "Again"))
        #expect(lost == nil)
        #expect(model.problem == "Can't reach the server. Check that it is running and that this device is on the same network.")
        #expect(service.connectors.listCalls == 4)
        #expect(model.connectors.map(\.name) == ["Two Renamed"])
    }

    @Test func writeFailuresUseTextRuleAndClearProblem() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let one = fixtureConnector(id: "one", name: "One")
        service.connectors.setListing(makeListing(connectors: [one]))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()

        service.connectors.setCreateError(.server(
            status: 500,
            code: "internal_error",
            message: "Busy now."
        ))
        let first = await model.create(makeHTTPCreate(name: "A"))
        #expect(first == nil)
        #expect(model.problem == "Busy now.")
        model.clearProblem()
        #expect(model.problem == nil)

        service.connectors.setCreateError(.server(
            status: 500,
            code: "internal_error",
            message: "  "
        ))
        _ = await model.create(makeHTTPCreate(name: "B"))
        #expect(model.problem == "The server had a problem. Try again in a moment.")

        service.connectors.setCreateError(.unreachable(.notConnectedToInternet))
        _ = await model.create(makeHTTPCreate(name: "C"))
        #expect(model.problem == "You're offline. Taps will be here when you're back.")
    }

    @Test func cancelledWriteReturnsWithoutProblem() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let one = fixtureConnector(id: "one", name: "One")
        service.connectors.setListing(makeListing(connectors: [one]))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()
        let gate = AsyncGate()
        service.connectors.setWriteGate(gate)

        let task = Task {
            await model.create(makeHTTPCreate(name: "Gated"))
        }
        await waitUntil { model.isWorking && service.connectors.createCalls.count == 1 }
        task.cancel()
        gate.open()
        let result = await task.value
        #expect(result == nil)
        #expect(!model.isWorking)
        #expect(model.problem == nil)
        #expect(service.connectors.listCalls == 1)
    }

    @Test func concurrentLoadDoesNotClearWriteState() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let one = fixtureConnector(id: "one", name: "One")
        service.connectors.setListing(makeListing(connectors: [one]))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()
        let gate = AsyncGate()
        service.connectors.setWriteGate(gate)

        let writeTask = Task {
            await model.create(makeHTTPCreate(name: "Two", id: "two"))
        }
        await waitUntil { model.isWorking && service.connectors.createCalls.count == 1 }
        let newer = fixtureConnector(id: "three", name: "Three")
        service.connectors.setListing(makeListing(connectors: [newer]))
        await model.load()
        #expect(model.isWorking)
        #expect(model.connectors.map(\.id) == ["three"])

        gate.open()
        let created = await writeTask.value
        #expect(created != nil)
        #expect(!model.isWorking)
        #expect(model.connectors.map(\.id).contains("two"))
    }

    @Test func loadSuccessDoesNotClearWriteProblem() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let one = fixtureConnector(id: "one", name: "One")
        let two = fixtureConnector(id: "two", name: "Two")
        service.connectors.setListing(makeListing(connectors: [one]))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()

        service.connectors.setCreateError(.server(
            status: 500,
            code: "internal_error",
            message: "Save failed."
        ))
        _ = await model.create(makeHTTPCreate(name: "A"))
        #expect(model.problem == "Save failed.")

        service.connectors.setCreateError(nil)
        let replacement = makeListing(connectors: [two])
        service.connectors.setListing(replacement)
        await model.load()
        #expect(model.listing == replacement)
        #expect(model.loadProblem == nil)
        #expect(model.problem == "Save failed.")
        model.clearProblem()
        #expect(model.problem == nil)
    }
}
