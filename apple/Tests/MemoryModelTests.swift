import Foundation
import Testing
@testable import TapsCore

private func memoryTestAddress() -> ServerAddress {
    guard let address = try? ServerAddress("http://example.test:8787") else {
        fatalError("Could not create the test address.")
    }
    return address
}

private func fixtureMemory(
    id: String = "m1",
    botId: String? = "b1",
    path: String = "profile",
    title: String = "Coffee order",
    body: String = "Flat white with oat milk.",
    status: MemoryStatus = .active,
    confidence: MemoryConfidence = .confirmed,
    origin: MemoryOrigin = .auto,
    sourceChatId: String? = nil,
    sourceMessageId: String? = nil,
    sourceQuote: String? = nil,
    expiresAt: Date? = nil,
    archivedAt: Date? = nil,
    archiveReason: MemoryArchiveReason? = nil,
    supersededBy: String? = nil,
    created: TimeInterval = 100,
    updated: TimeInterval? = nil
) -> MemoryRecord {
    MemoryRecord(
        id: id,
        botId: botId,
        path: path,
        title: title,
        body: body,
        status: status,
        confidence: confidence,
        provenance: MemoryProvenance(
            origin: origin,
            sourceChatId: sourceChatId,
            sourceMessageId: sourceMessageId,
            sourceQuote: sourceQuote
        ),
        expiresAt: expiresAt,
        archivedAt: archivedAt,
        archiveReason: archiveReason,
        supersededBy: supersededBy,
        createdAt: testDate(created),
        updatedAt: testDate(updated ?? created)
    )
}

@MainActor
private func makeMemoryModel(
    service: FakeTapsService,
    tokenStore: MemoryAdminTokenStore = MemoryAdminTokenStore()
) -> MemoryModel {
    MemoryModel(
        botId: "b1",
        address: memoryTestAddress(),
        service: service,
        tokenStore: tokenStore
    )
}

