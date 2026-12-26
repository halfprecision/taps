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

    private let samplePreset = ProviderPreset(
        id: "anthropic",
        name: "Anthropic",
        kind: "chat-completions",
        baseUrl: "https://api.example.com/v1",
        needsKey: true,
        keyUrl: URL(string: "https://example.com/keys")
    )

    @Test func loadBuildsSectionsAndPresets() async throws {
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
            defaultModel: "m1",
            preset: "anthropic"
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
            supportsManagement: true,
            presets: [samplePreset],
            supportsSetup: true
        ))
        let model = ProvidersModel(address: address, service: service, tokenStore: tokenStore)
        await model.load()
        #expect(!model.isLoading)
        #expect(model.problem == nil)
        #expect(model.canManage)
        #expect(model.supportsManagement)
        #expect(model.supportsSetup)
        #expect(model.canCheck)
        #expect(model.presets == [samplePreset])
        #expect(!model.needsAdminToken)
        #expect(model.managed == [managedProvider, managedVibe])
        #expect(model.configured == [configProvider])
        #expect(model.detected.isEmpty)
        #expect(service.providerListingCalls == 1)
    }

    @Test func oldServerHasNoManagement() async throws {
        let address = try makeAddress()
        let service = FakeTapsService(providers: [Provider(id: "local")])
        let model = ProvidersModel(address: address, service: service, tokenStore: MemoryAdminTokenStore())
        await model.load()
        #expect(!model.supportsManagement)
        #expect(!model.supportsSetup)
        #expect(!model.canManage)
        #expect(!model.canCheck)
        #expect(model.presets.isEmpty)
        #expect(model.managed.isEmpty)
        #expect(model.configured == [Provider(id: "local")])
        #expect(model.problem == nil)
        await model.loadDetected()
        #expect(service.detectedProviderCalls == 0)
        #expect(model.detected.isEmpty)
    }

    @Test func readOnlyServerCannotManageOrCheck() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        service.setProviderListing(ProviderListing(
            providers: [Provider(id: "config", name: "Config", source: "config")],
            canManageProviders: false,
            requiresAdminToken: false,
            commandProviders: [],
            supportsManagement: true,
            presets: [samplePreset],
            supportsSetup: true
        ))
        service.setDetectedProviders([
            DetectedProvider(id: "claude", kind: "claude-cli", name: "Claude", state: .ready),
        ])
        let model = ProvidersModel(address: address, service: service, tokenStore: MemoryAdminTokenStore())
        await model.load()
        #expect(model.supportsManagement)
        #expect(!model.canManage)
        #expect(!model.canCheck)
        #expect(!model.needsAdminToken)
        #expect(model.managed.isEmpty)
        #expect(model.configured.map(\.id) == ["config"])
        await model.loadDetected()
        #expect(service.detectedProviderCalls == 0)
        #expect(model.detected.isEmpty)
    }

    @Test func detectedProvidersLoadSilentlyAndIgnoreCancellation() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        service.setProviderListing(ProviderListing(
            providers: [],
            canManageProviders: true,
            requiresAdminToken: false,
            commandProviders: [],
            supportsManagement: true,
            presets: [],
            supportsSetup: true
        ))
        let found = [
            DetectedProvider(
                id: "claude",
                kind: "claude-cli",
                name: "Claude",
                state: .ready,
                models: [ProviderModelInfo(id: "sonnet", name: "Sonnet")],
                suggestedModel: "sonnet"
            ),
            DetectedProvider(id: "ollama", kind: "chat-completions", preset: "ollama", name: "Ollama", state: .needsStep),
        ]
        service.setDetectedProviders(found)
        let model = ProvidersModel(address: address, service: service, tokenStore: MemoryAdminTokenStore())
        await model.load()
        await model.loadDetected()
        #expect(!model.isDetecting)
        #expect(model.detected == found)
        #expect(service.detectedProviderCalls == 1)

        service.setDetectedProvidersError(.server(status: 500, code: "internal_error", message: "Busy."))
        await model.loadDetected()
        #expect(model.detected.isEmpty)
        #expect(model.problem == nil)

        service.setDetectedProvidersError(nil)
        let gate = AsyncGate()
        service.setDetectedProvidersGate(gate)
        let task = Task {
            await model.loadDetected()
        }
        await waitUntil { model.isDetecting }
        #expect(model.isDetecting)
        task.cancel()
        gate.open()
        await task.value
        #expect(!model.isDetecting)
        #expect(model.detected.isEmpty)
    }

    @Test func checkOutcomesAndTokenHandling() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let tokenStore = MemoryAdminTokenStore()
        service.setProviderListing(ProviderListing(
            providers: [],
            canManageProviders: true,
            requiresAdminToken: false,
            commandProviders: [],
            supportsManagement: true,
            presets: [],
            supportsSetup: true
        ))
        let model = ProvidersModel(address: address, service: service, tokenStore: tokenStore)
        await model.load()

        let result = ProviderCheckResult(
            keyVerified: true,
            replied: false,
            models: [ProviderModelInfo(id: "m1", name: "Model One")],
            suggestedModel: "m1"
        )
        service.enqueueCheckReply(.passed(result))
        let check = ProviderCheck(
            kind: "chat-completions",
            baseUrl: "https://api.example.com/v1",
            apiKey: .set("value-one")
        )
        let passed = await model.check(check)
        #expect(passed == .passed(result))
        #expect(!model.isWorking)
        #expect(model.problem == nil)
        #expect(service.checkProviderCalls == [
            ProviderCheckCall(check: check, adminToken: nil),
        ])
        #expect(model.tokenText.isEmpty)

        service.enqueueCheckReply(.refused(code: "provider_auth", message: "Bad key."))
        let refused = await model.check(check)
        #expect(refused == .refused(code: "provider_auth", message: "Bad key."))
        #expect(!model.isWorking)

        service.setCheckProviderError(.unreachable(.cannotConnectToHost))
        let failed = await model.check(check)
        #expect(failed == .failed(
            "Can't reach the server. Check that it is running and that this device is on the same network."
        ))
        #expect(model.problem == "Can't reach the server. Check that it is running and that this device is on the same network.")

        service.setCheckProviderError(nil)
        let tokenService = FakeTapsService()
        tokenService.setProviderListing(ProviderListing(
            providers: [],
            canManageProviders: true,
            requiresAdminToken: true,
            commandProviders: [],
            supportsManagement: true,
            presets: [],
            supportsSetup: true
        ))
        let secondTokenStore = MemoryAdminTokenStore()
        let tokenModel = ProvidersModel(
            address: address,
            service: tokenService,
            tokenStore: secondTokenStore
        )
        await tokenModel.load()
        let missing = await tokenModel.check(check)
        #expect(missing == .needsAdminToken)
        #expect(tokenModel.needsAdminToken)
        #expect(tokenModel.problem == "Enter the admin token.")
        #expect(tokenService.checkProviderCalls.isEmpty)

        tokenModel.tokenText = " admin-secret "
        tokenService.enqueueCheckReply(.passed(result))
        let withToken = await tokenModel.check(check)
        #expect(withToken == .passed(result))
        #expect(tokenService.checkProviderCalls.first?.adminToken == "admin-secret")
        #expect(secondTokenStore.token(for: address) == "admin-secret")
        #expect(tokenModel.tokenText.isEmpty)
        #expect(!tokenModel.needsAdminToken)

        tokenService.enqueueCheckReply(.refused(code: "provider_credit", message: "No credit."))
        tokenModel.tokenText = " another-secret "
        let refusedWithToken = await tokenModel.check(check)
        #expect(refusedWithToken == .refused(code: "provider_credit", message: "No credit."))
        #expect(secondTokenStore.token(for: address) == "another-secret")
        #expect(tokenModel.tokenText.isEmpty)

        tokenModel.tokenText = "invalid-token"
        tokenService.setCheckProviderError(.server(
            status: 401,
            code: "admin_token_invalid",
            message: "The admin token is not correct."
        ))
        let invalid = await tokenModel.check(check)
        #expect(invalid == .needsAdminToken)
        #expect(tokenModel.needsAdminToken)
        #expect(tokenModel.problem == "The admin token is not correct.")
        #expect(secondTokenStore.token(for: address) == nil)
        #expect(tokenModel.tokenText == "invalid-token")

        let gate = AsyncGate()
        tokenService.setCheckProviderError(nil)
        tokenService.setCheckProviderGate(gate)
        let cancelTask = Task {
            await tokenModel.check(check)
        }
        await waitUntil { tokenService.checkProviderCalls.count == 4 }
        cancelTask.cancel()
        gate.open()
        let cancelled = await cancelTask.value
        #expect(cancelled == .cancelled)
    }

    @Test func checkDoesNotReadOrSetWorking() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        service.setProviderListing(ProviderListing(
            providers: [],
            canManageProviders: true,
            requiresAdminToken: false,
            commandProviders: [],
            supportsManagement: true,
            presets: [],
            supportsSetup: true
        ))
        let model = ProvidersModel(address: address, service: service, tokenStore: MemoryAdminTokenStore())
        await model.load()
        let gate = AsyncGate()
        service.setCheckProviderGate(gate)
        service.enqueueCheckReply(.passed(ProviderCheckResult()))
        let task = Task {
            await model.check(ProviderCheck(providerId: "api"))
        }
        await waitUntil { service.checkProviderCalls.count == 1 }
        #expect(!model.isWorking)
        gate.open()
        _ = await task.value
        #expect(!model.isWorking)
    }

    @Test func saveCheckedCountsAsWorkingWhileItChecks() async throws {
        let service = FakeTapsService()
        let existing = Provider(
            id: "api",
            name: "Example",
            kind: "chat-completions",
            source: "managed",
            enabled: true,
            baseUrl: "https://api.example.com/v1"
        )
        service.setProviderListing(ProviderListing(
            providers: [existing],
            canManageProviders: true,
            supportsManagement: true,
            supportsSetup: true
        ))
        let model = ProvidersModel(
            address: try makeAddress(),
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()
        let gate = AsyncGate()
        service.setCheckProviderGate(gate)
        service.enqueueCheckReply(.refused(code: "provider_auth", message: "No."))
        var draft = ProviderDraft(provider: existing)
        draft.apiKey = "value-one"
        let edited = draft
        let task = Task {
            await model.saveChecked(edited, editing: existing)
        }
        await waitUntil { service.checkProviderCalls.count == 1 }
        #expect(model.isWorking)
        #expect(await model.saveChecked(edited, editing: existing) == nil)
        #expect(service.checkProviderCalls.count == 1)
        gate.open()
        #expect(await task.value == nil)
        #expect(!model.isWorking)
        #expect(service.updateProviderCalls.isEmpty)
    }

    @Test func saveCheckedRunsADeferredCheckOnlyForKeyOrAddressChanges() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let existing = Provider(
            id: "api",
            name: "Example",
            kind: "chat-completions",
            available: true,
            source: "managed",
            enabled: true,
            baseUrl: "https://api.example.com/v1",
            hasApiKey: true,
            apiKeyPreview: "abc...wxyz",
            defaultModel: "m1"
        )
        let listing = ProviderListing(
            providers: [existing],
            canManageProviders: true,
            requiresAdminToken: false,
            commandProviders: [],
            supportsManagement: true,
            presets: [samplePreset],
            supportsSetup: true
        )
        service.setProviderListing(listing)
        let model = ProvidersModel(address: address, service: service, tokenStore: MemoryAdminTokenStore())
        await model.load()
        let passed = ProviderCheckReply.passed(ProviderCheckResult(keyVerified: true))

        var named = ProviderDraft(provider: existing)
        named.name = "Renamed"
        named.defaultModel = "m2"
        service.enqueueCheckReply(passed)
        let renamed = await model.saveChecked(named, editing: existing)
        #expect(renamed?.name == "Renamed")
        #expect(service.checkProviderCalls.isEmpty)
        #expect(service.updateProviderCalls.count == 1)
        #expect(service.updateProviderCalls.last?.patch == ProviderPatch(name: "Renamed", defaultModel: .set("m2")))

        var withKey = ProviderDraft(provider: existing)
        withKey.apiKey = "value-one"
        service.enqueueCheckReply(passed)
        let keyed = await model.saveChecked(withKey, editing: existing)
        #expect(keyed?.hasApiKey == true)
        #expect(service.checkProviderCalls.count == 1)
        #expect(service.checkProviderCalls.last?.check == ProviderCheck(providerId: "api", apiKey: .set("value-one")))
        #expect(service.updateProviderCalls.last?.patch.apiKey == .set("value-one"))

        var withAddress = ProviderDraft(provider: existing)
        withAddress.baseUrl = "https://api.example.com/v2"
        service.enqueueCheckReply(passed)
        let addressed = await model.saveChecked(withAddress, editing: existing)
        #expect(addressed?.baseUrl == "https://api.example.com/v2")
        #expect(service.checkProviderCalls.count == 2)
        #expect(service.checkProviderCalls.last?.check == ProviderCheck(
            baseUrl: "https://api.example.com/v2",
            providerId: "api"
        ))

        var removed = ProviderDraft(provider: existing)
        removed.removesKey = true
        service.enqueueCheckReply(passed)
        let removedResult = await model.saveChecked(removed, editing: existing)
        #expect(removedResult?.hasApiKey == false)
        #expect(service.checkProviderCalls.count == 3)
        #expect(service.checkProviderCalls.last?.check == ProviderCheck(providerId: "api", apiKey: .remove))

        var off = ProviderDraft(provider: existing)
        off.enabled = false
        off.apiKey = "ignored-while-off"
        let offResult = await model.saveChecked(off, editing: existing)
        #expect(offResult?.enabled == false)
        #expect(service.checkProviderCalls.count == 3)

        #expect(model.listing?.presets == [samplePreset])
        #expect(model.listing?.supportsSetup == true)
    }

    @Test func saveCheckedRefusalSavesNothingAndUsesProblemText() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let existing = Provider(
            id: "api",
            name: "Example",
            kind: "chat-completions",
            available: true,
            source: "managed",
            enabled: true,
            baseUrl: "https://api.example.com/v1",
            hasApiKey: true,
            apiKeyPreview: "abc...wxyz",
            defaultModel: "m1"
        )
        service.setProviderListing(ProviderListing(
            providers: [existing],
            canManageProviders: true,
            requiresAdminToken: false,
            commandProviders: [],
            supportsManagement: true,
            presets: [samplePreset],
            supportsSetup: true
        ))
        let model = ProvidersModel(address: address, service: service, tokenStore: MemoryAdminTokenStore())
        await model.load()

        var withKey = ProviderDraft(provider: existing)
        withKey.apiKey = "value-one"
        service.enqueueCheckReply(.refused(code: "provider_auth", message: "The provider did not accept this key."))
        let refusedKey = await model.saveChecked(withKey, editing: existing)
        #expect(refusedKey == nil)
        #expect(model.problem == "Example did not accept this key. Check that you copied all of it.")
        #expect(service.updateProviderCalls.isEmpty)

        var withAddress = ProviderDraft(provider: existing)
        withAddress.baseUrl = "https://other.example.com/v1"
        service.enqueueCheckReply(.refused(code: "provider_auth", message: "Sign in first."))
        let refusedAddress = await model.saveChecked(withAddress, editing: existing)
        #expect(refusedAddress == nil)
        #expect(model.problem == "Sign in first.")
        #expect(service.updateProviderCalls.isEmpty)

        let noCheckService = FakeTapsService()
        noCheckService.setProviderListing(ProviderListing(
            providers: [existing],
            canManageProviders: true,
            requiresAdminToken: false,
            commandProviders: [],
            supportsManagement: true,
            presets: [],
            supportsSetup: false
        ))
        let noCheckModel = ProvidersModel(
            address: address,
            service: noCheckService,
            tokenStore: MemoryAdminTokenStore()
        )
        await noCheckModel.load()
        let saved = await noCheckModel.saveChecked(withKey, editing: existing)
        #expect(saved != nil)
        #expect(noCheckService.checkProviderCalls.isEmpty)
        #expect(noCheckService.updateProviderCalls.count == 1)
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
            supportsManagement: true,
            presets: [samplePreset],
            supportsSetup: true
        ))
        let model = ProvidersModel(address: address, service: service, tokenStore: tokenStore)
        await model.load()
        let key = fakeKey("9f2a")
        let nextKey = fakeKey("a1b2")

        var draft = ProviderDraft()
        draft.name = "My API"
        draft.baseUrl = "https://api.example.com/v2"
        draft.apiKey = key
        draft.defaultModel = "m1"
        let saved = await model.save(draft, editing: nil)
        let created = try #require(saved)
        #expect(created.id == "my-api")
        #expect(created.name == "My API")
        #expect(created.source == "managed")
        #expect(created.hasApiKey == true)
        #expect(created.preset == "anthropic")
        #expect(model.managed.map(\.id) == ["my-api"])
        #expect(model.configured == [config])
        #expect(model.tokenText.isEmpty)
        #expect(model.problem == nil)
        #expect(model.listing?.presets == [samplePreset])
        #expect(model.listing?.supportsSetup == true)
        #expect(service.createProviderCalls == [
            ProviderCreateCall(
                provider: ProviderCreate(
                    kind: "chat-completions",
                    name: "My API",
                    baseUrl: "https://api.example.com/v2",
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
        #expect(updated.preset == "anthropic")
        #expect(model.managed.first?.name == "Renamed")
        #expect(model.listing?.presets == [samplePreset])
        #expect(model.listing?.supportsSetup == true)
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
        #expect(model.listing?.presets == [samplePreset])
        #expect(model.listing?.supportsSetup == true)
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
            supportsManagement: true,
            presets: [],
            supportsSetup: true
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

        let check = await model.check(ProviderCheck(kind: "chat-completions", baseUrl: "https://api.example.com/v1"))
        #expect(check == .needsAdminToken)
        #expect(service.checkProviderCalls.isEmpty)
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
            supportsManagement: true,
            presets: [],
            supportsSetup: true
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
            supportsManagement: true,
            presets: [],
            supportsSetup: true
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
        service.enqueueCheckReply(.passed(ProviderCheckResult()))
        let check = await model.check(ProviderCheck(kind: "chat-completions", baseUrl: "https://api.example.com/v1"))
        #expect(check == .passed(ProviderCheckResult()))
        #expect(service.checkProviderCalls.first?.adminToken == nil)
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
            supportsManagement: true,
            presets: [],
            supportsSetup: true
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
