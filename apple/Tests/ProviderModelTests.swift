import Foundation
import Testing
@testable import TapsCore

struct ProviderModelTests {
    @Test func decodesOldServerListing() throws {
        let listing = try decodeModel(
            ProviderListing.self,
            from: #"{"providers":[{"id":"local"},{"id":"remote"}]}"#
        )
        #expect(listing.providers == [Provider(id: "local"), Provider(id: "remote")])
        #expect(!listing.canManageProviders)
        #expect(!listing.requiresAdminToken)
        #expect(listing.commandProviders.isEmpty)
        #expect(!listing.supportsManagement)
    }

    @Test func decodesNewServerListing() throws {
        let json = """
        {"providers":[
          {"id":"example","name":"Example API","kind":"chat-completions","available":true,"source":"managed","enabled":true,"baseUrl":"https://api.example.com/v1","hasApiKey":true,"apiKeyPreview":"abc...wxyz","defaultModel":"m1"},
          {"id":"config","name":"Config","kind":"codex-cli","available":false,"source":"config"}
        ],"canManageProviders":true,"requiresAdminToken":true,
        "cliProviders":[{"kind":"codex-cli","name":"Codex","available":true}]}
        """
        let listing = try decodeModel(ProviderListing.self, from: json)
        #expect(listing.providers.count == 2)
        let managed = try #require(listing.providers.first)
        #expect(managed == Provider(
            id: "example",
            name: "Example API",
            kind: "chat-completions",
            available: true,
            source: "managed",
            enabled: true,
            baseUrl: "https://api.example.com/v1",
            hasApiKey: true,
            apiKeyPreview: "abc...wxyz",
            defaultModel: "m1"
        ))
        #expect(managed.displayName == "Example API")
        #expect(managed.isManaged)
        #expect(managed.usesAPI)
        #expect(managed.pickerLabel == "Example API")
        #expect(listing.providers[1].displayName == "Config")
        #expect(!listing.providers[1].isManaged)
        #expect(listing.providers[1].pickerLabel == "Config (unavailable)")
        #expect(listing.canManageProviders)
        #expect(listing.requiresAdminToken)
        #expect(listing.supportsManagement)
        #expect(listing.commandProviders == [CommandProvider(kind: "codex-cli", name: "Codex", available: true)])
    }

    @Test func decodesUnknownSourceAndMissingManagementKey() throws {
        let listing = try decodeModel(
            ProviderListing.self,
            from: #"{"providers":[{"id":"future","name":"  ","source":"something-new","available":false}]}"#
        )
        #expect(!listing.supportsManagement)
        #expect(!listing.canManageProviders)
        #expect(!listing.requiresAdminToken)
        #expect(listing.commandProviders.isEmpty)
        let provider = try #require(listing.providers.first)
        #expect(!provider.isManaged)
        #expect(provider.displayName == "future")
        #expect(provider.pickerLabel == "future (unavailable)")
    }

    @Test func displayNameAndLabels() {
        #expect(Provider(id: "plain").displayName == "plain")
        #expect(Provider(id: "plain", name: "  ").displayName == "plain")
        #expect(Provider(id: "plain", name: "Named").displayName == "Named")
        #expect(Provider(id: "plain", available: true).pickerLabel == "plain")
        #expect(Provider(id: "plain", available: false).pickerLabel == "plain (unavailable)")
        #expect(Provider(id: "plain", kind: "codex-cli").usesAPI == false)
        #expect(Provider(id: "plain", kind: "chat-completions").usesAPI)
    }

    @Test func providerCreateOmitsNilFieldsAndTrimsDraft() throws {
        var draft = ProviderDraft()
        draft.name = "  My API  "
        draft.baseUrl = " https://api.example.com/v1 "
        draft.apiKey = " key-value "
        draft.defaultModel = " model-a "
        let create = draft.create()
        #expect(create == ProviderCreate(
            kind: "chat-completions",
            name: "My API",
            baseUrl: "https://api.example.com/v1",
            apiKey: "key-value",
            defaultModel: "model-a"
        ))
        let data = try JSONEncoder().encode(create)
        let createBody = try decodeJSONObject(data)
        #expect(createBody == [
            "kind": .string("chat-completions"),
            "name": .string("My API"),
            "baseUrl": .string("https://api.example.com/v1"),
            "apiKey": .string("key-value"),
            "defaultModel": .string("model-a"),
        ])

        var blank = ProviderDraft()
        blank.name = "Name"
        blank.baseUrl = "https://api.example.com/v1"
        blank.apiKey = "   "
        blank.defaultModel = "   "
        let blankData = try JSONEncoder().encode(blank.create())
        let blankBody = try decodeJSONObject(blankData)
        #expect(blankBody == [
            "kind": .string("chat-completions"),
            "name": .string("Name"),
            "baseUrl": .string("https://api.example.com/v1"),
        ])
    }

    @Test func cliDraftNeverSendsBaseUrlOrApiKey() throws {
        var draft = ProviderDraft()
        draft.kind = "codex-cli"
        draft.name = "  "
        draft.baseUrl = "https://ignored.example.com/v1"
        draft.apiKey = "ignored"
        draft.removesKey = true
        draft.defaultModel = "  m2  "
        #expect(draft.create() == ProviderCreate(kind: "codex-cli", defaultModel: "m2"))
        let data = try JSONEncoder().encode(draft.create())
        let body = try decodeJSONObject(data)
        #expect(body == [
            "kind": .string("codex-cli"),
            "defaultModel": .string("m2"),
        ])
    }

    @Test func draftCanSaveRules() {
        var draft = ProviderDraft()
        #expect(!draft.canSave(isNew: true))
        draft.name = "Name"
        #expect(!draft.canSave(isNew: true))
        draft.baseUrl = "https://api.example.com/v1"
        #expect(draft.canSave(isNew: true))
        draft.name = "   "
        #expect(!draft.canSave(isNew: true))
        draft.kind = "codex-cli"
        #expect(draft.canSave(isNew: true))
        draft.kind = "  "
        #expect(!draft.canSave(isNew: true))
        #expect(draft.canSave(isNew: false))
    }

    @Test func draftPatchSendsOnlyChangesAndEncodesKeepSetRemove() throws {
        let provider = Provider(
            id: "managed",
            name: "Old",
            kind: "chat-completions",
            available: true,
            source: "managed",
            enabled: true,
            baseUrl: "https://api.example.com/v1",
            hasApiKey: true,
            apiKeyPreview: "abc...wxyz",
            defaultModel: "m1"
        )
        let unchanged = ProviderDraft(provider: provider)
        #expect(unchanged.patch(from: provider).isEmpty)

        var edited = ProviderDraft(provider: provider)
        edited.name = " New "
        edited.baseUrl = " https://api.example.com/v1 "
        edited.defaultModel = "  "
        edited.enabled = false
        let editedPatch = edited.patch(from: provider)
        #expect(editedPatch == ProviderPatch(
            name: "New",
            enabled: false,
            defaultModel: .remove
        ))
        #expect(!editedPatch.isEmpty)
        let editedData = try JSONEncoder().encode(editedPatch)
        let editedBody = try decodeJSONObject(editedData)
        #expect(editedBody == [
            "name": .string("New"),
            "enabled": .bool(false),
            "defaultModel": .null,
        ])

        var newKey = ProviderDraft(provider: provider)
        newKey.apiKey = " next-key "
        newKey.defaultModel = "m2"
        newKey.baseUrl = "https://other.example.com/v1"
        let setPatch = newKey.patch(from: provider)
        #expect(setPatch == ProviderPatch(
            baseUrl: "https://other.example.com/v1",
            apiKey: .set("next-key"),
            defaultModel: .set("m2")
        ))
        let setBody = try decodeJSONObject(try JSONEncoder().encode(setPatch))
        #expect(setBody == [
            "baseUrl": .string("https://other.example.com/v1"),
            "apiKey": .string("next-key"),
            "defaultModel": .string("m2"),
        ])

        var removeKey = ProviderDraft(provider: provider)
        removeKey.removesKey = true
        removeKey.apiKey = "ignored"
        let removePatch = removeKey.patch(from: provider)
        #expect(removePatch == ProviderPatch(apiKey: .remove))
        let removeBody = try decodeJSONObject(try JSONEncoder().encode(removePatch))
        #expect(removeBody == ["apiKey": .null])

        let cliProvider = Provider(
            id: "codex-cli",
            name: "Codex",
            kind: "codex-cli",
            enabled: true,
            defaultModel: "old-model"
        )
        var cliDraft = ProviderDraft(provider: cliProvider)
        cliDraft.baseUrl = "https://ignored.example.com/v1"
        cliDraft.apiKey = "ignored"
        cliDraft.removesKey = true
        cliDraft.name = "Renamed"
        cliDraft.defaultModel = ""
        let cliPatch = cliDraft.patch(from: cliProvider)
        #expect(cliPatch == ProviderPatch(
            name: "Renamed",
            defaultModel: .remove
        ))
        #expect(cliPatch.baseUrl == nil)
        #expect(cliPatch.apiKey == .keep)

        let oldProvider = Provider(id: "old", name: "Old")
        let oldDraft = ProviderDraft(provider: oldProvider)
        #expect(oldDraft.enabled)
        #expect(oldDraft.patch(from: oldProvider).isEmpty)
    }
}
