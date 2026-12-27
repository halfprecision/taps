import Foundation
import Testing
@testable import TapsCore

@MainActor
struct ProviderSetupModelTests {
    private let anthropic = ProviderPreset(
        id: "anthropic",
        name: "Anthropic",
        kind: "chat-completions",
        baseUrl: "https://api.example.com/v1",
        needsKey: true,
        keyUrl: URL(string: "https://example.com/keys")
    )

    private let ollama = ProviderPreset(
        id: "ollama",
        name: "Ollama",
        kind: "chat-completions",
        baseUrl: "http://127.0.0.1:11434/v1",
        needsKey: false
    )

    private func makeAddress() throws -> ServerAddress {
        try ServerAddress("http://setup.test:8787")
    }

    private func listing(
        providers: [Provider] = [],
        presets: [ProviderPreset] = [],
        canManage: Bool = true,
        requiresAdminToken: Bool = false,
        supportsSetup: Bool = true
    ) -> ProviderListing {
        ProviderListing(
            providers: providers,
            canManageProviders: canManage,
            requiresAdminToken: requiresAdminToken,
            commandProviders: [],
            supportsManagement: true,
            presets: presets,
            supportsSetup: supportsSetup
        )
    }

    private func makeManager(
        _ service: FakeTapsService,
        tokenStore: MemoryAdminTokenStore = MemoryAdminTokenStore()
    ) throws -> ProvidersModel {
        ProvidersModel(
            address: try makeAddress(),
            service: service,
            tokenStore: tokenStore
        )
    }

    private func result(
        models: [String] = ["m1", "m2"],
        suggested: String? = "m2",
        keyVerified: Bool = true,
        replied: Bool = false
    ) -> ProviderCheckResult {
        ProviderCheckResult(
            keyVerified: keyVerified,
            replied: replied,
            models: models.map { ProviderModelInfo(id: $0, name: "Model \($0)") },
            suggestedModel: suggested
        )
    }

    @Test func listsFollowFirstRunAndSettingsRules() async throws {
        let service = FakeTapsService()
        let savedAvailable = Provider(
            id: "saved",
            name: "Saved",
            kind: "chat-completions",
            available: true,
            source: "managed",
            enabled: true,
            defaultModel: "m1"
        )
        let savedOff = Provider(
            id: "off",
            name: "Off",
            source: "managed",
            enabled: false
        )
        let savedUnavailable = Provider(
            id: "unavailable",
            name: "Unavailable",
            available: false,
            source: "managed",
            enabled: true
        )
        let savedReused = Provider(
            id: "reused",
            name: "Reused",
            kind: "chat-completions",
            available: true,
            source: "managed",
            enabled: true
        )
        let detectedReady = DetectedProvider(
            id: "claude",
            kind: "claude-cli",
            name: "Claude",
            state: .ready,
            providerId: "reused"
        )
        let detectedOllama = DetectedProvider(
            id: "ollama",
            kind: "chat-completions",
            preset: "ollama",
            name: "Ollama",
            state: .ready
        )
        let detectedNeedsStep = DetectedProvider(
            id: "codex",
            kind: "codex-cli",
            name: "Codex",
            state: .needsStep
        )
        service.setProviderListing(listing(
            providers: [savedAvailable, savedOff, savedUnavailable, savedReused],
            presets: [anthropic, ollama]
        ))
        service.setDetectedProviders([detectedReady, detectedOllama, detectedNeedsStep])
        let manager = try makeManager(service)
        let firstRun = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        await firstRun.start()
        #expect(firstRun.savedChoices.map(\.id) == ["saved"])
        #expect(firstRun.detectedChoices == [detectedReady, detectedOllama, detectedNeedsStep])
        #expect(firstRun.presetChoices == [anthropic])
        #expect(firstRun.offersCustom)

        let settings = ProviderSetupModel(
            manager: manager,
            purpose: .settings,
            onUse: { _, _ in nil }
        )
        await settings.start()
        #expect(settings.savedChoices.isEmpty)
        #expect(settings.detectedChoices == [detectedOllama, detectedNeedsStep])
        #expect(settings.presetChoices == [anthropic])
        #expect(settings.offersCustom)

        let readOnlyService = FakeTapsService()
        readOnlyService.setProviderListing(listing(
            providers: [Provider(id: "config", source: "config")],
            presets: [anthropic, ollama],
            canManage: false,
            supportsSetup: true
        ))
        let readOnlyManager = try makeManager(readOnlyService)
        let readOnly = ProviderSetupModel(
            manager: readOnlyManager,
            purpose: .settings,
            onUse: { _, _ in nil }
        )
        await readOnly.start()
        #expect(readOnly.presetChoices.isEmpty)
        #expect(!readOnly.offersCustom)
        #expect(readOnly.savedChoices.isEmpty)
    }

