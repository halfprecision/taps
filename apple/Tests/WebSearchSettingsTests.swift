import Foundation
import Testing
@testable import TapsCore

struct WebSearchClientTests {
    private func makeAddress() throws -> ServerAddress {
        try ServerAddress("http://example.test:8787")
    }

    private let responseJSON = """
    {"search":{
      "activeProvider":"brave",
      "configuredProvider":"brave",
      "provider":"brave",
      "providers":{
        "duckduckgo":{"configured":true,"requiresKey":false},
        "brave":{"configured":true,"requiresKey":true},
        "tavily":{"configured":false,"requiresKey":true},
        "searxng":{"configured":false,"requiresKey":false}
      },
      "timeoutSeconds":15,
      "hasBraveApiKey":true,
      "hasTavilyApiKey":false,
      "braveApiKeySource":"saved",
      "tavilyApiKeySource":"none",
      "searxngUrl":"https://search.example.test",
      "searxngUrlSource":"env",
      "canManage":true,
      "requiresAdminToken":true
    },"fetch":{"enabled":true,"timeoutSeconds":15,"maxResponseBytes":2097152,"maxRedirects":5}}
    """

    @Test func getWebSettingsDecodesAndForwardsAdminToken() async throws {
        let transport = ScriptedTransport(data: { request in
            (Data(responseJSON.utf8), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: try makeAddress(), transport: transport)
        let response = try await client.webSearchSettings()
        #expect(response == WebSearchConfigResponse(search: WebSearchStatus(
            activeProvider: .brave,
            configuredProvider: .brave,
            hasBraveApiKey: true,
            hasTavilyApiKey: false,
            braveApiKeySource: .saved,
            tavilyApiKeySource: .none,
            searxngUrl: "https://search.example.test",
            searxngUrlSource: .env,
            canManage: true,
            requiresAdminToken: true
        )))
        _ = try await client.webSearchSettings(adminToken: "admin-token")

        let requests = transport.requests
        #expect(requests.count == 2)
        #expect(requests[0].method == "GET")
        #expect(requests[0].url.path == "/v1/web")
        #expect(requests[0].headers["Accept"] == "application/json")
        #expect(requests[0].headers["X-Taps-Admin-Token"] == nil)
        #expect(requests[0].body.isEmpty)
        #expect(requests[1].method == "GET")
        #expect(requests[1].url.path == "/v1/web")
        #expect(requests[1].headers["X-Taps-Admin-Token"] == "admin-token")
    }

    @Test func patchWebSettingsEncodesChangesAndOmitsKeep() async throws {
        let transport = ScriptedTransport(data: { request in
            (Data(responseJSON.utf8), makeHTTPResponse(url: request.url))
        })
        let client = TapsClient(address: try makeAddress(), transport: transport)
        let secret = ["test", "brave", "value", "123"].joined(separator: "-")
        let patch = WebSearchSettingsPatch(
            provider: .brave,
            braveApiKey: .set(secret),
            tavilyApiKey: .remove,
            searxngUrl: .set("https://search.example.test/")
        )
        #expect(!patch.isEmpty)

        _ = try await client.updateWebSearchSettings(patch, adminToken: "admin-token")
        let requests = transport.requests
        #expect(requests.count == 1)
        let request = requests[0]
        #expect(request.method == "PATCH")
        #expect(request.url.path == "/v1/web")
        #expect(request.headers["X-Taps-Admin-Token"] == "admin-token")
        #expect(request.headers["Content-Type"] == "application/json")
        let body = try decodeJSONObject(request.body)
        #expect(body == [
            "provider": .string("brave"),
            "braveApiKey": .string(secret),
            "tavilyApiKey": .null,
            "searxngUrl": .string("https://search.example.test/"),
        ])

        let keep = WebSearchSettingsPatch()
        #expect(keep.isEmpty)
        let keepBody = try decodeJSONObject(try JSONEncoder().encode(keep))
        #expect(keepBody == [:])

        let clearBrave = WebSearchSettingsPatch(braveApiKey: .remove)
        #expect(!clearBrave.isEmpty)
        let clearBody = try decodeJSONObject(try JSONEncoder().encode(clearBrave))
        #expect(clearBody == [
            "braveApiKey": .null,
        ])
    }

    @Test func decodesOlderAndUnknownValuesDefensively() throws {
        let older = try decodeModel(
            WebSearchConfigResponse.self,
            from: #"{"search":{"activeProvider":"duckduckgo","configuredProvider":"auto","providers":{},"timeoutSeconds":15}}"#
        )
        #expect(older.search == WebSearchStatus(
            activeProvider: .duckduckgo,
            configuredProvider: .auto,
            hasBraveApiKey: false,
            hasTavilyApiKey: false,
            braveApiKeySource: .none,
            tavilyApiKeySource: .none,
            searxngUrl: nil,
            searxngUrlSource: .none,
            canManage: false,
            requiresAdminToken: false
        ))
        let unknown = try decodeModel(
            WebSearchConfigResponse.self,
            from: #"{"search":{"activeProvider":"future","configuredProvider":"auto","provider":"future","hasBraveApiKey":true,"braveApiKeySource":"future","tavilyApiKeySource":"env","searxngUrl":5,"searxngUrlSource":"bogus","canManage":true}}"#
        )
        #expect(unknown.search.activeProvider == .auto)
        #expect(unknown.search.configuredProvider == .auto)
        #expect(unknown.search.provider == .auto)
        #expect(unknown.search.hasBraveApiKey)
        #expect(unknown.search.braveApiKeySource == .none)
        #expect(unknown.search.tavilyApiKeySource == .env)
        #expect(unknown.search.searxngUrl == nil)
        #expect(unknown.search.searxngUrlSource == .none)
        #expect(unknown.search.canManage)
        let empty = try decodeModel(WebSearchConfigResponse.self, from: "{}")
        #expect(empty == WebSearchConfigResponse())
        let unknownSource = try decodeModel(WebSecretSource.self, from: #""unknown""#)
        #expect(unknownSource == .none)
        #expect(WebSearchProvider.allCases.map(\.displayName) == [
            "Auto", "DuckDuckGo", "Brave", "Tavily", "SearXNG",
        ])
    }
}

