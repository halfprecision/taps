import Foundation
import Testing
@testable import TapsCore

struct ProviderSetupTests {
    @Test func listingDecodesWithAndWithoutPresets() throws {
        let old = try decodeModel(
            ProviderListing.self,
            from: #"{"providers":[{"id":"local"}],"canManageProviders":false}"#
        )
        #expect(!old.supportsSetup)
        #expect(old.presets.isEmpty)

        let new = try decodeModel(
            ProviderListing.self,
            from: """
            {"providers":[],"canManageProviders":true,"requiresAdminToken":false,"cliProviders":[],
             "presets":[{"id":"anthropic","name":"Anthropic","kind":"chat-completions","baseUrl":"https://api.example.com/v1","key":"required","keyUrl":"https://example.com/keys"}]}
            """
        )
        #expect(new.supportsSetup)
        #expect(new.presets == [
            ProviderPreset(
                id: "anthropic",
                name: "Anthropic",
                kind: "chat-completions",
                baseUrl: "https://api.example.com/v1",
                needsKey: true,
                keyUrl: URL(string: "https://example.com/keys")
            ),
        ])

        let empty = try decodeModel(ProviderListing.self, from: #"{"presets":[]}"#)
        #expect(empty.supportsSetup)
        #expect(empty.presets.isEmpty)

        let provider = try decodeModel(
            Provider.self,
            from: #"{"id":"api","preset":"ollama"}"#
        )
        #expect(provider.preset == "ollama")
    }

    @Test func presetDecodesKeyRequirementAndOnlyHttpsKeyUrls() throws {
        let noKey = try decodeModel(
            ProviderPreset.self,
            from: #"{"id":"ollama","name":"Ollama","kind":"chat-completions","baseUrl":"http://127.0.0.1:11434/v1","key":"none","keyUrl":null}"#
        )
        #expect(!noKey.needsKey)
        #expect(noKey.keyUrl == nil)

        let required = try decodeModel(
            ProviderPreset.self,
            from: #"{"id":"anthropic","name":"Anthropic","kind":"chat-completions","baseUrl":"https://api.example.com/v1","key":"required","keyUrl":"https://example.com/key"}"#
        )
        #expect(required.needsKey)
        #expect(required.keyUrl == URL(string: "https://example.com/key"))

        let plain = try decodeModel(
            ProviderPreset.self,
            from: #"{"id":"plain","name":"Plain","kind":"chat-completions","baseUrl":"https://api.example.com/v1","key":"something","keyUrl":"http://example.com/key"}"#
        )
        #expect(plain.needsKey)
        #expect(plain.keyUrl == nil)

        let badURL = try decodeModel(
            ProviderPreset.self,
            from: #"{"id":"bad","name":"Bad","kind":"chat-completions","baseUrl":"https://api.example.com/v1","key":"required","keyUrl":"not a url"}"#
        )
        #expect(badURL.keyUrl == nil)
    }

    @Test func detectedProviderDecodesEveryStateAndUnknown() throws {
        let states: [(String, DetectedProvider.State)] = [
            ("ready", .ready),
            ("unverified", .unverified),
            ("needs_step", .needsStep),
            ("not_allowed", .notAllowed),
            ("future_state", .needsStep),
        ]
        for (raw, expected) in states {
            let detected = try decodeModel(
                DetectedProvider.self,
                from: """
                {"id":"claude","kind":"claude-cli","preset":null,"name":"Claude","baseUrl":null,"state":"\(raw)","reason":null,"message":"Note","models":[{"id":"sonnet","name":"Sonnet"}],"suggestedModel":"sonnet","providerId":"claude-1"}
                """
            )
            #expect(detected.state == expected)
            #expect(detected.message == "Note")
            #expect(detected.models == [ProviderModelInfo(id: "sonnet", name: "Sonnet")])
            #expect(detected.suggestedModel == "sonnet")
            #expect(detected.providerId == "claude-1")
        }

        let ready = try decodeModel(
            DetectedProvider.self,
            from: #"{"id":"ollama","kind":"chat-completions","preset":"ollama","name":"Ollama","baseUrl":"http://127.0.0.1:11434/v1","state":"ready"}"#
        )
        #expect(ready.models.isEmpty)
        #expect(ready.isUsable)
        #expect(ready.preset == "ollama")
        #expect(ready.baseUrl == "http://127.0.0.1:11434/v1")

        let unverified = try decodeModel(
            DetectedProvider.self,
            from: #"{"id":"codex","kind":"codex-cli","name":"Codex","state":"unverified"}"#
        )
        #expect(unverified.isUsable)
        let needsStep = try decodeModel(
            DetectedProvider.self,
            from: #"{"id":"codex","kind":"codex-cli","name":"Codex","state":"needs_step"}"#
        )
        #expect(!needsStep.isUsable)
        let notAllowed = try decodeModel(
            DetectedProvider.self,
            from: #"{"id":"codex","kind":"codex-cli","name":"Codex","state":"not_allowed"}"#
        )
        #expect(!notAllowed.isUsable)
    }

    @Test func checkReplyDecodesPassedAndRefused() throws {
        let passed = try decodeModel(
            ProviderCheckReply.self,
            from: """
            {"ok":true,"keyVerified":true,"reply":"received","models":[{"id":"m1","name":"Model One"}],"suggestedModel":"m1","modelsTruncated":false}
            """
        )
        #expect(passed == .passed(ProviderCheckResult(
            keyVerified: true,
            replied: true,
            models: [ProviderModelInfo(id: "m1", name: "Model One")],
            suggestedModel: "m1"
        )))

        let notTested = try decodeModel(
            ProviderCheckReply.self,
            from: #"{"ok":true,"keyVerified":false,"reply":"not_tested","models":[],"suggestedModel":null,"modelsTruncated":false}"#
        )
        #expect(notTested == .passed(ProviderCheckResult()))

        let refused = try decodeModel(
            ProviderCheckReply.self,
            from: #"{"ok":false,"error":{"code":"provider_auth","message":"The provider did not accept this key."}}"#
        )
        #expect(refused == .refused(
            code: "provider_auth",
            message: "The provider did not accept this key."
        ))
    }

    @Test func providerCheckEncodesOnlyTheFieldsThatAreSet() throws {
        let chatWithKey = ProviderCheck(
            kind: "chat-completions",
            baseUrl: "https://api.example.com/v1",
            apiKey: .set("value-one")
        )
        let chatWithKeyBody = try decodeJSONObject(try JSONEncoder().encode(chatWithKey))
        #expect(chatWithKeyBody == [
            "kind": .string("chat-completions"),
            "baseUrl": .string("https://api.example.com/v1"),
            "apiKey": .string("value-one"),
        ])

        let chatKeepKey = ProviderCheck(
            kind: "chat-completions",
            baseUrl: "https://api.example.com/v1"
        )
        let chatKeepKeyBody = try decodeJSONObject(try JSONEncoder().encode(chatKeepKey))
        #expect(chatKeepKeyBody == [
            "kind": .string("chat-completions"),
            "baseUrl": .string("https://api.example.com/v1"),
        ])

        let savedRemoveKey = ProviderCheck(
            providerId: "api",
            model: "m1",
            apiKey: .remove
        )
        let savedRemoveKeyBody = try decodeJSONObject(try JSONEncoder().encode(savedRemoveKey))
        #expect(savedRemoveKeyBody == [
            "providerId": .string("api"),
            "model": .string("m1"),
            "apiKey": .null,
        ])

        let cli = ProviderCheck(kind: "claude-cli", model: "sonnet")
        let cliBody = try decodeJSONObject(try JSONEncoder().encode(cli))
        #expect(cliBody == [
            "kind": .string("claude-cli"),
            "model": .string("sonnet"),
        ])
    }

    @Test func providerProblemTexts() {
        let keyProblem = ProviderProblemText.describe(
            code: "provider_auth",
            message: "ignored",
            name: "Anthropic",
            keySent: true
        )
        #expect(keyProblem == ProviderProblem(
            text: "Anthropic did not accept this key. Check that you copied all of it.",
            isKey: true
        ))

        let signIn = ProviderProblemText.describe(
            code: "provider_auth",
            message: "  ",
            name: "Claude",
            keySent: false
        )
        #expect(signIn == ProviderProblem(text: "Claude asks for a sign-in or a key."))
        #expect(!signIn.isKey)

        let serverMessage = ProviderProblemText.describe(
            code: "provider_auth",
            message: " Sign in on the server first. ",
            name: "Claude",
            keySent: false
        )
        #expect(serverMessage == ProviderProblem(text: "Sign in on the server first."))

        let unnamed = ProviderProblemText.describe(
            code: "provider_auth",
            message: "",
            name: "  ",
            keySent: false
        )
        #expect(unnamed == ProviderProblem(text: "The provider asks for a sign-in or a key."))

        #expect(ProviderProblemText.describe(
            code: "provider_rate_limited",
            message: nil,
            name: "OpenRouter",
            keySent: true
        ) == ProviderProblem(
            text: "OpenRouter is refusing requests for now. Check your limits there, then try again."
        ))
        #expect(ProviderProblemText.describe(
            code: "provider_credit",
            message: nil,
            name: "DeepSeek",
            keySent: true
        ) == ProviderProblem(text: "DeepSeek asks for more credit. Check your balance there."))
        for code in ["provider_unreachable", "provider_unavailable", "provider_timeout"] {
            #expect(ProviderProblemText.describe(
                code: code,
                message: "Details",
                name: "Ollama",
                keySent: false
            ) == ProviderProblem(
                text: "Your server could not reach Ollama. Try again in a moment."
            ))
        }
        #expect(ProviderProblemText.describe(
            code: "model_not_usable",
            message: nil,
            name: "Anthropic",
            keySent: true
        ) == ProviderProblem(text: "This model can't be used with Taps. Choose another one."))
        #expect(ProviderProblemText.describe(
            code: "provider_protocol",
            message: "Unexpected reply.",
            name: "Anthropic",
            keySent: true
        ) == ProviderProblem(text: "Unexpected reply."))
        #expect(ProviderProblemText.describe(
            code: "provider_protocol",
            message: "  ",
            name: "Anthropic",
            keySent: true
        ) == ProviderProblem(text: "Anthropic did not answer as expected."))
    }
}
