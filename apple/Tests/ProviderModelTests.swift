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

    @Test func decodesResponsesProviderAndReasoningEffortDefensively() throws {
        let provider = try decodeModel(
            Provider.self,
            from: #"{"id":"openai","name":"OpenAI","kind":"openai-responses","baseUrl":"https://api.openai.com/v1","reasoningEffort":"high"}"#
        )
        #expect(provider.kind == "openai-responses")
        #expect(provider.reasoningEffort == .high)
        #expect(provider.usesAPI)
        #expect(provider.supportsReasoningEffort)
        #expect(ReasoningEffort.allCases.map(\.displayName) == ["Minimal", "Low", "Medium", "High"])
        #expect(ReasoningEffort.high.id == "high")

        let unknown = try decodeModel(
            Provider.self,
            from: #"{"id":"openai","kind":"openai-responses","reasoningEffort":"extreme"}"#
        )
        #expect(unknown.reasoningEffort == nil)
        let nullValue = try decodeModel(
            Provider.self,
            from: #"{"id":"openai","kind":"openai-responses","reasoningEffort":null}"#
        )
        #expect(nullValue.reasoningEffort == nil)
        let numberValue = try decodeModel(
            Provider.self,
            from: #"{"id":"openai","kind":"openai-responses","reasoningEffort":5}"#
        )
        #expect(numberValue.reasoningEffort == nil)
        let missing = try decodeModel(Provider.self, from: #"{"id":"chat","kind":"chat-completions"}"#)
        #expect(missing.reasoningEffort == nil)
        #expect(missing.usesAPI)
        #expect(!missing.supportsReasoningEffort)
        #expect(!Provider(id: "cli", kind: "codex-cli").usesAPI)
    }

    @Test func responsesCreateAndPatchEncodeReasoningEffort() throws {
        let create = ProviderCreate(
            kind: "openai-responses",
            name: "OpenAI",
            baseUrl: "https://api.openai.com/v1",
            reasoningEffort: .medium
        )
        let createBody = try decodeJSONObject(try JSONEncoder().encode(create))
        #expect(createBody == [
            "kind": .string("openai-responses"),
            "name": .string("OpenAI"),
            "baseUrl": .string("https://api.openai.com/v1"),
            "reasoningEffort": .string("medium"),
        ])
        let withoutEffort = ProviderCreate(kind: "openai-responses", name: "OpenAI")
        let withoutBody = try decodeJSONObject(try JSONEncoder().encode(withoutEffort))
        #expect(withoutBody["reasoningEffort"] == nil)

        let setPatch = ProviderPatch(reasoningEffort: .set(.low))
        #expect(!setPatch.isEmpty)
        let setBody = try decodeJSONObject(try JSONEncoder().encode(setPatch))
        #expect(setBody == [
            "reasoningEffort": .string("low"),
        ])
        let removePatch = ProviderPatch(reasoningEffort: .remove)
        let removeBody = try decodeJSONObject(try JSONEncoder().encode(removePatch))
        #expect(removeBody == [
            "reasoningEffort": .null,
        ])
        let keepPatch = ProviderPatch(name: "Renamed", reasoningEffort: .keep)
        let keepBody = try decodeJSONObject(try JSONEncoder().encode(keepPatch))
        #expect(keepBody == [
            "name": .string("Renamed"),
        ])
        #expect(ProviderPatch().isEmpty)
    }

    @Test func responsesDraftCreatesAndPatchesReasoningEffort() throws {
        var draft = ProviderDraft()
        #expect(draft.kind == "chat-completions")
        #expect(draft.reasoningEffort == nil)
        #expect(!draft.supportsReasoningEffort)
        draft.kind = "openai-responses"
        draft.name = "OpenAI"
        draft.baseUrl = "https://api.openai.com/v1"
        draft.apiKey = " key-value "
        draft.defaultModel = "gpt-5"
        draft.reasoningEffort = .high
        #expect(draft.supportsReasoningEffort)
        #expect(draft.canSave(isNew: true))
        #expect(draft.create() == ProviderCreate(
            kind: "openai-responses",
            name: "OpenAI",
            baseUrl: "https://api.openai.com/v1",
            apiKey: "key-value",
            defaultModel: "gpt-5",
            reasoningEffort: .high
        ))
        let body = try decodeJSONObject(try JSONEncoder().encode(draft.create()))
        #expect(body["kind"] == .string("openai-responses"))
        #expect(body["reasoningEffort"] == .string("high"))

        var chatDraft = ProviderDraft()
        chatDraft.name = "Chat"
        chatDraft.baseUrl = "https://api.example.com/v1"
        chatDraft.reasoningEffort = .high
        #expect(chatDraft.create().reasoningEffort == nil)
        let chatBody = try decodeJSONObject(try JSONEncoder().encode(chatDraft.create()))
        #expect(chatBody["reasoningEffort"] == nil)

        let provider = Provider(
            id: "openai",
            name: "OpenAI",
            kind: "openai-responses",
            available: true,
            source: "managed",
            enabled: true,
            baseUrl: "https://api.openai.com/v1",
            defaultModel: "gpt-5",
            reasoningEffort: .low
        )
        var edit = ProviderDraft(provider: provider)
        #expect(edit.reasoningEffort == .low)
        #expect(edit.supportsReasoningEffort)
        #expect(edit.patch(from: provider).isEmpty)
        edit.reasoningEffort = .high
        #expect(edit.patch(from: provider) == ProviderPatch(reasoningEffort: .set(.high)))
        edit.reasoningEffort = nil
        #expect(edit.patch(from: provider) == ProviderPatch(reasoningEffort: .remove))

        let chatProvider = Provider(
            id: "chat",
            name: "Chat",
            kind: "chat-completions",
            available: true,
            source: "managed",
            enabled: true,
            baseUrl: "https://api.example.com/v1"
        )
        var chatEdit = ProviderDraft(provider: chatProvider)
        chatEdit.reasoningEffort = .high
        #expect(chatEdit.patch(from: chatProvider).isEmpty)
        #expect(!chatEdit.supportsReasoningEffort)
    }
}