@MainActor
struct WebSearchSettingsModelTests {
    private func makeAddress() throws -> ServerAddress {
        try ServerAddress("http://web.test:8787")
    }

    private func makeConfig(
        provider: WebSearchProvider = .auto,
        active: WebSearchProvider = .duckduckgo,
        hasBrave: Bool = false,
        braveSource: WebSecretSource = .none,
        hasTavily: Bool = false,
        tavilySource: WebSecretSource = .none,
        searxngUrl: String? = nil,
        searxngSource: WebSecretSource = .none,
        canManage: Bool = true,
        requiresAdminToken: Bool = false
    ) -> WebSearchConfigResponse {
        WebSearchConfigResponse(search: WebSearchStatus(
            activeProvider: active,
            configuredProvider: provider,
            provider: provider,
            hasBraveApiKey: hasBrave,
            hasTavilyApiKey: hasTavily,
            braveApiKeySource: braveSource,
            tavilyApiKeySource: tavilySource,
            searxngUrl: searxngUrl,
            searxngUrlSource: searxngSource,
            canManage: canManage,
            requiresAdminToken: requiresAdminToken
        ))
    }

    @Test func loadAppliesConfigAndBuildsNoPatchWhenUnchanged() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let config = makeConfig(
            provider: .brave,
            active: .brave,
            hasBrave: true,
            braveSource: .saved,
            searxngUrl: "https://search.example.test",
            searxngSource: .saved
        )
        service.setWebSearchSettings(config)
        let model = WebSearchSettingsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        #expect(!model.isLoading)
        await model.load()
        #expect(!model.isLoading)
        #expect(model.config == config)
        #expect(model.selectedProvider == .brave)
        #expect(model.searxngUrlText == "https://search.example.test")
        #expect(model.problem == nil)
        #expect(!model.needsAdminToken)
        #expect(model.activeProvider == .brave)
        #expect(model.buildPatch().isEmpty)
        #expect(!model.canSave)
        #expect(service.webSearchSettingsCalls == [nil])
    }

    @Test func adminTokenPromptClearsBadTokenAndRetries() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let tokenStore = MemoryAdminTokenStore()
        tokenStore.save("old-token", for: address)
        let model = WebSearchSettingsModel(address: address, service: service, tokenStore: tokenStore)

        for code in ["admin_token_required", "admin_token_invalid"] {
            tokenStore.save("old-token", for: address)
            service.setWebSearchSettingsError(.server(
                status: 401,
                code: code,
                message: "This server needs an admin token to view web search settings."
            ))
            await model.load()
            #expect(model.needsAdminToken)
            #expect(model.problem == "This server needs an admin token to view web search settings.")
            #expect(tokenStore.token(for: address) == nil)
            #expect(!model.isLoading)
        }
        #expect(service.webSearchSettingsCalls == ["old-token", "old-token"])

        let config = makeConfig(requiresAdminToken: true)
        service.setWebSearchSettings(config)
        service.setWebSearchSettingsError(nil)
        model.tokenText = " new-admin-token "
        await model.load()
        #expect(!model.needsAdminToken)
        #expect(model.problem == nil)
        #expect(model.config == config)
        #expect(model.tokenText.isEmpty)
        #expect(tokenStore.token(for: address) == "new-admin-token")
        #expect(service.webSearchSettingsCalls.last == "new-admin-token")
    }

    @Test func switchingProviderSavesMinimalPatchAndClearsSecrets() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let tokenStore = MemoryAdminTokenStore()
        service.setWebSearchSettings(makeConfig())
        let model = WebSearchSettingsModel(address: address, service: service, tokenStore: tokenStore)
        await model.load()
        #expect(!model.canSave)

        let key = ["test", "brave", "value"].joined(separator: "-")
        model.selectedProvider = .brave
        #expect(!model.canSave)
        model.braveKeyText = "  \(key)  "
        #expect(model.buildPatch() == WebSearchSettingsPatch(
            provider: .brave,
            braveApiKey: .set(key)
        ))
        #expect(model.canSave)

        model.tokenText = "admin-token"
        let firstSave = await model.save()
        #expect(firstSave)
        #expect(service.webSearchSettingsUpdates.count == 1)
        let call = service.webSearchSettingsUpdates[0]
        #expect(call.patch == WebSearchSettingsPatch(provider: .brave, braveApiKey: .set(key)))
        #expect(call.adminToken == "admin-token")
        #expect(model.config?.search.configuredProvider == .brave)
        #expect(model.config?.search.activeProvider == .brave)
        #expect(model.config?.search.hasBraveApiKey == true)
        #expect(model.config?.search.braveApiKeySource == .saved)
        #expect(model.braveKeyText.isEmpty)
        #expect(model.tavilyKeyText.isEmpty)
        #expect(model.tokenText.isEmpty)
        #expect(model.savedNote)
        #expect(!model.needsAdminToken)
        #expect(tokenStore.token(for: address) == "admin-token")
        #expect(model.buildPatch().isEmpty)
        #expect(!model.canSave)

        let nextKey = ["test", "brave", "next"].joined(separator: "-")
        model.isReplacingBraveKey = true
        model.braveKeyText = nextKey
        #expect(model.buildPatch() == WebSearchSettingsPatch(braveApiKey: .set(nextKey)))
        let replaceSave = await model.save()
        #expect(replaceSave)
        #expect(service.webSearchSettingsUpdates.last?.patch == WebSearchSettingsPatch(
            braveApiKey: .set(nextKey)
        ))
        #expect(model.braveKeyText.isEmpty)
        #expect(!model.isReplacingBraveKey)

        model.selectedProvider = .auto
        model.clearsBraveKey = true
        #expect(model.buildPatch() == WebSearchSettingsPatch(
            provider: .auto,
            braveApiKey: .remove
        ))
        let clearSave = await model.save()
        #expect(clearSave)
        #expect(model.config?.search.hasBraveApiKey == false)
        #expect(model.config?.search.braveApiKeySource == WebSecretSource.none)
        #expect(model.config?.search.activeProvider == .duckduckgo)
        #expect(!model.clearsBraveKey)
    }

    @Test func envFallbackKeepsKeyAndOmitsUnchangedFields() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let config = makeConfig(
            provider: .auto,
            active: .brave,
            hasBrave: true,
            braveSource: .env
        )
        service.setWebSearchSettings(config)
        let model = WebSearchSettingsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()
        model.selectedProvider = .brave
        #expect(model.canSave)
        #expect(model.buildPatch() == WebSearchSettingsPatch(provider: .brave))
        let envSave = await model.save()
        #expect(envSave)
        #expect(service.webSearchSettingsUpdates.last?.patch == WebSearchSettingsPatch(provider: .brave))
        #expect(model.config?.search.configuredProvider == .brave)
        #expect(model.config?.search.hasBraveApiKey == true)
        #expect(model.config?.search.braveApiKeySource == .env)

        let url = "https://search.example.test/searx"
        service.setWebSearchSettings(makeConfig(
            provider: .auto,
            active: .searxng,
            searxngUrl: url,
            searxngSource: .saved
        ))
        await model.load()
        #expect(model.searxngUrlText == url)
        model.selectedProvider = .searxng
        #expect(model.buildPatch() == WebSearchSettingsPatch(provider: .searxng))
        #expect(model.canSave)
        let searxngSave = await model.save()
        #expect(searxngSave)
        #expect(service.webSearchSettingsUpdates.last?.patch == WebSearchSettingsPatch(provider: .searxng))
        #expect(model.searxngUrlText == url)

        model.selectedProvider = .auto
        model.clearsSearxngUrl = true
        #expect(model.buildPatch() == WebSearchSettingsPatch(
            provider: .auto,
            searxngUrl: .remove
        ))
        let clearSearxngSave = await model.save()
        #expect(clearSearxngSave)
        #expect(model.config?.search.searxngUrl == nil)
        #expect(model.config?.search.searxngUrlSource == WebSecretSource.none)
        #expect(model.searxngUrlText.isEmpty)
        #expect(!model.clearsSearxngUrl)

        model.braveKeyText = "brave-key-value"
        model.tavilyKeyText = "tavily-key-value"
        model.tokenText = "admin-token-value"
        model.clearSecrets()
        #expect(model.braveKeyText.isEmpty)
        #expect(model.tavilyKeyText.isEmpty)
        #expect(model.tokenText.isEmpty)
    }

    @Test func requiredAdminTokenBlocksSaveUntilEntered() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        let tokenStore = MemoryAdminTokenStore()
        service.setWebSearchSettings(makeConfig(requiresAdminToken: true))
        let model = WebSearchSettingsModel(address: address, service: service, tokenStore: tokenStore)
        await model.load()
        model.selectedProvider = .duckduckgo
        #expect(model.canSave)
        let blockedSave = await model.save()
        #expect(!blockedSave)
        #expect(model.needsAdminToken)
        #expect(model.problem == "Enter the admin token.")
        #expect(service.webSearchSettingsUpdates.isEmpty)

        model.tokenText = " new-token "
        let tokenSave = await model.save()
        #expect(tokenSave)
        #expect(service.webSearchSettingsUpdates.last?.adminToken == "new-token")
        #expect(tokenStore.token(for: address) == "new-token")
        #expect(!model.needsAdminToken)
        #expect(model.tokenText.isEmpty)

        service.setUpdateWebSearchSettingsError(.server(
            status: 401,
            code: "admin_token_invalid",
            message: "The admin token is not correct."
        ))
        model.selectedProvider = .auto
        let rejectedSave = await model.save()
        #expect(!rejectedSave)
        #expect(model.needsAdminToken)
        #expect(model.problem == "The admin token is not correct.")
        #expect(tokenStore.token(for: address) == nil)
        #expect(!model.savedNote)
    }

    @Test func readOnlyServerCannotSave() async throws {
        let address = try makeAddress()
        let service = FakeTapsService()
        service.setWebSearchSettings(makeConfig(canManage: false))
        let model = WebSearchSettingsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()
        model.selectedProvider = .brave
        model.braveKeyText = "brave-key-value"
        #expect(!model.canSave)
        let readOnlySave = await model.save()
        #expect(!readOnlySave)
        #expect(service.webSearchSettingsUpdates.isEmpty)
        #expect(model.config?.search.canManage == false)
    }
}