@MainActor
struct MemoryModelTests {
    @Test func groupMappingOrderAndTitles() {
        #expect(MemoryGroup.from(path: "rules") == .rules)
        #expect(MemoryGroup.from(path: "profile") == .profile)
        #expect(MemoryGroup.from(path: "world") == .world)
        #expect(MemoryGroup.from(path: "world/lena") == .world)
        #expect(MemoryGroup.from(path: "workstreams") == .workstreams)
        #expect(MemoryGroup.from(path: "workstreams/trip") == .workstreams)
        #expect(MemoryGroup.from(path: "notes") == .notes)
        #expect(MemoryGroup.from(path: "archive") == .finishedProjects)
        #expect(MemoryGroup.from(path: "archive/old") == .finishedProjects)
        #expect(MemoryGroup.from(path: "misc/thing") == .other)
        #expect(MemoryGroup.from(path: "") == .other)
        #expect(MemoryGroup.allCases == [
            .rules,
            .profile,
            .world,
            .workstreams,
            .notes,
            .finishedProjects,
            .other,
        ])
        #expect(MemoryGroup.allCases.map(\.title) == [
            "Rules",
            "About you",
            "People, places & things",
            "Projects",
            "Notes",
            "Finished projects",
            "Other",
        ])
        #expect(MemoryGroup.editableCases == [.profile, .rules, .world, .workstreams, .notes])
    }

    @Test func slugGenerationAndPaths() {
        #expect(MemoryPath.slug(from: "Café au lait!") == "cafe-au-lait")
        #expect(MemoryPath.slug(from: "  World-Wide  ") == "world-wide")
        #expect(MemoryPath.slug(from: "Lena's allergy") == "lena-s-allergy")
        #expect(MemoryPath.slug(from: "!!!") == "")
        #expect(MemoryPath.slug(from: "___!!!") == "")
        #expect(MemoryPath.slug(from: "-hello") == "hello")
        #expect(MemoryPath.slug(from: "-100% caffè") == "100-caffe")
        #expect(MemoryPath.slug(from: "Hello,   world") == "hello-world")
        #expect(MemoryPath.path(for: .rules, name: "Anything") == "rules")
        #expect(MemoryPath.path(for: .profile, name: "Anything") == "profile")
        #expect(MemoryPath.path(for: .notes, name: "Anything") == "notes")
        #expect(MemoryPath.path(for: .other, name: "Anything") == "notes")
        #expect(MemoryPath.path(for: .world, name: "Lena") == "world/lena")
        #expect(MemoryPath.path(for: .world, name: "!!!") == "world")
        #expect(MemoryPath.path(for: .workstreams, name: "Trip to Lisbon") == "workstreams/trip-to-lisbon")
        #expect(MemoryPath.path(for: .workstreams, name: "!!!") == "workstreams")
        #expect(MemoryPath.path(for: .finishedProjects, name: "Old work") == "archive/old-work")
        #expect(MemoryPath.path(for: .finishedProjects, name: "!!!") == "archive")
        let longName = String(repeating: "a", count: 70)
        #expect(MemoryPath.slug(from: longName).count == 64)
        #expect(MemoryPath.slug(from: longName) == String(repeating: "a", count: 64))
        let trailingHyphen = String(repeating: "a", count: 63) + "-tail"
        #expect(MemoryPath.slug(from: trailingHyphen) == String(repeating: "a", count: 63))
        #expect(MemoryPath.path(for: .world, name: longName) == "world/" + String(repeating: "a", count: 64))
    }

    @Test func defaultTitleUsesFirstSixWords() {
        #expect(
            MemoryPath.defaultTitle(
                from: "  one two three four five six seven eight  "
            ) == "one two three four five six"
        )
        #expect(
            MemoryPath.defaultTitle(
                from: "line one\nline two\tline three line four line five line six line seven"
            ) == "line one line two line three"
        )
        #expect(MemoryPath.defaultTitle(from: "   ") == "")
        let longWord = String(repeating: "x", count: 250)
        let capped = MemoryPath.defaultTitle(from: longWord + " rest of words")
        #expect(capped.count == 200)
    }

    @Test func utcEndDateFormattingAndSerialization() throws {
        let date = try Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            .parse("2027-03-20T23:59:59.999Z")
        #expect(MemoryExpiresAt.formatDisplay(date) == "20 Mar 2027")
        #expect(MemoryExpiresAt.formatUntil(date) == "Until 20 Mar 2027")
        #expect(MemoryExpiresAt.dateString(from: date) == "2027-03-20")
        let roundTrip = MemoryExpiresAt.utcDate(year: 2027, month: 3, day: 20)
        #expect(MemoryExpiresAt.dateString(from: roundTrip) == "2027-03-20")
        #expect(MemoryExpiresAt.formatDisplay(roundTrip) == "20 Mar 2027")
        let record = fixtureMemory(expiresAt: date)
        #expect(record.formattedExpiresAt == "20 Mar 2027")
        #expect(record.formattedUntil == "Until 20 Mar 2027")
    }

    @Test func groupingSortingAndSearch() async {
        let service = FakeTapsService()
        let records = [
            fixtureMemory(
                id: "m1",
                path: "world/lena",
                title: "Lena's allergy",
                body: "Lena is allergic to hazelnuts.",
                confidence: .inferred,
                updated: 300
            ),
            fixtureMemory(
                id: "m2",
                path: "workstreams/garden",
                title: "Balcony garden",
                body: "Tomato plants for spring.",
                confidence: .inferred,
                updated: 400
            ),
            fixtureMemory(
                id: "m0",
                path: "profile",
                title: "Tie breaker",
                body: "Same update time.",
                confidence: .inferred,
                updated: 400
            ),
            fixtureMemory(
                id: "c1",
                path: "rules",
                title: "Short answers first",
                body: "Start with the answer.",
                confidence: .confirmed,
                updated: 200
            ),
            fixtureMemory(
                id: "c2",
                path: "rules",
                title: "Metric units",
                body: "Use kilometres and kilograms.",
                confidence: .confirmed,
                updated: 300
            ),
            fixtureMemory(
                id: "c3",
                path: "profile",
                title: "Coffee order",
                body: "Flat white with oat milk.",
                confidence: .confirmed,
                updated: 100
            ),
            fixtureMemory(
                id: "c4",
                path: "world/lena",
                title: "Lena",
                body: "Sister who lives nearby.",
                confidence: .confirmed,
                updated: 250
            ),
            fixtureMemory(
                id: "c5",
                path: "workstreams/trip",
                title: "Trip to Lisbon",
                body: "Flying on 12 March.",
                confidence: .confirmed,
                updated: 150
            ),
            fixtureMemory(
                id: "c6",
                path: "notes",
                title: "Parking spot",
                body: "Level 3, row F.",
                confidence: .confirmed,
                updated: 120
            ),
            fixtureMemory(
                id: "c7",
                path: "archive/old",
                title: "Old project",
                body: "Finished last year.",
                confidence: .confirmed,
                updated: 110
            ),
            fixtureMemory(
                id: "c8",
                path: "misc/custom",
                title: "Custom path",
                body: "Lives in the other group.",
                confidence: .confirmed,
                updated: 130
            ),
        ]
        service.memoryStore.setMemories(records)
        let model = makeMemoryModel(service: service)
        await model.load()

        #expect(model.hasLoaded)
        #expect(model.toCheck.map(\.id) == ["m0", "m2", "m1"])
        #expect(model.confirmed.map(\.id) == ["c2", "c4", "c1", "c5", "c8", "c6", "c7", "c3"])
        #expect(model.filteredGroups.map(\.group) == [
            .rules,
            .profile,
            .world,
            .workstreams,
            .notes,
            .finishedProjects,
            .other,
        ])
        #expect(model.filteredGroups[0].items.map(\.id) == ["c2", "c1"])
        #expect(model.filteredGroups[1].items.map(\.id) == ["c3"])
        #expect(model.filteredGroups[2].items.map(\.id) == ["c4"])
        #expect(model.filteredGroups[3].items.map(\.id) == ["c5"])
        #expect(model.filteredGroups[4].items.map(\.id) == ["c6"])
        #expect(model.filteredGroups[5].items.map(\.id) == ["c7"])
        #expect(model.filteredGroups[6].items.map(\.id) == ["c8"])
        #expect(model.orderedVisibleIds() == [
            "m0", "m2", "m1",
            "c2", "c1", "c3", "c4", "c5", "c6", "c7", "c8",
        ])

        model.searchQuery = "HAZELNUTS"
        #expect(model.hasSearchQuery)
        #expect(model.filteredToCheck.map(\.id) == ["m1"])
        #expect(model.filteredGroups.isEmpty)
        #expect(!model.hasNoSearchResults)

        model.searchQuery = "coffee"
        #expect(model.filteredToCheck.isEmpty)
        #expect(model.filteredGroups.map(\.group) == [.profile])
        #expect(model.filteredGroups.first?.items.map(\.id) == ["c3"])

        model.searchQuery = "zzz-nothing"
        #expect(model.hasNoSearchResults)

        model.searchQuery = ""
        #expect(!model.hasSearchQuery)
        #expect(!model.hasNoSearchResults)

        service.memoryStore.setMemories([
            fixtureMemory(id: "only", path: "profile", confidence: .confirmed, updated: 10),
        ])
        await model.refresh()
        #expect(model.toCheck.isEmpty)
        #expect(model.filteredGroups.map(\.group) == [.profile])
        #expect(model.filteredGroups.first?.items.map(\.id) == ["only"])
    }

    @Test func formDraftCreateAndEditPayloads() {
        var draft = MemoryFormDraft()
        #expect(!draft.isEditing)
        #expect(!draft.hasChanges)
        #expect(!draft.canSave)
        #expect(draft.group == .profile)
        #expect(!draft.hasEndDate)
        #expect(draft.body.isEmpty)
        #expect(draft.title.isEmpty)

        draft.body = "  Plan a balcony garden with herbs and two tomato plants for spring  "
        #expect(draft.hasChanges)
        #expect(draft.canSave)
        draft.group = .workstreams
        let create = draft.makeCreate(botId: "b1")
        #expect(create.botId == "b1")
        #expect(create.title == "Plan a balcony garden with herbs")
        #expect(create.path == "workstreams/plan-a-balcony-garden-with-herbs")
        #expect(create.body == "Plan a balcony garden with herbs and two tomato plants for spring")
        #expect(create.expiresAt == nil)

        draft.title = "  Léa's Café!  "
        draft.group = .world
        draft.hasEndDate = true
        draft.endDate = MemoryExpiresAt.utcDate(year: 2027, month: 3, day: 20)
        let withExpiry = draft.makeCreate(botId: "b1")
        #expect(withExpiry.title == "Léa's Café!")
        #expect(withExpiry.path == "world/lea-s-cafe")
        #expect(withExpiry.expiresAt == "2027-03-20")

        let original = fixtureMemory(
            id: "m1",
            path: "world/lena",
            title: "Lena's allergy",
            body: "Lena is allergic to hazelnuts.",
            confidence: .inferred,
            created: 100,
            updated: 100
        )
        var edit = MemoryFormDraft(editing: original)
        #expect(edit.isEditing)
        #expect(!edit.hasChanges)
        #expect(!edit.canSave)
        #expect(edit.group == .world)
        #expect(edit.makePatch().isEmpty)

        edit.body = "Lena is allergic to hazelnuts and walnuts."
        #expect(edit.hasChanges)
        #expect(edit.canSave)
        var patch = edit.makePatch()
        #expect(patch.path == nil)
        #expect(patch.title == nil)
        #expect(patch.body == "Lena is allergic to hazelnuts and walnuts.")
        #expect(patch.expiresAt == .keep)

        edit.title = "Lena's allergies"
        patch = edit.makePatch()
        #expect(patch.path == nil)
        #expect(patch.title == "Lena's allergies")
        #expect(patch.body == "Lena is allergic to hazelnuts and walnuts.")
        #expect(patch.expiresAt == .keep)

        edit.title = original.title
        edit.body = original.body
        edit.group = .workstreams
        patch = edit.makePatch()
        #expect(patch.path == "workstreams/lena-s-allergy")
        #expect(patch.title == nil)
        #expect(patch.body == nil)
        #expect(patch.expiresAt == .keep)

        edit.group = .world
        edit.hasEndDate = true
        edit.endDate = MemoryExpiresAt.utcDate(year: 2027, month: 3, day: 20)
        patch = edit.makePatch()
        #expect(patch.path == nil)
        #expect(patch.title == nil)
        #expect(patch.body == nil)
        #expect(patch.expiresAt == .set("2027-03-20"))

        edit.hasEndDate = false
        patch = edit.makePatch()
        #expect(patch.expiresAt == .keep)

        let originalWithExpiry = fixtureMemory(
            id: "m2",
            path: "notes",
            title: "Parking",
            body: "Level 3.",
            expiresAt: MemoryExpiresAt.utcDate(year: 2027, month: 3, day: 20)
        )
        var removeExpiry = MemoryFormDraft(editing: originalWithExpiry)
        #expect(!removeExpiry.hasChanges)
        #expect(removeExpiry.hasEndDate)
        removeExpiry.hasEndDate = false
        #expect(removeExpiry.hasChanges)
        #expect(removeExpiry.makePatch().expiresAt == .remove)
    }

    @Test func confirmMovesToConfirmedAndRollsBack() async {
        let service = FakeTapsService()
        service.memoryStore.setMemories([
            fixtureMemory(id: "m1", confidence: .inferred, updated: 100),
        ])
        let model = makeMemoryModel(service: service)
        await model.load()
        #expect(model.toCheck.map(\.id) == ["m1"])

        let confirmed = await model.confirm(id: "m1")
        #expect(confirmed)
        #expect(model.toCheck.isEmpty)
        #expect(model.confirmed.map(\.id) == ["m1"])
        #expect(model.confirmed.first?.confidence == .confirmed)
        let confirmCalls = service.memoryStore.itemCalls(.confirm)
        #expect(confirmCalls.count == 1)
        #expect(confirmCalls.first?.id == "m1")
        #expect(confirmCalls.first?.botId == "b1")

        service.memoryStore.setMemories([
            fixtureMemory(id: "m2", confidence: .inferred, updated: 100),
        ])
        await model.refresh()
        service.memoryStore.setItemError(.server(status: 500, code: "server_error", message: "Failed."))
        let rolledBack = await model.confirm(id: "m2")
        #expect(!rolledBack)
        #expect(model.toCheck.map(\.id) == ["m2"])
        #expect(model.confirmed.isEmpty)
        #expect(model.inlineProblem == "Failed.")
    }

    @Test func confirmReloadsOnNotFoundAndInvalidState() async {
        let service = FakeTapsService()
        service.memoryStore.setMemories([
            fixtureMemory(id: "m1", confidence: .inferred, updated: 100),
        ])
        let model = makeMemoryModel(service: service)
        await model.load()
        service.memoryStore.setMemories([
            fixtureMemory(id: "m2", confidence: .inferred, updated: 200),
        ])
        service.memoryStore.setItemError(.server(status: 404, code: "not_found", message: "Not found."))
        let first = await model.confirm(id: "m1")
        #expect(!first)
        #expect(model.toCheck.map(\.id) == ["m2"])
        #expect(model.inlineProblem == "This memory changed. The list is up to date again.")

        service.memoryStore.setMemories([
            fixtureMemory(id: "m3", confidence: .inferred, updated: 300),
        ])
        service.memoryStore.setItemError(.server(status: 409, code: "invalid_state", message: "Archived."))
        let second = await model.confirm(id: "m2")
        #expect(!second)
        #expect(model.toCheck.map(\.id) == ["m3"])
        #expect(model.inlineProblem == "This memory changed. The list is up to date again.")
    }

    @Test func archiveShowsUndoAndUndoRestores() async {
        let service = FakeTapsService()
        service.memoryStore.setMemories([
            fixtureMemory(id: "m1", path: "world/lena", title: "Lena's allergy", confidence: .inferred, updated: 100),
            fixtureMemory(id: "c1", path: "rules", title: "Metric units", confidence: .confirmed, updated: 90),
        ])
        let model = makeMemoryModel(service: service)
        await model.load()

        let archivedInferred = await model.archive(id: "m1")
        #expect(archivedInferred)
        #expect(model.toCheck.isEmpty)
        #expect(model.undoBanner?.id == "m1")
        #expect(model.undoBanner?.title == "Lena's allergy")
        #expect(model.archived.map(\.id) == ["m1"])

        let undone = await model.undoArchive()
        #expect(undone)
        #expect(model.undoBanner == nil)
        #expect(model.archived.isEmpty)
        #expect(model.confirmed.map(\.id) == ["m1", "c1"])
        #expect(model.toCheck.isEmpty)
        #expect(service.memoryStore.itemCalls(.archive).count == 1)
        #expect(service.memoryStore.itemCalls(.restore).count == 1)

        service.memoryStore.setItemError(.server(status: 500, code: "server_error", message: "Failed."))
        let failedArchive = await model.archive(id: "c1")
        #expect(!failedArchive)
        #expect(model.confirmed.map(\.id) == ["m1", "c1"])
        #expect(model.undoBanner == nil)
        service.memoryStore.setItemError(nil)

        let archivedConfirmed = await model.archive(id: "c1")
        #expect(archivedConfirmed)
        #expect(model.confirmed.map(\.id) == ["m1"])
        #expect(model.undoBanner?.id == "c1")
        model.dismissUndoBanner()
        #expect(model.undoBanner == nil)
    }

    @Test func restoreFromArchiveMovesToConfirmed() async {
        let service = FakeTapsService()
        service.memoryStore.setMemories([
            fixtureMemory(
                id: "a1",
                path: "notes",
                title: "Parking spot",
                body: "The car is on level 3.",
                status: .archived,
                confidence: .confirmed,
                archivedAt: testDate(200),
                archiveReason: .expired,
                updated: 200
            ),
        ])
        let model = makeMemoryModel(service: service)
        await model.loadArchive()
        #expect(model.hasLoadedArchive)
        #expect(model.archived.map(\.id) == ["a1"])

        let restored = await model.restore(id: "a1")
        #expect(restored)
        #expect(model.archived.isEmpty)
        #expect(model.confirmed.map(\.id) == ["a1"])
        #expect(model.confirmed.first?.status == .active)
        #expect(model.confirmed.first?.confidence == .confirmed)
        #expect(service.memoryStore.itemCalls(.restore).count == 1)
    }

    @Test func archiveHidesSupersededAndDuplicateEntries() async {
        let service = FakeTapsService()
        let archived = [
            fixtureMemory(id: "a1", status: .archived, archivedAt: testDate(100), archiveReason: .manual, updated: 100),
            fixtureMemory(id: "a2", status: .archived, archivedAt: testDate(300), archiveReason: .expired, updated: 300),
            fixtureMemory(id: "a3", status: .archived, archivedAt: testDate(200), archiveReason: .duplicate, updated: 200),
            fixtureMemory(id: "a4", status: .archived, archivedAt: testDate(250), archiveReason: .superseded, updated: 250),
            fixtureMemory(id: "a5", status: .archived, archivedAt: testDate(150), archiveReason: .obsolete, updated: 150),
            fixtureMemory(id: "a6", status: .archived, archivedAt: testDate(120), archiveReason: .contradicted, updated: 120),
            fixtureMemory(id: "a7", status: .archived, archivedAt: testDate(110), archiveReason: .stale, updated: 110),
        ]
        service.memoryStore.setMemories(archived)
        let model = makeMemoryModel(service: service)
        await model.loadArchive()
        #expect(model.archived.map(\.id) == ["a2", "a5", "a6", "a7", "a1"])
        #expect(!model.archived.contains { $0.archiveReason == .superseded })
        #expect(!model.archived.contains { $0.archiveReason == .duplicate })
    }

    @Test func deleteRemovesFromAllListsAndFetchedDetail() async {
        let service = FakeTapsService()
        service.memoryStore.setMemories([
            fixtureMemory(id: "m1", confidence: .confirmed, updated: 100),
            fixtureMemory(
                id: "a1",
                status: .archived,
                archivedAt: testDate(90),
                archiveReason: .manual,
                updated: 90
            ),
        ])
        let model = makeMemoryModel(service: service)
        await model.load()
        await model.loadArchive()
        #expect(model.confirmed.map(\.id) == ["m1"])
        #expect(model.archived.map(\.id) == ["a1"])

        let deletedActive = await model.delete(id: "m1")
        #expect(deletedActive)
        #expect(model.confirmed.isEmpty)
        #expect(model.memory(id: "m1") == nil)

        let deletedArchived = await model.delete(id: "a1")
        #expect(deletedArchived)
        #expect(model.archived.isEmpty)
        #expect(model.memory(id: "a1") == nil)

        let fetched = fixtureMemory(id: "f1", title: "Fetched", confidence: .confirmed, updated: 300)
        service.memoryStore.addMemory(fetched)
        let loaded = await model.loadMemory(id: "f1")
        #expect(loaded?.id == "f1")
        #expect(model.fetchedDetail?.id == "f1")
        #expect(service.memoryStore.getCalls.last?.id == "f1")
        #expect(service.memoryStore.getCalls.last?.botId == "b1")

        let deletedFetched = await model.delete(id: "f1")
        #expect(deletedFetched)
        #expect(model.fetchedDetail == nil)
        #expect(model.memory(id: "f1") == nil)
        #expect(service.memoryStore.itemCalls(.delete).count == 3)
    }

    @Test func settingsTogglesOptimisticAndClearBotOverrides() async {
        let service = FakeTapsService()
        service.memoryStore.setBotSettings("b1", learningPaused: true, allowSensitive: false)
        let model = makeMemoryModel(service: service)
        await model.load()
        #expect(!model.isLearningOn)
        #expect(model.settings?.learningPaused == true)

        await model.setLearningEnabled(true)
        #expect(model.isLearningOn)
        #expect(model.settings?.learningPaused == false)
        #expect(model.settingsProblem == nil)
        let updates = service.memoryStore.settingsUpdateCalls
        #expect(updates.count == 2)
        #expect(updates[0].botId == nil)
        #expect(updates[0].patch.learningPaused == .set(false))
        #expect(updates[1].botId == "b1")
        #expect(updates[1].patch.learningPaused == .clear)

        service.memoryStore.setBotSettings("b1", learningPaused: nil, allowSensitive: false)
        await model.refresh()
        #expect(model.allowSensitive == false)
        await model.setAllowSensitive(true)
        #expect(model.allowSensitive)
        let sensitiveUpdates = Array(service.memoryStore.settingsUpdateCalls.dropFirst(2))
        #expect(sensitiveUpdates.count == 2)
        #expect(sensitiveUpdates[0].botId == nil)
        #expect(sensitiveUpdates[0].patch.allowSensitive == .set(true))
        #expect(sensitiveUpdates[1].botId == "b1")
        #expect(sensitiveUpdates[1].patch.allowSensitive == .clear)

        service.memoryStore.setBotSettings("b1", provider: "old", model: "old-model")
        await model.refresh()
        await model.setLearningModel(provider: "openai", model: "gpt-5")
        #expect(model.settings?.memoryProvider == "openai")
        #expect(model.settings?.memoryModel == "gpt-5")
        let modelUpdates = Array(service.memoryStore.settingsUpdateCalls.dropFirst(4))
        #expect(modelUpdates.count == 2)
        #expect(modelUpdates[0].botId == nil)
        #expect(modelUpdates[0].patch.model == .set(provider: "openai", model: "gpt-5"))
        #expect(modelUpdates[1].botId == "b1")
        #expect(modelUpdates[1].patch.model == .clear)

        await model.setLearningModel(provider: nil, model: nil)
        #expect(model.settings?.memoryProvider == nil)
        #expect(model.settings?.memoryModel == nil)
    }

    @Test func settingsRollBackOptimisticallyAndOnFailure() async {
        let service = FakeTapsService()
        let model = makeMemoryModel(service: service)
        await model.load()
        #expect(model.isLearningOn)

        let gate = AsyncGate()
        service.memoryStore.setSettingsUpdateGate(gate)
        let task = Task { @MainActor in
            await model.setLearningEnabled(false)
        }
        await waitUntil { service.memoryStore.settingsUpdateCalls.count == 1 }
        #expect(!model.isLearningOn)
        #expect(model.settings?.learningPaused == true)
        #expect(model.isSavingSettings)
        gate.open()
        await task.value
        #expect(!model.isLearningOn)
        #expect(!model.isSavingSettings)

        service.memoryStore.setSettingsUpdateGate(nil)
        service.memoryStore.setSettingsUpdateError(.server(status: 500, code: "server_error", message: "Settings failed."))
        await model.setLearningEnabled(true)
        #expect(!model.isLearningOn)
        #expect(model.settings?.learningPaused == true)
        #expect(model.settingsProblem == "Settings failed.")

        service.memoryStore.setSettingsUpdateError(nil)
        await model.setAllowSensitive(true)
        #expect(model.allowSensitive)
    }

    @Test func exportReturnsSanitizedFile() async throws {
        let service = FakeTapsService()
        let bytes = Data("{\"version\":2,\"memories\":[]}".utf8)
        service.memoryStore.setExportData(bytes)
        let model = makeMemoryModel(service: service)
        await model.load()
        let file = await model.exportFile()
        let exported = try #require(file)
        #expect(exported.filename == "taps-memories.json")
        #expect(exported.data == bytes)
        #expect(exported.contentTypeIdentifier == "public.json")
        let call = try #require(service.memoryStore.exportCalls.first)
        #expect(call.botId == "b1")
        #expect(call.includeArchived)
        #expect(call.includeShared)
    }

    @Test func adminTokenStatesAndUnlock() async {
        let address = memoryTestAddress()
        let tokenStore = MemoryAdminTokenStore()
        let service = FakeTapsService()
        service.memoryStore.setListError(.server(status: 401, code: "admin_token_required", message: "Token required."))
        let model = makeMemoryModel(service: service, tokenStore: tokenStore)
        await model.load()
        #expect(model.loadProblem == .needsAdminToken(wrongToken: false))
        #expect(!model.hasLoaded)

        tokenStore.save("stale-token", for: address)
        service.memoryStore.setListError(.server(status: 401, code: "admin_token_invalid", message: "Bad token."))
        model.tokenText = "  bad-token  "
        await model.unlock()
        #expect(model.loadProblem == .needsAdminToken(wrongToken: true))
        #expect(tokenStore.token(for: address) == nil)

        service.memoryStore.setListError(nil)
        model.tokenText = "  good-token  "
        await model.unlock()
        #expect(model.loadProblem == nil)
        #expect(model.hasLoaded)
        #expect(model.tokenText == "")
        #expect(tokenStore.token(for: address) == "good-token")
        #expect(service.memoryStore.listCalls.last?.adminToken == "good-token")
        #expect(service.memoryStore.settingsCalls.last?.adminToken == "good-token")
    }

    @Test func serverNeedsUpdateOnList404() async {
        let service = FakeTapsService()
        service.memoryStore.setListError(.server(status: 404, code: "not_found", message: "Not found."))
        let model = makeMemoryModel(service: service)
        await model.load()
        #expect(model.loadProblem == .serverNeedsUpdate)
        #expect(!model.hasLoaded)
    }

    @Test func saveFormDuplicateAndSecretErrorsKeepText() async {
        let service = FakeTapsService()
        let model = makeMemoryModel(service: service)
        await model.load()

        model.beginNewMemory()
        model.activeForm?.body = "Flat white with oat milk."
        model.activeForm?.title = "Coffee order"
        service.memoryStore.setCreateError(
            .server(status: 409, code: "duplicate_memory", message: "Duplicate.")
        )
        let duplicate = await model.saveForm()
        #expect(duplicate == nil)
        #expect(model.formProblem == "You already have this memory.")
        #expect(model.activeForm?.body == "Flat white with oat milk.")
        #expect(model.activeForm?.title == "Coffee order")

        service.memoryStore.setCreateError(
            .server(
                status: 400,
                code: "invalid_request",
                message: "Passwords, keys, tokens, and payment card numbers cannot be stored in memory."
            )
        )
        let secret = await model.saveForm()
        #expect(secret == nil)
        #expect(model.formProblem == "Passwords, keys, tokens, and payment card numbers cannot be stored in memory.")
        #expect(model.activeForm?.body == "Flat white with oat milk.")
        #expect(service.memoryStore.createCalls.count == 2)

        service.memoryStore.setCreateError(nil)
        model.activeForm?.body = "Prefers tea in the afternoon."
        model.activeForm?.title = ""
        let saved = await model.saveForm()
        #expect(saved?.title == "Prefers tea in the afternoon.")
        #expect(saved?.path == "profile")
        #expect(model.activeForm == nil)
        #expect(model.formProblem == nil)
        #expect(model.confirmed.contains { $0.id == saved?.id })
    }

    @Test func saveFormEditStaleReloadsAndClearsForm() async {
        let service = FakeTapsService()
        service.memoryStore.setMemories([
            fixtureMemory(id: "m1", title: "Coffee", body: "Flat white.", confidence: .inferred, updated: 100),
            fixtureMemory(id: "m2", title: "Tea", body: "Green tea.", confidence: .confirmed, updated: 110),
        ])
        let model = makeMemoryModel(service: service)
        await model.load()

        guard let original = model.memory(id: "m1") else {
            Issue.record("Missing memory")
            return
        }
        model.beginEdit(original)
        model.activeForm?.body = "Flat white with oat milk."
        service.memoryStore.setUpdateError(.server(status: 409, code: "invalid_state", message: "Archived."))
        let stale = await model.saveForm()
        #expect(stale == nil)
        #expect(model.activeForm == nil)
        #expect(model.inlineProblem == "This memory changed. The list is up to date again.")

        guard let second = model.memory(id: "m2") else {
            Issue.record("Missing memory")
            return
        }
        model.beginEdit(second)
        model.activeForm?.body = "Green tea with lemon."
        service.memoryStore.setUpdateError(.server(status: 404, code: "not_found", message: "Not found."))
        let missing = await model.saveForm()
        #expect(missing == nil)
        #expect(model.activeForm == nil)
        #expect(model.inlineProblem == "This memory changed. The list is up to date again.")
    }

    @Test func loadEmptyStatesAndLimitNotice() async {
        let service = FakeTapsService()
        let gate = AsyncGate()
        service.memoryStore.setListGate(gate)
        let model = makeMemoryModel(service: service)
        let task = Task { @MainActor in
            await model.load()
        }
        await waitUntil { service.memoryStore.listCalls.count == 1 }
        #expect(model.isLoading)
        #expect(!model.hasLoaded)
        gate.open()
        await task.value
        #expect(!model.isLoading)
        #expect(model.hasLoaded)
        #expect(model.isEmpty)
        #expect(model.isLearningOn)
        #expect(model.showsLimitNotice == false)

        service.memoryStore.setListGate(nil)
        service.memoryStore.setGlobalSettings(learningPaused: true)
        await model.refresh()
        #expect(model.isEmpty)
        #expect(!model.isLearningOn)

        let many = (0..<200).map { index in
            fixtureMemory(
                id: String(format: "m%03d", index),
                path: "notes",
                title: "Memory \(index)",
                body: "Body \(index)",
                confidence: .confirmed,
                updated: TimeInterval(1000 + index)
            )
        }
        service.memoryStore.setMemories(many)
        await model.refresh()
        #expect(model.confirmed.count == 200)
        #expect(model.showsLimitNotice)
    }

    @Test func refreshFailureKeepsExistingListAndShowsInlineProblem() async {
        let service = FakeTapsService()
        service.memoryStore.setMemories([
            fixtureMemory(id: "m1", title: "Coffee", body: "Flat white.", confidence: .confirmed, updated: 100),
        ])
        let model = makeMemoryModel(service: service)
        await model.load()
        #expect(model.confirmed.count == 1)
        #expect(model.loadProblem == nil)

        service.memoryStore.setListError(.server(status: 500, code: "server_error", message: "Boom."))
        await model.refresh()
        #expect(model.confirmed.map(\.id) == ["m1"])
        #expect(model.hasLoaded)
        #expect(model.loadProblem == nil)
        #expect(model.inlineProblem == "Boom.")

        service.memoryStore.setListError(nil)
        await model.refresh()
        #expect(model.inlineProblem == nil)
        #expect(model.confirmed.map(\.id) == ["m1"])
    }

    @Test func fetchedDetailOlderMemoryCanBeConfirmedAndArchivedWithRollback() async {
        let service = FakeTapsService()
        let olderInferred = fixtureMemory(
            id: "old-1",
            path: "world/lena",
            title: "Older inferred",
            body: "Outside the first 200.",
            confidence: .inferred,
            updated: 50
        )
        service.memoryStore.setMemories([olderInferred])
        let model = makeMemoryModel(service: service)
        let loaded = await model.loadMemory(id: "old-1")
        #expect(loaded?.id == "old-1")
        #expect(model.fetchedDetail?.id == "old-1")

        service.memoryStore.setItemError(.server(status: 500, code: "server_error", message: "Confirm failed."))
        let confirmFailed = await model.confirm(id: "old-1")
        #expect(!confirmFailed)
        #expect(model.fetchedDetail?.confidence == .inferred)
        #expect(model.confirmed.isEmpty)

        service.memoryStore.setItemError(nil)
        let confirmed = await model.confirm(id: "old-1")
        #expect(confirmed)
        #expect(model.fetchedDetail?.confidence == .confirmed)
        #expect(model.confirmed.map(\.id) == ["old-1"])

        let olderConfirmed = fixtureMemory(
            id: "old-2",
            path: "notes",
            title: "Older confirmed",
            body: "Also outside the first 200.",
            confidence: .confirmed,
            updated: 40
        )
        service.memoryStore.addMemory(olderConfirmed)
        let loadedSecond = await model.loadMemory(id: "old-2")
        #expect(loadedSecond?.id == "old-2")

        service.memoryStore.setItemError(.server(status: 500, code: "server_error", message: "Archive failed."))
        let archiveFailed = await model.archive(id: "old-2")
        #expect(!archiveFailed)
        #expect(model.fetchedDetail?.status == .active)
        #expect(model.undoBanner == nil)

        service.memoryStore.setItemError(nil)
        let archived = await model.archive(id: "old-2")
        #expect(archived)
        #expect(model.fetchedDetail?.status == .archived)
        #expect(model.undoBanner?.id == "old-2")
    }

    @Test func remoteSearchFindsOlderMemoriesIgnoresStaleAndSupportsActions() async {
        let service = FakeTapsService()
        var records = (0..<200).map { index in
            fixtureMemory(
                id: String(format: "c%03d", index),
                path: "notes",
                title: "Recent \(index)",
                body: "Body \(index)",
                confidence: .confirmed,
                updated: TimeInterval(2000 + index)
            )
        }
        let olderMatch = fixtureMemory(
            id: "old-inferred",
            path: "world/lena",
            title: "Older hazelnut note",
            body: "Lena avoids hazelnuts.",
            confidence: .inferred,
            updated: 100
        )
        let staleMatch = fixtureMemory(
            id: "old-stale",
            path: "profile",
            title: "Stale match",
            body: "Should be ignored.",
            confidence: .confirmed,
            updated: 90
        )
        records.append(olderMatch)
        service.memoryStore.setMemories(records)

        let stalePair = AsyncStream<Void>.makeStream()
        let freshPair = AsyncStream<Void>.makeStream()
        let staleStream = stalePair.stream
        let freshStream = freshPair.stream
        let staleContinuation = stalePair.continuation
        let freshContinuation = freshPair.continuation

        service.memoryStore.setListHandler { _, _, query in
            if query == "stale" {
                for await _ in staleStream {
                    break
                }
                return [staleMatch]
            }
            for await _ in freshStream {
                break
            }
            return [olderMatch]
        }

        let model = MemoryModel(
            botId: "b1",
            address: memoryTestAddress(),
            service: service,
            tokenStore: MemoryAdminTokenStore(),
            searchDebounce: .zero,
            pause: { _ in }
        )
        await model.load()
        #expect(model.showsLimitNotice)

        model.updateSearchQuery("stale")
        await waitUntil { service.memoryStore.listCalls.contains { $0.query == "stale" } }
        model.updateSearchQuery("hazelnut")
        await waitUntil { service.memoryStore.listCalls.contains { $0.query == "hazelnut" } }

        freshContinuation.yield(())
        await waitUntil { !model.isSearchingRemote && model.filteredToCheck.map(\.id) == ["old-inferred"] }

        staleContinuation.yield(())
        for _ in 0..<5 {
            await Task.yield()
        }
        #expect(model.filteredToCheck.map(\.id) == ["old-inferred"])
        #expect(model.filteredGroups.isEmpty)

        let confirmed = await model.confirm(id: "old-inferred")
        #expect(confirmed)
        #expect(model.filteredToCheck.isEmpty)
        #expect(model.filteredGroups.flatMap(\.items).map(\.id) == ["old-inferred"])

        model.updateSearchQuery("")
        #expect(model.remoteSearchResults.isEmpty)
        #expect(!model.hasSearchQuery)
        #expect(model.confirmed.count == 201)

        staleContinuation.finish()
        freshContinuation.finish()
    }

    @Test func missingDetailAndFailedArchiveExposeErrorsInsteadOfSpinning() async {
        let service = FakeTapsService()
        let model = makeMemoryModel(service: service)

        let missing = await model.loadMemory(id: "deleted-id")
        #expect(missing == nil)
        #expect(!model.isLoadingDetail)
        #expect(model.detailProblem == "This memory changed. The list is up to date again.")

        service.memoryStore.setListError(.server(status: 500, code: "server_error", message: "Archive unavailable."))
        await model.loadArchive()
        #expect(!model.hasLoadedArchive)
        #expect(!model.isLoadingArchive)
        #expect(model.archiveProblem == "Archive unavailable.")

        service.memoryStore.setListError(nil)
        await model.loadArchive()
        #expect(model.hasLoadedArchive)
        #expect(model.archiveProblem == nil)
    }

    @Test func learningStatusTextIsNilWhenUnknownOrLocked() async {
        let service = FakeTapsService()
        let model = makeMemoryModel(service: service)
        #expect(model.learningStatusText == nil)

        service.memoryStore.setSettingsError(.server(status: 401, code: "admin_token_required", message: "Token required."))
        await model.loadSettings()
        #expect(model.learningStatusText == nil)
        #expect(model.loadProblem == .needsAdminToken(wrongToken: false))

        service.memoryStore.setSettingsError(nil)
        service.memoryStore.setGlobalSettings(learningPaused: false)
        await model.loadSettings()
        #expect(model.learningStatusText == "Learning on")

        service.memoryStore.setGlobalSettings(learningPaused: true)
        await model.loadSettings()
        #expect(model.learningStatusText == "Learning off")
    }
}