    @Test func startLooksThroughListingAndDetection() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [anthropic]))
        let listingGate = AsyncGate()
        let detectedGate = AsyncGate()
        service.setProviderListingGate(listingGate)
        service.setDetectedProvidersGate(detectedGate)
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        let task = Task {
            await model.start()
        }
        await waitUntil { model.activity == .looking && manager.isLoading }
        #expect(model.activity == .looking)
        listingGate.open()
        await waitUntil { manager.isDetecting && service.detectedProviderCalls == 1 }
        #expect(model.activity == .looking)
        #expect(service.providerListingCalls == 1)
        #expect(service.detectedProviderCalls == 1)
        detectedGate.open()
        await task.value
        #expect(model.activity == .idle)
        #expect(service.providerListingCalls == 1)
        #expect(service.detectedProviderCalls == 1)
    }

    @Test func choosingWhileTheServerIsStillLookingIsNotUndone() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [anthropic]))
        service.setDetectedProviders([
            DetectedProvider(id: "claude-cli", kind: "claude-cli", name: "Claude", state: .ready),
        ])
        let detectedGate = AsyncGate()
        service.setDetectedProvidersGate(detectedGate)
        let checkGate = AsyncGate()
        service.setCheckProviderGate(checkGate)
        service.enqueueCheckReply(.passed(result()))
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        let looking = Task {
            await model.start()
        }
        await waitUntil { manager.isDetecting && service.detectedProviderCalls == 1 }
        await model.choose(.preset(anthropic))
        model.keyText = "value-one"
        let checking = Task {
            await model.continueFromKey()
        }
        await waitUntil { model.activity == .checking && service.checkProviderCalls.count == 1 }
        detectedGate.open()
        await looking.value
        #expect(model.activity == .checking)
        #expect(model.step == .checking)
        #expect(manager.detected.count == 1)
        checkGate.open()
        await checking.value
        #expect(model.activity == .idle)
        #expect(model.check != nil)
    }

    @Test func choosingPrefillsClearsAndHandlesDetectedAndSaved() async throws {
        let service = FakeTapsService()
        let saved = Provider(
            id: "saved",
            name: "Saved",
            kind: "chat-completions",
            available: true,
            source: "managed",
            enabled: true,
            baseUrl: "https://api.example.com/v1",
            hasApiKey: true,
            defaultModel: "m1"
        )
        service.setProviderListing(listing(providers: [saved], presets: [anthropic], supportsSetup: true))
        let detectedWithModels = DetectedProvider(
            id: "claude",
            kind: "claude-cli",
            name: "Claude",
            state: .ready,
            models: [ProviderModelInfo(id: "m1", name: "One"), ProviderModelInfo(id: "m2", name: "Two")],
            suggestedModel: "m2"
        )
        let detectedNoModels = DetectedProvider(
            id: "codex",
            kind: "codex-cli",
            name: "Codex",
            state: .unverified,
            models: [],
            suggestedModel: "suggested"
        )
        let unusable = DetectedProvider(
            id: "vibe",
            kind: "vibe-cli",
            name: "Vibe",
            state: .needsStep
        )
        service.setDetectedProviders([detectedWithModels, detectedNoModels, unusable])
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        await model.start()

        model.keyText = "stale"
        model.nameText = "stale"
        model.addressText = "stale"
        model.modelText = "stale"
        model.selectedModel = "stale"
        model.typesModel = true
        await model.choose(.preset(anthropic))
        #expect(model.step == .key)
        #expect(model.choice == .preset(anthropic))
        #expect(model.nameText == "Anthropic")
        #expect(model.addressText == anthropic.baseUrl)
        #expect(model.keyText.isEmpty)
        #expect(model.modelText.isEmpty)
        #expect(model.selectedModel == nil)
        #expect(!model.typesModel)
        #expect(model.check == nil)
        #expect(model.models.isEmpty)
        #expect(model.problem == nil)

        model.keyText = "value-one"
        await model.choose(.custom)
        #expect(model.step == .key)
        #expect(model.choice == .custom)
        #expect(model.keyText.isEmpty)
        #expect(model.nameText.isEmpty)
        #expect(model.addressText.isEmpty)

        let beforeIgnored = model.choice
        await model.choose(.detected(unusable))
        #expect(model.choice == beforeIgnored)
        #expect(model.step == .key)

        await model.choose(.detected(detectedWithModels))
        #expect(model.step == .model)
        #expect(model.choice == .detected(detectedWithModels))
        #expect(model.models == detectedWithModels.models)
        #expect(model.selectedModel == "m2")
        #expect(model.check == nil)
        #expect(!model.typesModel)

        await model.choose(.detected(detectedNoModels))
        #expect(model.step == .model)
        #expect(model.models.isEmpty)
        #expect(model.selectedModel == "suggested")
        #expect(model.modelText == "suggested")
        #expect(model.typesModel)

        service.enqueueCheckReply(.passed(result(models: ["m1", "m2"], suggested: "m2")))
        await model.choose(.saved(saved))
        #expect(model.step == .checking)
        #expect(model.check == result(models: ["m1", "m2"], suggested: "m2"))
        #expect(model.models.map(\.id) == ["m1", "m2"])
        #expect(model.selectedModel == "m1")
        #expect(service.checkProviderCalls.count == 1)
        #expect(service.checkProviderCalls.first?.check == ProviderCheck(providerId: "saved"))
        model.showModels()
        #expect(model.step == .model)

        let settingsService = FakeTapsService()
        settingsService.setProviderListing(listing(providers: [saved], supportsSetup: true))
        settingsService.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        let settingsManager = try makeManager(settingsService)
        let settingsModel = ProviderSetupModel(
            manager: settingsManager,
            purpose: .settings,
            onUse: { _, _ in nil }
        )
        await settingsModel.start()
        await settingsModel.choose(.saved(saved))
        #expect(settingsModel.step == .model)
        #expect(settingsModel.models.map(\.id) == ["m1"])

        let oldService = FakeTapsService()
        oldService.setProviderListing(listing(providers: [saved], supportsSetup: false))
        let oldManager = try makeManager(oldService)
        let oldModel = ProviderSetupModel(
            manager: oldManager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        await oldModel.start()
        await oldModel.choose(.saved(saved))
        #expect(oldModel.step == .model)
        #expect(oldModel.typesModel)
        #expect(oldModel.modelText == "m1")
        #expect(oldModel.check == nil)
        #expect(oldService.checkProviderCalls.isEmpty)
    }

    @Test func canContinueRules() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(
            providers: [],
            presets: [anthropic, ollama],
            supportsSetup: true
        ))
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        await model.start()

        await model.choose(.preset(anthropic))
        #expect(!model.canContinue)
        model.keyText = "   "
        #expect(!model.canContinue)
        model.keyText = "value-one"
        #expect(model.canContinue)
        model.addressText = "   "
        #expect(!model.canContinue)
        model.addressText = anthropic.baseUrl
        #expect(model.canContinue)

        await model.choose(.preset(ollama))
        #expect(model.canContinue)
        model.addressText = ""
        #expect(!model.canContinue)
        model.addressText = ollama.baseUrl
        #expect(model.canContinue)

        await model.choose(.custom)
        model.addressText = "https://api.example.com/v1"
        model.keyText = "value-one"
        #expect(!model.canContinue)
        model.nameText = "   "
        #expect(!model.canContinue)
        model.nameText = "Mine"
        #expect(model.canContinue)
        model.keyText = ""
        #expect(model.canContinue)

        let detected = DetectedProvider(
            id: "claude",
            kind: "claude-cli",
            name: "Claude",
            state: .ready,
            models: [ProviderModelInfo(id: "m1", name: "One")],
            suggestedModel: nil
        )
        await model.choose(.detected(detected))
        #expect(model.step == .model)
        model.selectedModel = "a"
        model.typesModel = false
        #expect(model.canContinue)
        model.selectedModel = ""
        #expect(!model.canContinue)
        model.selectedModel = String(repeating: "x", count: 201)
        #expect(!model.canContinue)
        model.selectedModel = String(repeating: "x", count: 200)
        #expect(model.canContinue)
        model.typesModel = true
        model.modelText = "typed"
        #expect(model.canContinue)
        model.modelText = "   "
        #expect(!model.canContinue)
    }

    @Test func oldServerUsesNoCheckAndTypesTheModel() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [anthropic], supportsSetup: false))
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        await model.start()
        await model.choose(.preset(anthropic))
        model.keyText = "value-one"
        await model.continueFromKey()
        #expect(model.step == .model)
        #expect(model.typesModel)
        #expect(model.check == nil)
        #expect(service.checkProviderCalls.isEmpty)

        let readOnlyService = FakeTapsService()
        readOnlyService.setProviderListing(listing(
            presets: [anthropic],
            canManage: false,
            supportsSetup: true
        ))
        let readOnlyManager = try makeManager(readOnlyService)
        let readOnlyModel = ProviderSetupModel(
            manager: readOnlyManager,
            purpose: .settings,
            onUse: { _, _ in nil }
        )
        await readOnlyModel.start()
        await readOnlyModel.choose(.preset(anthropic))
        readOnlyModel.keyText = "value-one"
        await readOnlyModel.continueFromKey()
        #expect(readOnlyModel.step == .model)
        #expect(readOnlyModel.typesModel)
        #expect(readOnlyService.checkProviderCalls.isEmpty)
    }

    @Test func continueFromKeyChecksAndFirstRunWaitsForShowModels() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [anthropic]))
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        await model.start()
        await model.choose(.preset(anthropic))
        model.keyText = " value-one "

        let gate = AsyncGate()
        service.setCheckProviderGate(gate)
        let expected = result(models: ["m1", "m2"], suggested: "m2")
        service.enqueueCheckReply(.passed(expected))
        let task = Task {
            await model.continueFromKey()
        }
        await waitUntil { service.checkProviderCalls.count == 1 && model.activity == .checking }
        #expect(model.step == .checking)
        #expect(model.activity == .checking)
        #expect(!model.canContinue)
        gate.open()
        await task.value
        #expect(model.step == .checking)
        #expect(model.activity == .idle)
        #expect(model.check == expected)
        #expect(model.models.map(\.id) == ["m1", "m2"])
        #expect(model.selectedModel == "m2")
        #expect(!model.typesModel)
        #expect(model.problem == nil)
        #expect(service.checkProviderCalls.map(\.check) == [
            ProviderCheck(
                kind: "chat-completions",
                baseUrl: anthropic.baseUrl,
                apiKey: .set("value-one")
            ),
        ])
        model.showModels()
        #expect(model.step == .model)
    }

    @Test func continueFromKeyWithNoKeySendsKeepAndNoModelsTypesTheModel() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [ollama]))
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        await model.start()
        await model.choose(.preset(ollama))
        #expect(model.keyText.isEmpty)
        let expected = result(models: [], suggested: nil, keyVerified: false)
        service.enqueueCheckReply(.passed(expected))
        await model.continueFromKey()
        #expect(model.step == .checking)
        #expect(model.check == expected)
        #expect(model.models.isEmpty)
        #expect(model.selectedModel == nil)
        #expect(model.typesModel)
        #expect(service.checkProviderCalls.map(\.check) == [
            ProviderCheck(kind: "chat-completions", baseUrl: ollama.baseUrl, apiKey: .keep),
        ])
        model.showModels()
        #expect(model.step == .model)
        #expect(!model.canContinue)
        model.modelText = "local-model"
        #expect(model.canContinue)
    }

    @Test func settingsChecksInPlaceAndGoesStraightToModel() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [anthropic]))
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .settings,
            onUse: { _, _ in nil }
        )
        await model.start()
        await model.choose(.preset(anthropic))
        model.keyText = "value-one"
        let gate = AsyncGate()
        service.setCheckProviderGate(gate)
        let expected = result(models: ["m1"], suggested: "m1")
        service.enqueueCheckReply(.passed(expected))
        let task = Task {
            await model.continueFromKey()
        }
        await waitUntil { service.checkProviderCalls.count == 1 && model.activity == .checking }
        #expect(model.step == .key)
        #expect(!model.canContinue)
        gate.open()
        await task.value
        #expect(model.step == .model)
        #expect(model.check == expected)
        #expect(model.models.map(\.id) == ["m1"])
        #expect(model.selectedModel == "m1")
        #expect(model.activity == .idle)
    }

    @Test func refusalFailedRetryAndChangingFields() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [anthropic]))
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        await model.start()
        await model.choose(.preset(anthropic))
        model.keyText = "value-one"
        service.enqueueCheckReply(.refused(code: "provider_auth", message: "Server message."))
        await model.continueFromKey()
        #expect(model.step == .checking)
        #expect(model.check == nil)
        #expect(model.problem == "Anthropic did not accept this key. Check that you copied all of it.")
        #expect(model.problemIsKey)
        #expect(model.activity == .idle)
        #expect(!model.problem!.contains("value-one"))

        let retryResult = result(models: ["m1"], suggested: "m1")
        service.enqueueCheckReply(.passed(retryResult))
        await model.retryCheck()
        #expect(model.problem == nil)
        #expect(!model.problemIsKey)
        #expect(model.check == retryResult)
        #expect(model.models.map(\.id) == ["m1"])
        #expect(service.checkProviderCalls.count == 2)
        #expect(service.checkProviderCalls[0].check == service.checkProviderCalls[1].check)
        #expect(model.step == .checking)
        model.showModels()
        #expect(model.step == .model)

        model.back()
        #expect(model.step == .key)
        model.keyText = "value-two"
        #expect(model.check == nil)
        #expect(model.models.isEmpty)
        #expect(model.selectedModel == nil)
        #expect(model.problem == nil)

        service.enqueueCheckReply(.refused(code: "provider_rate_limited", message: ""))
        await model.continueFromKey()
        #expect(model.problem == "Anthropic is refusing requests for now. Check your limits there, then try again.")
        #expect(!model.problemIsKey)
        #expect(model.back())
        #expect(model.step == .key)
        model.keyText = "value-three"
        #expect(model.problem == nil)

        service.enqueueCheckReply(.refused(code: "provider_auth", message: "Server message."))
        await model.continueFromKey()
        #expect(model.problem == "Anthropic did not accept this key. Check that you copied all of it.")
        #expect(model.back())
        #expect(model.step == .key)
        model.addressText = "https://other.example.com/v1"
        #expect(model.problem == nil)
        #expect(model.check == nil)
        #expect(model.models.isEmpty)

        await model.choose(.preset(anthropic))
        model.keyText = "value-one"
        service.enqueueCheckReply(.passed(retryResult))
        await model.continueFromKey()
        #expect(model.check == retryResult)
        model.nameText = "Another Name"
        #expect(model.check == nil)
        #expect(model.models.isEmpty)
        #expect(model.selectedModel == nil)

        #expect(model.back())
        #expect(model.step == .key)
        service.setCheckProviderError(.unreachable(.cannotConnectToHost))
        await model.continueFromKey()
        #expect(model.problem == "Can't reach the server. Check that it is running and that this device is on the same network.")
        #expect(!model.problemIsKey)
    }

    @Test func modelChoiceClearsProblem() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [anthropic]))
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        await model.start()
        await model.choose(.preset(anthropic))
        model.keyText = "value-one"
        service.enqueueCheckReply(.passed(result(models: ["m1", "m2"], suggested: "m1")))
        await model.continueFromKey()
        model.showModels()
        #expect(model.selectedModel == "m1")
        service.enqueueCheckReply(.refused(code: "model_not_usable", message: "Nope."))
        await model.finish(use: true)
        #expect(model.problem == "This model can't be used with Taps. Choose another one.")
        model.selectedModel = "m2"
        #expect(model.problem == nil)
        #expect(!model.problemIsKey)
        service.enqueueCheckReply(.refused(code: "model_not_usable", message: "Nope."))
        await model.finish(use: true)
        #expect(model.problem != nil)
        model.modelText = "typed"
        #expect(model.problem == nil)
    }

    @Test func preselectionOrderIsCurrentSavedDefaultThenSuggested() async throws {
        let saved = Provider(
            id: "api",
            name: "API",
            kind: "chat-completions",
            available: true,
            source: "managed",
            enabled: true,
            baseUrl: "https://api.example.com/v1",
            hasApiKey: true,
            defaultModel: "d"
        )

        func selected(
            current: ProviderSetupModel.CurrentModel?,
            defaultModel: String?,
            result: ProviderCheckResult
        ) async throws -> String? {
            let service = FakeTapsService()
            var provider = saved
            if let defaultModel {
                provider = Provider(
                    id: saved.id,
                    name: saved.name,
                    kind: saved.kind,
                    available: saved.available,
                    source: saved.source,
                    enabled: saved.enabled,
                    baseUrl: saved.baseUrl,
                    hasApiKey: saved.hasApiKey,
                    apiKeyPreview: saved.apiKeyPreview,
                    defaultModel: defaultModel
                )
            }
            service.setProviderListing(listing(providers: [provider], supportsSetup: true))
            service.enqueueCheckReply(.passed(result))
            let manager = try makeManager(service)
            let model = ProviderSetupModel(
                manager: manager,
                purpose: .settings,
                current: current,
                onUse: { _, _ in nil }
            )
            await model.start()
            await model.choose(.saved(provider))
            return model.selectedModel
        }

        let models = ["c", "d", "s"]
        let currentResult = result(models: models, suggested: "s")
        #expect(try await selected(
            current: .init(provider: "api", model: "c"),
            defaultModel: "d",
            result: currentResult
        ) == "c")
        #expect(try await selected(
            current: .init(provider: "api", model: "missing"),
            defaultModel: "d",
            result: currentResult
        ) == "d")
        #expect(try await selected(
            current: .init(provider: "api", model: "missing"),
            defaultModel: "missing",
            result: currentResult
        ) == "s")
        #expect(try await selected(
            current: .init(provider: "other", model: "c"),
            defaultModel: "missing",
            result: currentResult
        ) == "s")
        #expect(try await selected(
            current: .init(provider: "api", model: "missing"),
            defaultModel: "missing",
            result: result(models: models, suggested: "missing")
        ) == nil)
    }

    @Test func preselectionRequiresTheModelToBeInTheList() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(providers: [], presets: [anthropic]))
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            current: .init(provider: "anthropic", model: "current-missing"),
            onUse: { _, _ in nil }
        )
        await model.start()
        await model.choose(.preset(anthropic))
        model.keyText = "value-one"
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "current-missing")))
        await model.continueFromKey()
        #expect(model.selectedModel == nil)
    }

    @Test func finishChecksWithModelThenSavesAndUses() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [anthropic]))
        let manager = try makeManager(service)
        var used: [(String, String)] = []
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { provider, modelID in
                used.append((provider, modelID))
                return nil
            }
        )
        await model.start()
        await model.choose(.preset(anthropic))
        model.keyText = "value-one"
        service.enqueueCheckReply(.passed(result(models: ["m1", "m2"], suggested: "m2")))
        await model.continueFromKey()
        model.showModels()
        #expect(model.step == .model)
        #expect(model.selectedModel == "m2")
        #expect(service.createProviderCalls.isEmpty)
        #expect(used.isEmpty)

        service.enqueueCheckReply(.passed(result(models: ["m1", "m2"], suggested: "m2", replied: true)))
        await model.finish(use: true)
        #expect(service.checkProviderCalls.map(\.check) == [
            ProviderCheck(
                kind: "chat-completions",
                baseUrl: anthropic.baseUrl,
                apiKey: .set("value-one")
            ),
            ProviderCheck(
                kind: "chat-completions",
                baseUrl: anthropic.baseUrl,
                model: "m2",
                apiKey: .set("value-one")
            ),
        ])
        #expect(service.createProviderCalls.count == 1)
        #expect(service.createProviderCalls.first?.provider == ProviderCreate(
            kind: "chat-completions",
            name: "Anthropic",
            baseUrl: anthropic.baseUrl,
            apiKey: "value-one",
            defaultModel: "m2"
        ))
        #expect(used.count == 1)
        #expect(used.first?.0 == "anthropic")
        #expect(used.first?.1 == "m2")
        #expect(model.isFinished)
        #expect(model.keyText.isEmpty)
        #expect(model.activity == .idle)
        if case .saved(let provider) = model.choice {
            #expect(provider.id == "anthropic")
        } else {
            Issue.record("Expected the new provider to become the saved choice")
        }
    }

    @Test func finishWithNoKeyPresetKeepsTheKeyAndSavesWithoutAKey() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [ollama]))
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        await model.start()
        await model.choose(.preset(ollama))
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        await model.continueFromKey()
        model.showModels()
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        await model.finish(use: true)
        #expect(service.checkProviderCalls.count == 2)
        #expect(service.checkProviderCalls.last?.check == ProviderCheck(
            kind: "chat-completions",
            baseUrl: ollama.baseUrl,
            model: "m1",
            apiKey: .keep
        ))
        #expect(service.createProviderCalls.first?.provider == ProviderCreate(
            kind: "chat-completions",
            name: "Ollama",
            baseUrl: ollama.baseUrl,
            defaultModel: "m1"
        ))
        #expect(model.isFinished)
    }

    @Test func finishForSavedProviderChecksByIdAndDoesNotSave() async throws {
        let saved = Provider(
            id: "api",
            name: "API",
            kind: "chat-completions",
            available: true,
            source: "managed",
            enabled: true,
            baseUrl: "https://api.example.com/v1",
            hasApiKey: true,
            defaultModel: "m1"
        )
        let service = FakeTapsService()
        service.setProviderListing(listing(providers: [saved], supportsSetup: true))
        let manager = try makeManager(service)
        var used: [(String, String)] = []
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .settings,
            onUse: { provider, modelID in
                used.append((provider, modelID))
                return nil
            }
        )
        await model.start()
        service.enqueueCheckReply(.passed(result(models: ["m1", "m2"], suggested: "m2")))
        await model.choose(.saved(saved))
        #expect(model.step == .model)
        #expect(model.selectedModel == "m1")
        service.enqueueCheckReply(.passed(result(models: ["m1", "m2"], suggested: "m2")))
        await model.finish(use: true)
        #expect(service.checkProviderCalls.map(\.check) == [
            ProviderCheck(providerId: "api"),
            ProviderCheck(providerId: "api", model: "m1"),
        ])
        #expect(service.createProviderCalls.isEmpty)
        #expect(service.updateProviderCalls.isEmpty)
        #expect(used.count == 1)
        #expect(used.first?.0 == "api")
        #expect(used.first?.1 == "m1")
        #expect(model.isFinished)

        let oldService = FakeTapsService()
        oldService.setProviderListing(listing(providers: [saved], supportsSetup: false))
        let oldManager = try makeManager(oldService)
        var oldUsed: [(String, String)] = []
        let oldModel = ProviderSetupModel(
            manager: oldManager,
            purpose: .settings,
            onUse: { provider, modelID in
                oldUsed.append((provider, modelID))
                return nil
            }
        )
        await oldModel.start()
        await oldModel.choose(.saved(saved))
        #expect(oldModel.step == .model)
        #expect(oldModel.typesModel)
        #expect(oldModel.modelText == "m1")
        await oldModel.finish(use: true)
        #expect(oldService.checkProviderCalls.isEmpty)
        #expect(oldService.createProviderCalls.isEmpty)
        #expect(oldService.updateProviderCalls.isEmpty)
        #expect(oldUsed.first?.0 == "api")
        #expect(oldUsed.first?.1 == "m1")
        #expect(oldModel.isFinished)
    }

    @Test func detectedProviderReusesTheSavedProviderAndUsesKindChecksOtherwise() async throws {
        let saved = Provider(
            id: "p1",
            name: "Existing",
            kind: "claude-cli",
            available: true,
            source: "managed",
            enabled: true,
            defaultModel: "m1"
        )
        let detected = DetectedProvider(
            id: "d1",
            kind: "claude-cli",
            name: "Claude",
            state: .ready,
            models: [ProviderModelInfo(id: "m1", name: "One")],
            suggestedModel: "m1",
            providerId: "p1"
        )
        let service = FakeTapsService()
        service.setProviderListing(listing(providers: [saved], supportsSetup: true))
        service.setDetectedProviders([detected])
        let manager = try makeManager(service)
        var used: [(String, String)] = []
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { provider, modelID in
                used.append((provider, modelID))
                return nil
            }
        )
        await model.start()
        await model.choose(.detected(detected))
        #expect(model.selectedModel == "m1")
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        await model.finish(use: true)
        #expect(service.checkProviderCalls.map(\.check) == [
            ProviderCheck(providerId: "p1", model: "m1"),
        ])
        #expect(service.createProviderCalls.isEmpty)
        #expect(used.first?.0 == "p1")
        #expect(used.first?.1 == "m1")
        if case .saved(let provider) = model.choice {
            #expect(provider.id == "p1")
        } else {
            Issue.record("Expected the detected entry to resolve to the saved provider")
        }

        let cliDetected = DetectedProvider(
            id: "codex",
            kind: "codex-cli",
            name: "Codex",
            state: .ready,
            models: [ProviderModelInfo(id: "m2", name: "Two")],
            suggestedModel: "m2"
        )
        let cliService = FakeTapsService()
        cliService.setProviderListing(listing(supportsSetup: true))
        cliService.setDetectedProviders([cliDetected])
        let cliManager = try makeManager(cliService)
        var cliUsed: [(String, String)] = []
        let cliModel = ProviderSetupModel(
            manager: cliManager,
            purpose: .firstRun,
            onUse: { provider, modelID in
                cliUsed.append((provider, modelID))
                return nil
            }
        )
        await cliModel.start()
        await cliModel.choose(.detected(cliDetected))
        cliService.enqueueCheckReply(.passed(result(models: ["m2"], suggested: "m2")))
        await cliModel.finish(use: true)
        #expect(cliService.checkProviderCalls.map(\.check) == [
            ProviderCheck(kind: "codex-cli", model: "m2"),
        ])
        #expect(cliService.createProviderCalls.first?.provider == ProviderCreate(
            kind: "codex-cli",
            name: "Codex",
            defaultModel: "m2"
        ))
        #expect(cliUsed.first?.0 == "codex-cli")
        #expect(cliUsed.first?.1 == "m2")

        let ollamaDetected = DetectedProvider(
            id: "ollama",
            kind: "chat-completions",
            preset: "ollama",
            name: "Ollama",
            baseUrl: "http://127.0.0.1:11434/v1",
            state: .ready,
            models: [ProviderModelInfo(id: "m3", name: "Three")],
            suggestedModel: "m3"
        )
        let ollamaService = FakeTapsService()
        ollamaService.setProviderListing(listing(supportsSetup: true))
        ollamaService.setDetectedProviders([ollamaDetected])
        let ollamaManager = try makeManager(ollamaService)
        var ollamaUsed: [(String, String)] = []
        let ollamaModel = ProviderSetupModel(
            manager: ollamaManager,
            purpose: .firstRun,
            onUse: { provider, modelID in
                ollamaUsed.append((provider, modelID))
                return nil
            }
        )
        await ollamaModel.start()
        await ollamaModel.choose(.detected(ollamaDetected))
        ollamaService.enqueueCheckReply(.passed(result(models: ["m3"], suggested: "m3")))
        await ollamaModel.finish(use: true)
        #expect(ollamaService.checkProviderCalls.map(\.check) == [
            ProviderCheck(
                kind: "chat-completions",
                baseUrl: "http://127.0.0.1:11434/v1",
                model: "m3"
            ),
        ])
        #expect(ollamaService.createProviderCalls.first?.provider == ProviderCreate(
            kind: "chat-completions",
            name: "Ollama",
            baseUrl: "http://127.0.0.1:11434/v1",
            defaultModel: "m3"
        ))
        #expect(ollamaUsed.first?.0 == "ollama")
        #expect(ollamaUsed.first?.1 == "m3")
    }

    @Test func disabledSavedProviderIsNotReused() async throws {
        let saved = Provider(
            id: "p1",
            name: "Existing",
            kind: "claude-cli",
            available: true,
            source: "managed",
            enabled: false,
            defaultModel: "m1"
        )
        let detected = DetectedProvider(
            id: "d1",
            kind: "claude-cli",
            name: "Claude",
            state: .ready,
            models: [ProviderModelInfo(id: "m1", name: "One")],
            suggestedModel: "m1",
            providerId: "p1"
        )
        let service = FakeTapsService()
        service.setProviderListing(listing(providers: [saved], supportsSetup: true))
        service.setDetectedProviders([detected])
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        await model.start()
        await model.choose(.detected(detected))
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        await model.finish(use: true)
        #expect(service.checkProviderCalls.map(\.check) == [
            ProviderCheck(kind: "claude-cli", model: "m1"),
        ])
        #expect(service.createProviderCalls.count == 1)
    }

    @Test func finishRefusalSavesNothingUntilAModelPasses() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [anthropic]))
        let manager = try makeManager(service)
        var used: [(String, String)] = []
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { provider, modelID in
                used.append((provider, modelID))
                return nil
            }
        )
        await model.start()
        await model.choose(.preset(anthropic))
        model.keyText = "value-one"
        service.enqueueCheckReply(.passed(result(models: ["m1", "m2"], suggested: "m1")))
        await model.continueFromKey()
        model.showModels()
        service.enqueueCheckReply(.refused(code: "model_not_usable", message: "Nope."))
        await model.finish(use: true)
        #expect(model.problem == "This model can't be used with Taps. Choose another one.")
        #expect(!model.isFinished)
        #expect(service.createProviderCalls.isEmpty)
        #expect(used.isEmpty)
        #expect(service.checkProviderCalls.count == 2)
        #expect(service.checkProviderCalls.last?.check == ProviderCheck(
            kind: "chat-completions",
            baseUrl: anthropic.baseUrl,
            model: "m1",
            apiKey: .set("value-one")
        ))
        #expect(!model.problem!.contains("value-one"))

        model.selectedModel = "m2"
        #expect(model.problem == nil)
        service.enqueueCheckReply(.passed(result(models: ["m1", "m2"], suggested: "m1")))
        await model.finish(use: true)
        #expect(model.isFinished)
        #expect(service.createProviderCalls.count == 1)
        #expect(used.count == 1)
    }

    @Test func finishRemembersThePassedModelAcrossLaterFailures() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [anthropic]))
        let manager = try makeManager(service)
        var useCalls = 0
        var useProblems: [ConnectionProblem?] = [.cannotReach, nil]
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in
                useCalls += 1
                if useProblems.isEmpty {
                    return nil
                }
                return useProblems.removeFirst()
            }
        )
        await model.start()
        await model.choose(.preset(anthropic))
        model.keyText = "value-one"
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        await model.continueFromKey()
        model.showModels()

        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        service.setCreateProviderError(.server(status: 500, code: "internal_error", message: "Busy."))
        await model.finish(use: true)
        #expect(model.problem == "Busy.")
        #expect(model.activity == .idle)
        #expect(!model.isFinished)
        #expect(service.checkProviderCalls.count == 2)
        #expect(service.createProviderCalls.count == 1)
        #expect(useCalls == 0)

        service.setCreateProviderError(nil)
        await model.finish(use: true)
        #expect(service.checkProviderCalls.count == 2)
        #expect(service.createProviderCalls.count == 2)
        #expect(useCalls == 1)
        #expect(model.problem == "Can't reach the server. Check that it is running and that this device is on the same network.")
        #expect(model.activity == .idle)
        #expect(!model.isFinished)
        if case .saved = model.choice {
            // The provider is remembered so a retry never creates another.
        } else {
            Issue.record("Expected a saved provider after the second save")
        }

        await model.finish(use: true)
        #expect(service.checkProviderCalls.count == 2)
        #expect(service.createProviderCalls.count == 2)
        #expect(useCalls == 2)
        #expect(model.problem == nil)
        #expect(model.isFinished)
        #expect(model.keyText.isEmpty)
    }

    @Test func keyCheckAsksForTheAdminTokenAndStoresATypedOne() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [anthropic], requiresAdminToken: true))
        let tokenStore = MemoryAdminTokenStore()
        let manager = try makeManager(service, tokenStore: tokenStore)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .settings,
            onUse: { _, _ in nil }
        )
        await model.start()
        await model.choose(.preset(anthropic))
        model.keyText = "value-one"
        await model.continueFromKey()
        #expect(service.checkProviderCalls.isEmpty)
        #expect(model.problem == "Enter the admin token.")
        #expect(!model.problemIsKey)
        #expect(manager.needsAdminToken)
        #expect(model.step == .key)
        #expect(model.activity == .idle)

        manager.tokenText = "admin-secret"
        let expected = result(models: ["m1"], suggested: "m1")
        service.enqueueCheckReply(.passed(expected))
        await model.continueFromKey()
        #expect(service.checkProviderCalls.first?.adminToken == "admin-secret")
        #expect(tokenStore.token(for: try makeAddress()) == "admin-secret")
        #expect(manager.tokenText.isEmpty)
        #expect(!manager.needsAdminToken)
        #expect(model.step == .model)
        #expect(model.check == expected)
    }

    @Test func finishNeedsAdminTokenAfter401() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [anthropic], requiresAdminToken: true))
        let tokenStore = MemoryAdminTokenStore()
        let manager = try makeManager(service, tokenStore: tokenStore)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        await model.start()
        #expect(manager.needsAdminToken)
        await model.choose(.preset(anthropic))
        model.keyText = "value-one"
        manager.tokenText = "admin-secret"
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        await model.continueFromKey()
        #expect(service.checkProviderCalls.first?.adminToken == "admin-secret")
        #expect(tokenStore.token(for: try makeAddress()) == "admin-secret")
        #expect(manager.tokenText.isEmpty)
        #expect(!manager.needsAdminToken)
        model.showModels()

        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        service.setCheckProviderError(.server(
            status: 401,
            code: "admin_token_invalid",
            message: "The admin token is not correct."
        ))
        await model.finish(use: true)
        #expect(model.problem == "The admin token is not correct.")
        #expect(manager.needsAdminToken)
        #expect(model.activity == .idle)
        #expect(service.createProviderCalls.isEmpty)
        #expect(!model.isFinished)

        service.setCheckProviderError(nil)
        manager.tokenText = "new-secret"
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        await model.finish(use: true)
        #expect(service.checkProviderCalls.count == 3)
        #expect(service.checkProviderCalls.last?.adminToken == "new-secret")
        #expect(service.createProviderCalls.count == 1)
        #expect(service.createProviderCalls.first?.adminToken == "new-secret")
        #expect(model.isFinished)
    }

    @Test func finishUseFalseSkipsUseAndStillSaves() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [anthropic]))
        let manager = try makeManager(service)
        var useCalls = 0
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .settings,
            onUse: { _, _ in
                useCalls += 1
                return nil
            }
        )
        await model.start()
        await model.choose(.preset(anthropic))
        model.keyText = "value-one"
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        await model.continueFromKey()
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        await model.finish(use: false)
        #expect(useCalls == 0)
        #expect(service.createProviderCalls.count == 1)
        #expect(model.isFinished)
        #expect(model.keyText.isEmpty)
    }

    @Test func onlyProviderCountsOtherEnabledAndAvailableProviders() async throws {
        let active = Provider(
            id: "active",
            name: "Active",
            kind: "chat-completions",
            available: true,
            source: "managed",
            enabled: true
        )
        let disabled = Provider(
            id: "disabled",
            name: "Disabled",
            available: true,
            source: "managed",
            enabled: false
        )
        let service = FakeTapsService()
        service.setProviderListing(listing(providers: [active], presets: [anthropic]))
        let detected = DetectedProvider(
            id: "claude",
            kind: "claude-cli",
            name: "Claude",
            state: .ready,
            providerId: "active"
        )
        service.setDetectedProviders([detected])
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .settings,
            onUse: { _, _ in nil }
        )
        await model.start()
        await model.choose(.preset(anthropic))
        #expect(!model.onlyProvider)
        await model.choose(.saved(active))
        #expect(model.onlyProvider)
        await model.choose(.detected(detected))
        #expect(model.onlyProvider)

        let emptyService = FakeTapsService()
        emptyService.setProviderListing(listing(providers: [disabled]))
        let emptyManager = try makeManager(emptyService)
        let emptyModel = ProviderSetupModel(
            manager: emptyManager,
            purpose: .settings,
            onUse: { _, _ in nil }
        )
        await emptyModel.start()
        #expect(emptyModel.onlyProvider)
        await emptyModel.choose(.preset(anthropic))
        #expect(emptyModel.onlyProvider)
    }

    @Test func backNavigationAndClearingTheKey() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [anthropic]))
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        await model.start()
        #expect(!model.back())
        await model.choose(.preset(anthropic))
        model.keyText = "value-one"
        #expect(model.back())
        #expect(model.step == .choose)
        #expect(model.keyText.isEmpty)
        #expect(!model.back())

        await model.choose(.preset(anthropic))
        model.keyText = "value-one"
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        await model.continueFromKey()
        #expect(model.step == .checking)
        #expect(model.back())
        #expect(model.step == .key)
        #expect(model.keyText == "value-one")

        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        await model.continueFromKey()
        model.showModels()
        #expect(model.step == .model)
        #expect(model.back())
        #expect(model.step == .key)

        let detected = DetectedProvider(
            id: "claude",
            kind: "claude-cli",
            name: "Claude",
            state: .ready,
            models: [ProviderModelInfo(id: "m1", name: "One")],
            suggestedModel: "m1"
        )
        await model.choose(.detected(detected))
        #expect(model.step == .model)
        #expect(model.back())
        #expect(model.step == .choose)

        let saved = Provider(
            id: "api",
            name: "API",
            kind: "chat-completions",
            available: true,
            source: "managed",
            enabled: true,
            defaultModel: "m1"
        )
        service.setProviderListing(listing(providers: [saved], supportsSetup: true))
        await manager.load()
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        await model.choose(.saved(saved))
        #expect(model.step == .checking)
        #expect(model.back())
        #expect(model.step == .choose)
    }

    @Test func backIsRefusedWhileTryingOrSaving() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [anthropic]))
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        await model.start()
        await model.choose(.preset(anthropic))
        model.keyText = "value-one"
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        await model.continueFromKey()
        model.showModels()

        let checkGate = AsyncGate()
        service.setCheckProviderGate(checkGate)
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        let checking = Task {
            await model.finish(use: true)
        }
        await waitUntil { model.activity == .trying && service.checkProviderCalls.count == 2 }
        #expect(model.back())
        #expect(model.step == .model)
        #expect(model.activity == .trying)
        checkGate.open()
        await checking.value
        #expect(model.isFinished)

        service.setCheckProviderGate(nil)
        let secondModel = ProviderSetupModel(
            manager: manager,
            purpose: .settings,
            onUse: { _, _ in nil }
        )
        await secondModel.choose(.preset(anthropic))
        secondModel.keyText = "value-one"
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        await secondModel.continueFromKey()
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        let saveGate = AsyncGate()
        service.setCreateProviderGate(saveGate)
        let saving = Task {
            await secondModel.finish(use: false)
        }
        await waitUntil { secondModel.activity == .saving && service.createProviderCalls.count == 2 }
        #expect(secondModel.back())
        #expect(secondModel.step == .model)
        #expect(secondModel.activity == .saving)
        saveGate.open()
        await saving.value
        #expect(secondModel.isFinished)
    }

    @Test func staleCheckResultAfterBackIsDropped() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [anthropic]))
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        await model.start()
        await model.choose(.preset(anthropic))
        model.keyText = "value-one"
        let gate = AsyncGate()
        service.setCheckProviderGate(gate)
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        let task = Task {
            await model.continueFromKey()
        }
        await waitUntil { service.checkProviderCalls.count == 1 && model.activity == .checking }
        #expect(model.step == .checking)
        #expect(model.back())
        #expect(model.step == .key)
        #expect(model.activity == .idle)
        gate.open()
        await task.value
        #expect(model.step == .key)
        #expect(model.activity == .idle)
        #expect(model.check == nil)
        #expect(model.models.isEmpty)
        #expect(model.selectedModel == nil)
        #expect(model.problem == nil)
    }

    @Test func cancelClearsTheKeyDropsStaleChecksAndResetsActivity() async throws {
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [anthropic]))
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        await model.start()
        await model.choose(.preset(anthropic))
        model.keyText = "value-one"
        let gate = AsyncGate()
        service.setCheckProviderGate(gate)
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        let task = Task {
            await model.continueFromKey()
        }
        await waitUntil { service.checkProviderCalls.count == 1 && model.activity == .checking }
        model.cancel()
        #expect(model.keyText.isEmpty)
        #expect(model.activity == .idle)
        gate.open()
        await task.value
        #expect(model.activity == .idle)
        #expect(model.check == nil)
        #expect(model.models.isEmpty)
        #expect(model.selectedModel == nil)
        #expect(model.problem == nil)
    }

    @Test func problemTextsNeverContainTheKeyAndFollowCodes() async throws {
        let cases: [(String, String, String, Bool)] = [
            (
                "provider_auth",
                "Server message.",
                "Anthropic did not accept this key. Check that you copied all of it.",
                true
            ),
            (
                "provider_rate_limited",
                "",
                "Anthropic is refusing requests for now. Check your limits there, then try again.",
                false
            ),
            (
                "provider_credit",
                "",
                "Anthropic asks for more credit. Check your balance there.",
                false
            ),
            (
                "provider_unreachable",
                "",
                "Your server could not reach Anthropic. Try again in a moment.",
                false
            ),
            (
                "provider_unavailable",
                "",
                "Your server could not reach Anthropic. Try again in a moment.",
                false
            ),
            (
                "provider_timeout",
                "",
                "Your server could not reach Anthropic. Try again in a moment.",
                false
            ),
            (
                "model_not_usable",
                "",
                "This model can't be used with Taps. Choose another one.",
                false
            ),
            (
                "provider_protocol",
                "",
                "Anthropic did not answer as expected.",
                false
            ),
            (
                "provider_protocol",
                "Unexpected reply.",
                "Unexpected reply.",
                false
            ),
        ]
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [anthropic]))
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .settings,
            onUse: { _, _ in nil }
        )
        await model.start()
        for (code, message, expected, isKey) in cases {
            await model.choose(.preset(anthropic))
            model.keyText = "value-one"
            service.enqueueCheckReply(.refused(code: code, message: message))
            await model.continueFromKey()
            #expect(model.problem == expected)
            #expect(model.problemIsKey == isKey)
            #expect(model.problem?.contains("value-one") == false)
        }

        let noKeyService = FakeTapsService()
        noKeyService.setProviderListing(listing(presets: [ollama]))
        let noKeyManager = try makeManager(noKeyService)
        let noKeyModel = ProviderSetupModel(
            manager: noKeyManager,
            purpose: .settings,
            onUse: { _, _ in nil }
        )
        await noKeyModel.start()
        await noKeyModel.choose(.preset(ollama))
        noKeyService.enqueueCheckReply(.refused(code: "provider_auth", message: "  "))
        await noKeyModel.continueFromKey()
        #expect(noKeyModel.problem == "Ollama asks for a sign-in or a key.")
        #expect(!noKeyModel.problemIsKey)
    }

    @Test func modelSearchFiltersNameAndIDCaseInsensitively() async throws {
        let detected = DetectedProvider(
            id: "claude",
            kind: "claude-cli",
            name: "Claude",
            state: .ready,
            models: [
                ProviderModelInfo(id: "alpha-1", name: "Fast Model"),
                ProviderModelInfo(id: "beta-2", name: "Smart Model"),
                ProviderModelInfo(id: "gamma-3", name: "Alpha Lite"),
            ],
            suggestedModel: "alpha-1"
        )
        let service = FakeTapsService()
        service.setProviderListing(listing())
        service.setDetectedProviders([detected])
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .firstRun,
            onUse: { _, _ in nil }
        )
        await model.start()
        await model.choose(.detected(detected))
        #expect(model.filteredModels.count == 3)
        model.searchText = "alpha"
        #expect(model.filteredModels.map(\.id) == ["alpha-1", "gamma-3"])
        model.searchText = " SMART "
        #expect(model.filteredModels.map(\.id) == ["beta-2"])
        model.searchText = "missing"
        #expect(model.filteredModels.isEmpty)
        model.searchText = "   "
        #expect(model.filteredModels.count == 3)
    }

    @Test func openAIPresetCreatesResponsesProviderAndKeepsChatCompatibility() async throws {
        let openAI = ProviderPreset(
            id: "openai",
            name: "OpenAI",
            kind: "openai-responses",
            baseUrl: "https://api.openai.com/v1",
            needsKey: true,
            keyUrl: URL(string: "https://example.com/keys")
        )
        let service = FakeTapsService()
        service.setProviderListing(listing(presets: [openAI]))
        let manager = try makeManager(service)
        let model = ProviderSetupModel(
            manager: manager,
            purpose: .settings,
            onUse: { _, _ in nil }
        )
        await model.start()
        await model.choose(.preset(openAI))
        #expect(model.effectiveKind == "openai-responses")
        model.keyText = "key-value"
        model.reasoningEffort = .medium
        service.enqueueCheckReply(.passed(result(models: ["gpt-5"], suggested: "gpt-5")))
        await model.continueFromKey()
        #expect(service.checkProviderCalls.first?.check == ProviderCheck(
            kind: "openai-responses",
            baseUrl: "https://api.openai.com/v1",
            apiKey: .set("key-value"),
            reasoningEffort: .medium
        ))
        service.enqueueCheckReply(.passed(result(models: ["gpt-5"], suggested: "gpt-5")))
        await model.finish(use: false)
        #expect(service.createProviderCalls.first?.provider == ProviderCreate(
            kind: "openai-responses",
            name: "OpenAI",
            baseUrl: "https://api.openai.com/v1",
            apiKey: "key-value",
            defaultModel: "gpt-5",
            reasoningEffort: .medium
        ))
        #expect(service.createProviderCalls.first?.provider.kind == "openai-responses")
        #expect(model.isFinished)

        await model.choose(.custom)
        #expect(model.customKind == "chat-completions")
        #expect(model.reasoningEffort == nil)
        #expect(model.effectiveKind == "chat-completions")
        model.nameText = "Custom Chat"
        model.addressText = "https://api.example.com/v1"
        model.keyText = "key-value"
        model.reasoningEffort = .high
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        await model.continueFromKey()
        #expect(service.checkProviderCalls.last?.check == ProviderCheck(
            kind: "chat-completions",
            baseUrl: "https://api.example.com/v1",
            apiKey: .set("key-value")
        ))
        service.enqueueCheckReply(.passed(result(models: ["m1"], suggested: "m1")))
        await model.finish(use: false)
        #expect(service.createProviderCalls.last?.provider == ProviderCreate(
            kind: "chat-completions",
            name: "Custom Chat",
            baseUrl: "https://api.example.com/v1",
            apiKey: "key-value",
            defaultModel: "m1"
        ))

        await model.choose(.custom)
        model.customKind = "openai-responses"
        #expect(model.effectiveKind == "openai-responses")
        model.nameText = "Custom Responses"
        model.addressText = "https://api.example.com/v1"
        model.keyText = "key-value"
        model.reasoningEffort = .low
        service.enqueueCheckReply(.passed(result(models: ["gpt-5"], suggested: "gpt-5")))
        await model.continueFromKey()
        #expect(service.checkProviderCalls.last?.check == ProviderCheck(
            kind: "openai-responses",
            baseUrl: "https://api.example.com/v1",
            apiKey: .set("key-value"),
            reasoningEffort: .low
        ))
        service.enqueueCheckReply(.passed(result(models: ["gpt-5"], suggested: "gpt-5")))
        await model.finish(use: false)
        #expect(service.createProviderCalls.last?.provider == ProviderCreate(
            kind: "openai-responses",
            name: "Custom Responses",
            baseUrl: "https://api.example.com/v1",
            apiKey: "key-value",
            defaultModel: "gpt-5",
            reasoningEffort: .low
        ))
    }
}
