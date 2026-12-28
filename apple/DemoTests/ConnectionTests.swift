import Foundation
import Testing
import TapsCore

@Suite("Connections, settings and attachments")
@MainActor
struct ConnectionTests {
    private func makeService(
        scenario: DemoScenario = .standard
    ) -> (DemoService, DemoClock, DemoSeed) {
        let seed = DemoSeed.make(scenario: scenario, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        return (service, clock, seed)
    }

    @Test func checkReturnsErrorRecord() async throws {
        let (service, _, seed) = makeService()
        let connectors = ConnectorsModel(
            address: DemoRuntime.demoAddress,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await connectors.load()
        #expect(connectors.connectors.count == 3)
        let stockOptional: Connector? = connectors.connectors.first { (connector: Connector) -> Bool in
            connector.id == "stock-room"
        }
        let stock = try #require(stockOptional)
        #expect(stock.status == .error)
        #expect(stock.lastError == "Connection timed out")
        let refreshed = await connectors.refresh(stock)
        let record = try #require(refreshed)
        #expect(record.status == .error)
        #expect(record.lastError == "Connection timed out")
        #expect(connectors.problem == nil)
        #expect(!connectors.isRefreshing(id: "stock-room"))
        let direct = try await service.refreshConnector(id: "stock-room", adminToken: nil)
        #expect(direct.status == .error)
        #expect(direct.lastError == "Connection timed out")
        let teamMailOptional: Connector? = connectors.connectors.first { (connector: Connector) -> Bool in
            connector.id == "team-mail"
        }
        let teamMail = try #require(teamMailOptional)
        #expect(connectors.canEdit(teamMail))
        let connected = try await service.refreshConnector(id: "team-mail", adminToken: nil)
        #expect(connected.status == .connected)
        _ = seed
    }

    @Test func readOnlyPermissionsAndNeverAskConfirmation() async throws {
        let (service, _, seed) = makeService()
        let connectors = ConnectorsModel(
            address: DemoRuntime.demoAddress,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await connectors.load()
        let configOptional: Connector? = connectors.connectors.first { (connector: Connector) -> Bool in
            connector.id == "home-notes"
        }
        let config = try #require(configOptional)
        #expect(config.source == .config)
        #expect(!connectors.canEdit(config))
        let deniedRename = await connectors.update(
            config,
            ConnectorPatch(name: "Renamed")
        )
        #expect(deniedRename == nil)
        #expect(connectors.problem == "This connector is set in the server's configuration and can only be changed there.")
        let deniedDelete = await connectors.delete(config)
        #expect(!deniedDelete)
        do {
            _ = try await service.updateConnector(id: config.id, ConnectorPatch(enabled: false), adminToken: nil)
            Issue.record("Config non-approval update should fail")
        } catch let error as TapsClientError {
            if case .server(status: 403, code: _, message: _) = error {
            } else {
                Issue.record("Expected forbidden")
            }
        }
        do {
            try await service.deleteConnector(id: config.id, adminToken: nil)
            Issue.record("Config delete should fail")
        } catch is TapsClientError {
        }
        let changesNeedsConfirmation: Bool = DemoConnections.approvalChangeNeedsConfirmation(
            from: .changes,
            to: .never
        )
        #expect(changesNeedsConfirmation)
        let alwaysNeedsConfirmation: Bool = DemoConnections.approvalChangeNeedsConfirmation(
            from: .always,
            to: .never
        )
        #expect(alwaysNeedsConfirmation)
        let neverToAlwaysNeedsConfirmation: Bool = DemoConnections.approvalChangeNeedsConfirmation(
            from: .never,
            to: .always
        )
        #expect(!neverToAlwaysNeedsConfirmation)
        let changesToAlwaysNeedsConfirmation: Bool = DemoConnections.approvalChangeNeedsConfirmation(
            from: .changes,
            to: .always
        )
        #expect(!changesToAlwaysNeedsConfirmation)
        let changed = await connectors.setApproval(id: config.id, mode: .never)
        #expect(changed?.approval == .never)
        #expect(connectors.problem == nil)
        let teamOptional: Connector? = connectors.connectors.first { (connector: Connector) -> Bool in
            connector.id == "team-mail"
        }
        let team = try #require(teamOptional)
        let updated = await connectors.update(
            team,
            ConnectorPatch(approval: .never)
        )
        #expect(updated?.approval == .never)
        _ = seed
    }

    @Test func offlineSendAndRetry() async throws {
        let (service, clock, seed) = makeService()
        let before = try await service.messages(chatId: seed.mainChat.id, limit: 100, before: nil)
        await service.setOnline(false)
        do {
            _ = try await service.sendMessage(
                chatId: seed.mainChat.id,
                text: "Offline text",
                attachmentIds: []
            )
            Issue.record("Offline send should fail")
        } catch let error as TapsClientError {
            #expect(error == .unreachable(.notConnectedToInternet))
        }
        let connectors = ConnectorsModel(
            address: DemoRuntime.demoAddress,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await connectors.load()
        #expect(connectors.loadProblem != nil)
        await service.setOnline(true)
        let afterOffline = try await service.messages(chatId: seed.mainChat.id, limit: 100, before: nil)
        #expect(afterOffline.messages.count == before.messages.count)
        await service.dropNextSend(.beforeAcknowledgement)
        do {
            _ = try await service.sendMessage(
                chatId: seed.mainChat.id,
                text: "Dropped text",
                attachmentIds: []
            )
            Issue.record("Dropped send should fail")
        } catch let error as TapsClientError {
            #expect(error == .unreachable(.notConnectedToInternet))
        }
        let afterDrop = try await service.messages(chatId: seed.mainChat.id, limit: 100, before: nil)
        #expect(afterDrop.messages.count == before.messages.count)
        _ = try await service.sendMessage(
            chatId: seed.mainChat.id,
            text: "Retry text",
            attachmentIds: []
        )
        await service.advanceClock(by: 4)
        let afterRetry = try await service.messages(chatId: seed.mainChat.id, limit: 100, before: nil)
        let retryMessages = afterRetry.messages.filter { $0.text == "Retry text" }
        #expect(retryMessages.count == 1)
        let lastAssistant = afterRetry.messages.last(where: { $0.role == .assistant })
        #expect(lastAssistant?.status == .complete)
        _ = clock
    }

    @Test func isolatedSettingsAndAddressConfirmation() async throws {
        let options = DemoOptions(appearance: .system, scenario: .standard)
        let clock = DemoClock(mode: .manual(startingAt: TestSupport.defaultNow))
        let runtime = DemoRuntime(
            options: options,
            clock: clock,
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        await runtime.start()
        let settings = runtime.settings
        #expect(settings.addressText == "https://demo.invalid")
        #expect(settings.serverVersion == DemoSeed.serverVersion)
        #expect(settings.availableProviders.first?.name == DemoSeed.providerName)
        #expect(settings.availableModels.contains(DemoSeed.modelID))
        #expect(settings.problem == nil)
        #expect(settings.savedNote == false)
        #expect(runtime.webSearch.config?.search.configuredProvider == .auto)
        #expect(runtime.webSearch.config?.search.activeProvider == .auto)
        #expect(runtime.webSearch.config?.search.canManage == true)
        let updatedModel = await settings.use(provider: DemoSeed.providerID, model: "standard-plus")
        #expect(updatedModel == nil)
        #expect(runtime.session.assistant.bot.model == "standard-plus")
        #expect(settings.savedNote)
        let bots = try await runtime.service.bots()
        #expect(bots.first?.model == "standard-plus")
        let restoredModel = await settings.use(provider: DemoSeed.providerID, model: DemoSeed.modelID)
        #expect(restoredModel == nil)
        #expect(runtime.session.assistant.bot.model == DemoSeed.modelID)

        settings.addressText = "https://other.example.invalid"
        let warning = settings.requestAddressChange()
        #expect(warning == "This stops any answer that is running.")
        #expect(settings.addressWarning == "This stops any answer that is running.")
        #expect(settings.pendingAddress == "https://other.example.invalid")
        settings.cancelAddressChange()
        #expect(settings.pendingAddress == nil)
        #expect(settings.addressWarning == nil)
        #expect(settings.addressText == "https://demo.invalid")

        settings.addressText = "not a valid address with spaces"
        let invalid = settings.requestAddressChange()
        #expect(invalid != nil)
        #expect(invalid != "This stops any answer that is running.")
        #expect(settings.pendingAddress == nil)
        settings.cancelAddressChange()

        runtime.session.mainChat.draftText = "Check the backup"
        runtime.session.mainChat.send()
        await TestSupport.waitUntil {
            runtime.session.mainChat.activity == .answering
        }
        settings.addressText = "https://other.example.invalid"
        #expect(settings.requestAddressChange() == "This stops any answer that is running.")
        let confirmed = await settings.confirmAddressChange()
        #expect(confirmed == nil)
        #expect(settings.addressText == "https://other.example.invalid")
        #expect(settings.pendingAddress == nil)
        #expect(settings.addressWarning == nil)
        #expect(settings.savedNote)
        #expect(runtime.session.mainChat.activity != .answering)
        let page = try await runtime.service.messages(
            chatId: DemoSeed.mainChatID,
            limit: 5,
            before: nil
        )
        let stoppedAssistant = page.messages.last(where: { $0.role == .assistant })
        #expect(stoppedAssistant?.status == .aborted)
    }

    @Test func fakeKeyReplacementKeepsMaskedPreview() async throws {
        let (service, _, _) = makeService()
        let connectors = ConnectorsModel(
            address: DemoRuntime.demoAddress,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await connectors.load()
        let teamOptional: Connector? = connectors.connectors.first { (connector: Connector) -> Bool in
            connector.id == "team-mail"
        }
        let team = try #require(teamOptional)
        let original = team.headers?.first(where: { $0.name == "Authorization" })?.preview
        #expect(original == "••••a1b2")
        let replaced = await connectors.update(
            team,
            ConnectorPatch(headers: .merge(["Authorization": "replacement-sample-key-9876"]))
        )
        let update = try #require(replaced)
        let preview = update.headers?.first(where: { $0.name == "Authorization" })?.preview
        #expect(preview == "••••9876")
        #expect(preview?.contains("replacement") == false)
        #expect(update.status == .connected)
        #expect(connectors.problem == nil)
        let short = await connectors.update(
            update,
            ConnectorPatch(headers: .merge(["Authorization": "ab"]))
        )
        let shortPreview: String? = short?.headers?.first {
            (header: ConnectorKeyPreview) -> Bool in
            header.name == "Authorization"
        }?.preview
        #expect(shortPreview == "••••")
        let removed = await connectors.update(
            update,
            ConnectorPatch(headers: .merge(["Authorization": nil]))
        )
        #expect(removed?.headers?.isEmpty == true)
        let cleared = await connectors.update(
            update,
            ConnectorPatch(headers: .removeAll)
        )
        #expect(cleared?.headers?.isEmpty == true)
    }

    @Test func syntheticAttachmentLimits() async throws {
        let (service, _, seed) = makeService()
        let photos = DemoSamples.photos()
        let files = DemoSamples.files()
        #expect(photos.count == 2)
        #expect(files.count == 1)
        let allPhotosArePNG: Bool = photos.allSatisfy {
            (sample: DemoSampleAttachment) -> Bool in
            sample.kind == .photo && sample.draft.mimeType == "image/png"
        }
        #expect(allPhotosArePNG)
        let allPhotosHavePNGHeader: Bool = photos.allSatisfy {
            (sample: DemoSampleAttachment) -> Bool in
            sample.draft.data.starts(with: [0x89, 0x50, 0x4E, 0x47])
        }
        #expect(allPhotosHavePNGHeader)
        #expect(photos[0].draft.data != photos[1].draft.data)
        #expect(files[0].kind == .file)
        #expect(files[0].draft.filename == "backup.txt")
        #expect(files[0].draft.mimeType == "text/plain")
        #expect(String(data: files[0].draft.data, encoding: .utf8) == DemoSamples.backupText)
        let oversized = DemoSamples.oversizedFile()
        #expect(oversized.data.count > AttachmentDraft.maxBytes)

        let model = ChatModel(chat: seed.mainChat, service: service, isMain: true)
        model.stage(.success(files[0].draft))
        #expect(model.waitingAttachments.count == 1)
        model.stage(.success(oversized))
        if case .attachment(.tooLarge) = model.notice {
        } else {
            Issue.record("Expected too large notice")
        }
        #expect(model.waitingAttachments.count == 1)
        model.stage(.success(AttachmentDraft(filename: "empty.txt", mimeType: "text/plain", data: Data())))
        if case .attachment(.empty) = model.notice {
        } else {
            Issue.record("Expected empty notice")
        }
        model.removeAttachment(id: model.waitingAttachments[0].id)
        #expect(model.waitingAttachments.isEmpty)
        for sample in photos {
            model.stage(.success(sample.draft))
        }
        #expect(model.waitingAttachments.count == 2)
        for index in 0..<8 {
            let draft = AttachmentDraft(
                filename: "sample-\(index).txt",
                mimeType: "text/plain",
                data: Data("sample \(index)".utf8)
            )
            model.stage(.success(draft))
        }
        #expect(model.waitingAttachments.count == 10)
        model.stage(.success(files[0].draft))
        if case .attachment(.tooMany) = model.notice {
        } else {
            Issue.record("Expected too many notice")
        }
        #expect(model.waitingAttachments.count == 10)

        do {
            _ = try await service.uploadAttachment(
                filename: "large.bin",
                mimeType: "application/octet-stream",
                data: Data(count: AttachmentDraft.maxBytes + 1),
                chatId: seed.mainChat.id
            )
            Issue.record("Oversized upload should fail")
        } catch let error as TapsClientError {
            #expect(error == .attachmentTooLarge(limitBytes: AttachmentDraft.maxBytes))
        }
        let uploaded = try await service.uploadAttachment(
            filename: files[0].draft.filename,
            mimeType: files[0].draft.mimeType,
            data: files[0].draft.data,
            chatId: seed.mainChat.id
        )
        #expect(uploaded.sizeBytes == files[0].draft.data.count)
        #expect(uploaded.filename == "backup.txt")
        #expect(uploaded.sha256.count == 64)
        #expect(uploaded.messageId == nil)
        let downloaded = try await service.downloadAttachment(id: uploaded.id)
        #expect(downloaded == files[0].draft.data)
        try await service.deleteAttachment(id: uploaded.id)
        do {
            _ = try await service.downloadAttachment(id: uploaded.id)
            Issue.record("Deleted attachment should be missing")
        } catch is TapsClientError {
        }
        do {
            _ = try await service.sendMessage(
                chatId: seed.mainChat.id,
                text: "Too many",
                attachmentIds: (0..<11).map { "att-\($0)" }
            )
            Issue.record("Too many attachments should fail")
        } catch let error as TapsClientError {
            if case .server(status: 400, code: _, message: _) = error {
            } else {
                Issue.record("Expected bad request")
            }
        }
    }

    @Test func connectorLibraryOrderingFilteringAndRules() async throws {
        let (service, _, seed) = makeService()
        let connectors = try await service.listConnectors().connectors
        let offers = seed.connectorOffers.map { offer in
            ConnectorOffer(
                id: offer.id,
                name: offer.name,
                summary: offer.summary,
                detail: offer.detail,
                address: offer.address,
                available: offer.available,
                note: offer.note
            )
        }
        let all = ConnectorRules.organize(
            connectors: connectors,
            offers: offers,
            query: ""
        )
        #expect(all.attention.map(\.id) == ["stock-room"])
        #expect(all.connected.map(\.id) == ["team-mail", "home-notes"])
        #expect(all.available.map(\.id) == ["shared-notes"])
        #expect(all.notPossible.map(\.id) == ["photo-shelf"])
        #expect(!all.isEmpty)
        #expect(all.available.first?.preset != nil)
        #expect(all.available.first?.preset?.url == "https://notes.example.invalid/mcp")
        #expect(all.notPossible.first?.preset == nil)

        let mail = ConnectorRules.organize(
            connectors: connectors,
            offers: offers,
            query: "  MAIL "
        )
        #expect(mail.attention.isEmpty)
        #expect(mail.connected.map(\.id) == ["team-mail"])
        #expect(mail.available.isEmpty)
        #expect(mail.notPossible.isEmpty)
        let toolMatch = ConnectorRules.organize(
            connectors: connectors,
            offers: offers,
            query: "list storage"
        )
        #expect(toolMatch.attention.map(\.id) == ["stock-room"])
        let photo = ConnectorRules.organize(
            connectors: connectors,
            offers: offers,
            query: "photo"
        )
        #expect(photo.attention.isEmpty)
        #expect(photo.connected.isEmpty)
        #expect(photo.available.isEmpty)
        #expect(photo.notPossible.map(\.id) == ["photo-shelf"])

        let stockOptional: Connector? = connectors.first { (connector: Connector) -> Bool in
            connector.id == "stock-room"
        }
        let stock = try #require(stockOptional)
        let teamOptional: Connector? = connectors.first { (connector: Connector) -> Bool in
            connector.id == "team-mail"
        }
        let team = try #require(teamOptional)
        let configOptional: Connector? = connectors.first { (connector: Connector) -> Bool in
            connector.id == "home-notes"
        }
        let config = try #require(configOptional)
        #expect(ConnectorRules.isAttention(stock))
        #expect(!ConnectorRules.isAttention(team))
        #expect(ConnectorRules.statusText(for: stock) == "Connection timed out")
        #expect(ConnectorRules.statusText(for: team) == "Connected")
        #expect(ConnectorRules.approvalNeedsConfirmation(from: .changes, to: .never))
        #expect(ConnectorRules.approvalNeedsConfirmation(from: .always, to: .never))
        #expect(!ConnectorRules.approvalNeedsConfirmation(from: .never, to: .always))
        #expect(!ConnectorRules.approvalNeedsConfirmation(from: .changes, to: .always))
        #expect(ConnectorRules.canChangeApproval(team, canManage: true))
        #expect(!ConnectorRules.canChangeApproval(team, canManage: false))
        #expect(ConnectorRules.canChangeApproval(config, canManage: true))
        let older = Connector(
            id: "older",
            name: "Older",
            transport: .streamableHTTP,
            enabled: true,
            supportsApproval: false,
            source: .managed,
            status: .connected
        )
        #expect(!ConnectorRules.canChangeApproval(older, canManage: true))
    }

    @Test func workspaceExposesAppearanceAndOffers() async throws {
        let options = DemoOptions(appearance: .light, scenario: .standard)
        let clock = DemoClock(mode: .manual(startingAt: TestSupport.defaultNow))
        let runtime = DemoRuntime(
            options: options,
            clock: clock,
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        #expect(runtime.workspace.appearanceChoice == .light)
        runtime.workspace.changeAppearance(.dark)
        #expect(runtime.appearance == .dark)
        #expect(runtime.workspace.appearanceChoice == .dark)
        let offers = runtime.workspace.connectorOffers()
        let hasAvailableOfferWithAddress: Bool = offers.contains {
            (offer: ConnectorOffer) -> Bool in
            offer.available && offer.address != nil
        }
        #expect(hasAvailableOfferWithAddress)
        let hasUnavailableOfferWithoutPreset: Bool = offers.contains {
            (offer: ConnectorOffer) -> Bool in
            !offer.available && offer.preset == nil
        }
        #expect(hasUnavailableOfferWithoutPreset)
    }
}
