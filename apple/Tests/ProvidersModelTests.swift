import Foundation
import Testing
@testable import TapsCore

@MainActor
struct ProvidersModelTests {
    private func makeAddress() throws -> ServerAddress {
        try ServerAddress("http://providers.test:8787")
    }

    private func fakeKey(_ suffix: String) -> String {
        "sk-" + String(repeating: "test-", count: 4) + suffix
    }

    @Test func loadBuildsSectionsAndAddableCommandProviders() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let tokenStore = MemoryAdminTokenStore()
        let configProvider = Provider(
            id: "config",
            name: "Config",
            kind: "codex-cli",
            available: true,
            source: "config"
        )
        let managedProvider = Provider(
            id: "managed",
            name: "Managed",
            kind: "chat-completions",
            available: true,
            source: "managed",
            enabled: true,
            baseUrl: "https://api.example.com/v1",
            hasApiKey: false,
            apiKeyPreview: nil,
            defaultModel: "m1"
        )
        let managedVibe = Provider(
            id: "vibe-managed",
            name: "Vibe",
            kind: "vibe-cli",
            available: true,
            source: "managed",
            enabled: true
        )
        let commands = [
            CommandProvider(kind: "codex-cli", name: "Codex", available: true),
            CommandProvider(kind: "claude-cli", name: "Claude", available: false),
            CommandProvider(kind: "vibe-cli", name: "Vibe", available: true),
        ]
        service.setProviderListing(ProviderListing(
            providers: [configProvider, managedProvider, managedVibe],
            canManageProviders: true,
            requiresAdminToken: false,
            commandProviders: commands,
            supportsManagement: true
        ))
        let model = ProvidersModel(address: address, service: service, tokenStore: tokenStore)
        await model.load()
        #expect(!model.isLoading)
        #expect(model.problem == nil)
        #expect(model.canManage)
        #expect(model.supportsManagement)
        #expect(!model.needsAdminToken)
        #expect(model.managed == [managedProvider, managedVibe])
        #expect(model.configured == [configProvider])
        #expect(model.addableCommandProviders == [
            CommandProvider(kind: "codex-cli", name: "Codex", available: true),
        ])
        #expect(service.providerListingCalls == 1)
    }

    @Test func oldServerHasNoManagement() async throws {
        let address = try makeAddress()
        let service = FakeTapsService(providers: [Provider(id: "local")])
        let model = ProvidersModel(address: address, service: service, tokenStore: MemoryAdminTokenStore())
        await model.load()
        #expect(!model.supportsManagement)
        #expect(!model.canManage)
        #expect(model.managed.isEmpty)
        #expect(model.configured == [Provider(id: "local")])
        #expect(model.addableCommandProviders.isEmpty)
        #expect(model.problem == nil)
    }

    @Test func readOnlyServerCannotManage() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        service.setProviderListing(ProviderListing(
            providers: [Provider(id: "config", name: "Config", source: "config")],
            canManageProviders: false,
            requiresAdminToken: false,
            commandProviders: [],
            supportsManagement: true
        ))
        let model = ProvidersModel(address: address, service: service, tokenStore: MemoryAdminTokenStore())
        await model.load()
        #expect(model.supportsManagement)
        #expect(!model.canManage)
        #expect(!model.needsAdminToken)
        #expect(model.managed.isEmpty)
        #expect(model.configured.map(\.id) == ["config"])
        #expect(model.addableCommandProviders.isEmpty)
    }

    @Test func createEditAndDeleteUpdateTheListing() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let tokenStore = MemoryAdminTokenStore()
        let config = Provider(id: "config", name: "Config", kind: "codex-cli", available: true, source: "config")
        service.setProviderListing(ProviderListing(
            providers: [config],
            canManageProviders: true,
            requiresAdminToken: false,
            commandProviders: [],
            supportsManagement: true
        ))
        let model = ProvidersModel(address: address, service: service, tokenStore: tokenStore)
        await model.load()
        let key = fakeKey("9f2a")
        let nextKey = fakeKey("a1b2")

        var draft = ProviderDraft()
        draft.name = "My API"
        draft.baseUrl = "https://api.example.com/v1"
        draft.apiKey = key
        draft.defaultModel = "m1"
        let saved = await model.save(draft, editing: nil)
        let created = try #require(saved)
        #expect(created.id == "my-api")
        #expect(created.name == "My API")
        #expect(created.source == "managed")
        #expect(created.hasApiKey == true)
        #expect(model.managed.map(\.id) == ["my-api"])
        #expect(model.configured == [config])
        #expect(model.tokenText.isEmpty)
        #expect(model.problem == nil)
        #expect(service.createProviderCalls == [
            ProviderCreateCall(
                provider: ProviderCreate(
                    kind: "chat-completions",
                    name: "My API",
                    baseUrl: "https://api.example.com/v1",
                    apiKey: key,
                    defaultModel: "m1"
                ),
                adminToken: nil
            ),
        ])

        var edit = ProviderDraft(provider: created)
        edit.name = "Renamed"
        edit.apiKey = nextKey
        edit.defaultModel = "m2"
        let editSaved = await model.save(edit, editing: created)
        let updated = try #require(editSaved)
        #expect(updated.id == "my-api")
        #expect(updated.name == "Renamed")
        #expect(updated.hasApiKey == true)
        #expect(model.managed.first?.name == "Renamed")
        #expect(service.updateProviderCalls == [
            ProviderUpdateCall(
                id: "my-api",
                patch: ProviderPatch(name: "Renamed", apiKey: .set(nextKey), defaultModel: .set("m2")),
                adminToken: nil
            ),
        ])

        let unchanged = ProviderDraft(provider: updated)
        let updatesBefore = service.updateProviderCalls.count
        let createsBefore = service.createProviderCalls.count
        let listingsBefore = service.providerListingCalls
        let unchangedResult = await model.save(unchanged, editing: updated)
        #expect(unchangedResult == updated)
        #expect(service.updateProviderCalls.count == updatesBefore)
        #expect(service.createProviderCalls.count == createsBefore)
        #expect(service.providerListingCalls == listingsBefore)

        let deleted = await model.delete(updated)
        #expect(deleted)
        #expect(model.managed.isEmpty)
        #expect(model.configured == [config])
        #expect(service.deleteProviderCalls == [ProviderDeleteCall(id: "my-api", adminToken: nil)])
    }

    @Test func missingTokenStopsWithoutARequest() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        service.setProviderListing(ProviderListing(
            providers: [],
            canManageProviders: true,
            requiresAdminToken: true,
            commandProviders: [],
            supportsManagement: true
        ))
        let model = ProvidersModel(address: address, service: service, tokenStore: MemoryAdminTokenStore())
        await model.load()
        #expect(model.needsAdminToken)

        var draft = ProviderDraft()
        draft.name = "API"
        draft.baseUrl = "https://api.example.com/v1"
        let saved = await model.save(draft, editing: nil)
        #expect(saved == nil)
        #expect(service.createProviderCalls.isEmpty)
        #expect(model.needsAdminToken)
        #expect(model.problem == "Enter the admin token.")

        let deleted = await model.delete(Provider(id: "managed", source: "managed"))
        #expect(!deleted)
        #expect(service.deleteProviderCalls.isEmpty)
        #expect(model.problem == "Enter the admin token.")
    }

    @Test func typedTokenIsStoredAfterSuccessAndDroppedAfter401() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let tokenStore = MemoryAdminTokenStore()
        service.setProviderListing(ProviderListing(
            providers: [],
            canManageProviders: true,
            requiresAdminToken: true,
            commandProviders: [],
            supportsManagement: true
        ))
        let model = ProvidersModel(address: address, service: service, tokenStore: tokenStore)
        await model.load()
        #expect(model.needsAdminToken)

        var draft = ProviderDraft()
        draft.name = "API"
        draft.baseUrl = "https://api.example.com/v1"
        model.tokenText = "  admin-secret  "
        let saved = await model.save(draft, editing: nil)
        let created = try #require(saved)
        #expect(service.createProviderCalls.first?.adminToken == "admin-secret")
        #expect(tokenStore.token(for: address) == "admin-secret")
        #expect(model.tokenText.isEmpty)
        #expect(!model.needsAdminToken)
        #expect(model.problem == nil)

        service.setDeleteProviderError(.server(
            status: 401,
            code: "admin_token_required",
            message: "This server needs an admin token to change providers."
        ))
        let deleted = await model.delete(created)
        #expect(!deleted)
        #expect(tokenStore.token(for: address) == nil)
        #expect(model.needsAdminToken)
        #expect(model.problem == "This server needs an admin token to change providers.")
        #expect(model.managed.map(\.id) == ["api"])

        tokenStore.save("stored-again", for: address)
        service.setUpdateProviderError(.server(
            status: 401,
            code: "admin_token_invalid",
            message: "The admin token is not correct."
        ))
        var edit = ProviderDraft(provider: created)
        edit.name = "Changed"
        let updated = await model.save(edit, editing: created)
        #expect(updated == nil)
        #expect(tokenStore.token(for: address) == nil)
        #expect(model.needsAdminToken)
        #expect(model.problem == "The admin token is not correct.")
        #expect(service.updateProviderCalls.first?.adminToken == "stored-again")
    }

    @Test func storedTokenIsNotSentWhenNotRequired() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let tokenStore = MemoryAdminTokenStore()
        tokenStore.save("stored-token", for: address)
        service.setProviderListing(ProviderListing(
            providers: [],
            canManageProviders: true,
            requiresAdminToken: false,
            commandProviders: [],
            supportsManagement: true
        ))
        let model = ProvidersModel(address: address, service: service, tokenStore: tokenStore)
        await model.load()
        #expect(!model.needsAdminToken)
        var draft = ProviderDraft()
        draft.name = "API"
        draft.baseUrl = "https://api.example.com/v1"
        let saved = await model.save(draft, editing: nil)
        let created = try #require(saved)
        #expect(service.createProviderCalls.first?.adminToken == nil)
        let deleted = await model.delete(created)
        #expect(deleted)
        #expect(service.deleteProviderCalls.first?.adminToken == nil)
        #expect(tokenStore.token(for: address) == "stored-token")
    }

    @Test func problemTextsAndReloadFailureKeepOldListing() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let initial = ProviderListing(
            providers: [Provider(id: "one")],
            canManageProviders: true,
            requiresAdminToken: false,
            commandProviders: [],
            supportsManagement: true
        )
        service.setProviderListing(initial)
        let model = ProvidersModel(address: address, service: service, tokenStore: MemoryAdminTokenStore())
        await model.load()

        service.setProviderListingError(.server(status: 500, code: "internal_error", message: "Busy now."))
        await model.load()
        #expect(model.listing == initial)
        #expect(model.problem == "Busy now.")

        service.setProviderListingError(.server(status: 500, code: "internal_error", message: "  "))
        await model.load()
        #expect(model.listing == initial)
        #expect(model.problem == "The server had a problem. Try again in a moment.")

        service.setProviderListingError(.unreachable(.cannotConnectToHost))
        await model.load()
        #expect(model.problem == "Can't reach the server. Check that it is running and that this device is on the same network.")
        model.clearProblem()
        #expect(model.problem == nil)

        service.setProviderListingError(nil)
        var draft = ProviderDraft()
        draft.name = "API"
        draft.baseUrl = "https://api.example.com/v1"
        service.setCreateProviderError(.server(status: 404, code: "not_found", message: "Gone."))
        let missing = await model.save(draft, editing: nil)
        #expect(missing == nil)
        #expect(model.problem == "That provider no longer exists.")

        service.setCreateProviderError(.server(status: 400, code: "invalid_request", message: "Bad field."))
        let bad = await model.save(draft, editing: nil)
        #expect(bad == nil)
        #expect(model.problem == "Bad field.")

        service.setCreateProviderError(.unreachable(.notConnectedToInternet))
        let offline = await model.save(draft, editing: nil)
        #expect(offline == nil)
        #expect(model.problem == "You're offline. Taps will be here when you're back.")
    }

    @Test func cancelledLoadIsIgnored() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let gate = AsyncGate()
        service.setProviderListingGate(gate)
        let model = ProvidersModel(address: address, service: service, tokenStore: MemoryAdminTokenStore())
        let task = Task {
            await model.load()
        }
        await waitUntil { model.isLoading }
        #expect(model.isLoading)
        task.cancel()
        gate.open()
        await task.value
        #expect(!model.isLoading)
        #expect(model.problem == nil)
        #expect(model.listing == nil)
    }

    @Test func memoryTokenStoreIsPerAddress() throws {
        let store = MemoryAdminTokenStore()
        let one = try ServerAddress("http://one.test:8787")
        let two = try ServerAddress("http://two.test:8787")
        store.save("a", for: one)
        store.save("b", for: two)
        #expect(store.token(for: one) == "a")
        #expect(store.token(for: two) == "b")
        store.save(nil, for: one)
        #expect(store.token(for: one) == nil)
        #expect(store.token(for: two) == "b")
    }
}
