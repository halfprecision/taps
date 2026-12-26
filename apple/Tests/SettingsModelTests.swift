import Foundation
import Testing
@testable import TapsCore

@MainActor
struct SettingsModelTests {
    @Test func loadKeepsAnUnknownProviderAndShowsTheServerVersion() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let bot = fixtureBot(id: "b1", provider: "custom", model: "m9")
        let chat = fixtureChat(id: "main", botId: "b1", title: "Main chat")
        let service = FakeTapsService(
            providers: [Provider(id: "local")],
            bots: [bot],
            chats: ["b1": [chat]]
        )
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()

        let settings = SettingsModel(app: app)
        #expect(settings.addressText == address.url.absoluteString)
        #expect(settings.selectedProvider == "custom")
        #expect(settings.modelText == "m9")
        await settings.load()
        #expect(settings.providers.map(\.id) == ["local", "custom"])
        #expect(settings.selectedProvider == "custom")
        #expect(settings.modelText == "m9")
        #expect(settings.serverVersion == "0.1.0")
    }

    @Test func saveModelSendsOnlyChangedFields() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let bot = fixtureBot(id: "b1", provider: "local", model: "m1")
        let chat = fixtureChat(id: "main", botId: "b1", title: "Main chat")
        let service = FakeTapsService(
            providers: [Provider(id: "local"), Provider(id: "remote")],
            bots: [bot],
            chats: ["b1": [chat]]
        )
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        let settings = SettingsModel(app: app)
        await settings.load()

        await settings.saveModel()
        #expect(service.updateCalls.isEmpty)

        settings.modelText = " m2 "
        await settings.saveModel()
        #expect(service.updateCalls.count == 1)
        #expect(service.updateCalls.first?.id == "b1")
        #expect(service.updateCalls.first?.patch == BotPatch(model: "m2"))
        #expect(app.session?.assistant.bot.model == "m2")
        #expect(settings.modelText == "m2")

        settings.selectedProvider = "remote"
        await settings.saveModel()
        #expect(service.updateCalls.count == 2)
        #expect(service.updateCalls.last?.patch == BotPatch(provider: "remote"))
        #expect(app.session?.assistant.bot.provider == "remote")
        #expect(app.session?.assistant.bot.model == "m2")
        #expect(settings.selectedProvider == "remote")
    }

    @Test func saveModelReportsServerFailure() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let bot = fixtureBot(id: "b1", provider: "local", model: "m1")
        let chat = fixtureChat(id: "main", botId: "b1", title: "Main chat")
        let service = FakeTapsService(
            providers: [Provider(id: "local")],
            bots: [bot],
            chats: ["b1": [chat]]
        )
        service.setUpdateError(.server(status: 500, code: "internal_error", message: "Nope."))
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        let settings = SettingsModel(app: app)
        await settings.load()
        settings.modelText = "m2"
        await settings.saveModel()
        #expect(settings.problem == .server("Nope."))
        #expect(app.session?.assistant.bot.model == "m1")
        settings.modelText = "m3"
        #expect(settings.problem == nil)
    }

    @Test func saveAddressConnectsAndFailureChangesNothing() async throws {
        let newAddress = try ServerAddress("http://ready.test:8787")
        let addressStore = InMemoryServerAddressStore()
        let bot = fixtureBot(id: "b1", provider: "local", model: "m1")
        let chat = fixtureChat(id: "main", botId: "b1", title: "Main chat")
        let service = FakeTapsService(
            providers: [Provider(id: "local")],
            bots: [bot],
            chats: ["b1": [chat]]
        )
        let app = AppModel(
            addressStore: addressStore,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        #expect(app.phase == .setup)

        let settings = SettingsModel(app: app)
        settings.addressText = "ftp://example.test"
        await settings.saveAddress()
        #expect(settings.problem == .invalidAddress)
        #expect(!settings.savedNote)
        #expect(app.phase == .setup)
        #expect(addressStore.saves.isEmpty)
        settings.addressText = newAddress.url.absoluteString
        #expect(settings.problem == nil)

        await settings.saveAddress()
        #expect(settings.problem == nil)
        #expect(settings.savedNote)
        #expect(app.phase == .ready)
        #expect(app.serverAddress == newAddress)
        #expect(addressStore.saves == [newAddress])
        #expect(settings.serverVersion == "0.1.0")
        #expect(settings.selectedProvider == "local")
        #expect(settings.modelText == "m1")
    }

    @Test func loadAndClearNoteClearProblemAndSavedNote() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let bot = fixtureBot(id: "b1")
        let chat = fixtureChat(id: "main", botId: "b1", title: "Main chat")
        let service = FakeTapsService(
            providers: [Provider(id: "local")],
            bots: [bot],
            chats: ["b1": [chat]]
        )
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        let settings = SettingsModel(app: app)
        await settings.load()
        await settings.saveAddress()
        #expect(settings.savedNote)
        await settings.load()
        #expect(!settings.savedNote)
        #expect(settings.problem == nil)

        service.setUpdateError(.server(status: 500, code: "internal_error", message: "Nope."))
        settings.modelText = "m2"
        await settings.saveModel()
        #expect(settings.problem == .server("Nope."))
        settings.clearNote()
        #expect(settings.problem == nil)
        #expect(!settings.savedNote)

        service.setUpdateError(nil)
        await settings.saveModel()
        #expect(settings.savedNote)
        settings.clearNote()
        #expect(!settings.savedNote)
    }

    @Test func showProvidersKeepsTheBotProviderAndTouchesNoOtherState() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let bot = fixtureBot(id: "b1", provider: "custom", model: "m9")
        let chat = fixtureChat(id: "main", botId: "b1", title: "Main chat")
        let service = FakeTapsService(
            providers: [Provider(id: "local")],
            bots: [bot],
            chats: ["b1": [chat]]
        )
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        let settings = SettingsModel(app: app)
        await settings.load()
        #expect(settings.selectedProvider == "custom")
        #expect(settings.modelText == "m9")

        settings.selectedProvider = "local"
        settings.modelText = "edited"
        settings.showProviders([
            Provider(id: "local", name: "Local"),
            Provider(id: "managed", name: "Managed", source: "managed"),
        ])
        #expect(settings.providers.map(\.id) == ["local", "managed", "custom"])
        #expect(settings.selectedProvider == "local")
        #expect(settings.modelText == "edited")
        #expect(settings.problem == nil)
        #expect(!settings.savedNote)

        settings.showProviders([Provider(id: "custom"), Provider(id: "new")])
        #expect(settings.providers.map(\.id) == ["custom", "new"])

        settings.selectedProvider = "custom"
        settings.modelText = "m10"
        await settings.saveModel()
        #expect(settings.savedNote)
        settings.showProviders([Provider(id: "new")])
        #expect(settings.savedNote)
        #expect(settings.selectedProvider == "custom")
        #expect(settings.modelText == "m10")
        #expect(settings.providers.map(\.id) == ["new", "custom"])

        service.setUpdateError(.server(status: 500, code: "internal_error", message: "Nope."))
        settings.modelText = "m11"
        await settings.saveModel()
        #expect(settings.problem == .server("Nope."))
        let problem = settings.problem
        settings.showProviders([Provider(id: "new")])
        #expect(settings.problem == problem)
    }

    @Test func chooseProviderPrefillsADefaultModelWhenPresent() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let bot = fixtureBot(id: "b1", provider: "custom", model: "m9")
        let chat = fixtureChat(id: "main", botId: "b1", title: "Main chat")
        let service = FakeTapsService(
            providers: [Provider(id: "local")],
            bots: [bot],
            chats: ["b1": [chat]]
        )
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        let settings = SettingsModel(app: app)
        await settings.load()
        settings.showProviders([
            Provider(id: "a", name: "A", defaultModel: "ma"),
            Provider(id: "b", name: "B"),
        ])
        settings.selectedProvider = "a"
        settings.modelText = "custom-model"
        settings.chooseProvider("b")
        #expect(settings.selectedProvider == "b")
        #expect(settings.modelText == "custom-model")
        settings.chooseProvider("a")
        #expect(settings.selectedProvider == "a")
        #expect(settings.modelText == "ma")
    }
}
