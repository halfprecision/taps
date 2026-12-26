import Foundation
import Testing
@testable import TapsCore

@MainActor
struct SettingsModelTests {
    private func makeApp(
        service: FakeTapsService,
        store: InMemoryServerAddressStore,
        bot: Bot? = nil,
        chat: Chat? = nil
    ) -> AppModel {
        AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
    }

    @Test func loadShowsAddressAndVersionWithoutAskingForProviders() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let bot = fixtureBot(id: "b1", provider: "custom", model: "m9")
        let chat = fixtureChat(id: "main", botId: "b1", title: "Main chat")
        let service = FakeTapsService(
            providers: [Provider(id: "local")],
            bots: [bot],
            chats: ["b1": [chat]]
        )
        let app = makeApp(service: service, store: store)
        await app.launch()

        let settings = SettingsModel(app: app)
        #expect(settings.addressText == address.url.absoluteString)
        await settings.load()
        #expect(settings.addressText == address.url.absoluteString)
        #expect(settings.serverVersion == "0.1.0")
        #expect(service.providerListingCalls == 0)
        #expect(settings.problem == nil)
        #expect(!settings.savedNote)
    }

    @Test func defaultSettingsAddressUsesSetupDefault() {
        let store = InMemoryServerAddressStore()
        let service = FakeTapsService()
        let app = makeApp(service: service, store: store)
        let settings = SettingsModel(app: app)
        #expect(settings.addressText == SetupModel.defaultAddress)
    }

    @Test func useSendsOnlyChangedFieldsAndUpdatesTheSession() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let bot = fixtureBot(id: "b1", provider: "local", model: "m1")
        let chat = fixtureChat(id: "main", botId: "b1", title: "Main chat")
        let service = FakeTapsService(
            providers: [Provider(id: "local"), Provider(id: "remote")],
            bots: [bot],
            chats: ["b1": [chat]]
        )
        let app = makeApp(service: service, store: store)
        await app.launch()
        let settings = SettingsModel(app: app)
        await settings.load()

        let unchanged = await settings.use(provider: "local", model: "m1")
        #expect(unchanged == nil)
        #expect(service.updateCalls.isEmpty)

        let providerOnly = await settings.use(provider: "remote", model: "m1")
        #expect(providerOnly == nil)
        #expect(service.updateCalls.count == 1)
        #expect(service.updateCalls.first?.id == "b1")
        #expect(service.updateCalls.first?.patch == BotPatch(provider: "remote"))
        #expect(app.session?.assistant.bot.provider == "remote")
        #expect(app.session?.assistant.bot.model == "m1")
        #expect(settings.savedNote)

        let modelOnly = await settings.use(provider: "remote", model: " m2 ")
        #expect(modelOnly == nil)
        #expect(service.updateCalls.count == 2)
        #expect(service.updateCalls.last?.patch == BotPatch(model: "m2"))
        #expect(app.session?.assistant.bot.provider == "remote")
        #expect(app.session?.assistant.bot.model == "m2")
    }

    @Test func useReportsServerFailureAndCancellation() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let bot = fixtureBot(id: "b1", provider: "local", model: "m1")
        let chat = fixtureChat(id: "main", botId: "b1", title: "Main chat")
        let service = FakeTapsService(
            providers: [Provider(id: "local")],
            bots: [bot],
            chats: ["b1": [chat]]
        )
        let app = makeApp(service: service, store: store)
        await app.launch()
        let settings = SettingsModel(app: app)
        await settings.load()

        service.setUpdateError(.server(status: 500, code: "internal_error", message: "Nope."))
        let failure = await settings.use(provider: "local", model: "m2")
        #expect(failure == .server("Nope."))
        #expect(settings.problem == .server("Nope."))
        #expect(app.session?.assistant.bot.model == "m1")
        #expect(!settings.savedNote)
        service.setUpdateError(nil)

        let gate = AsyncGate()
        service.setUpdateGate(gate)
        let task = Task {
            await settings.use(provider: "local", model: "m2")
        }
        await waitUntil { settings.isWorking }
        let busy = await settings.use(provider: "local", model: "m3")
        #expect(busy == .server("Try again in a moment."))
        task.cancel()
        gate.open()
        let cancelled = await task.value
        #expect(cancelled == .server(nil))
        #expect(!settings.isWorking)
        #expect(app.session?.assistant.bot.model == "m1")
    }

    @Test func useWithoutSessionReportsNotTaps() async {
        let store = InMemoryServerAddressStore()
        let service = FakeTapsService()
        let app = makeApp(service: service, store: store)
        await app.launch()
        let settings = SettingsModel(app: app)
        let result = await settings.use(provider: "local", model: "m1")
        #expect(result == .notTaps)
        #expect(service.updateCalls.isEmpty)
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
        let app = makeApp(service: service, store: addressStore)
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
        let app = makeApp(service: service, store: store)
        await app.launch()
        let settings = SettingsModel(app: app)
        await settings.load()
        await settings.saveAddress()
        #expect(settings.savedNote)
        await settings.load()
        #expect(!settings.savedNote)
        #expect(settings.problem == nil)

        service.setUpdateError(.server(status: 500, code: "internal_error", message: "Nope."))
        let failed = await settings.use(provider: "local", model: "m2")
        #expect(failed == .server("Nope."))
        #expect(settings.problem == .server("Nope."))
        settings.clearNote()
        #expect(settings.problem == nil)
        #expect(!settings.savedNote)

        service.setUpdateError(nil)
        let saved = await settings.use(provider: "local", model: "m2")
        #expect(saved == nil)
        #expect(settings.savedNote)
        settings.clearNote()
        #expect(!settings.savedNote)
    }
}
