import Foundation
import Testing
import TapsCore

@Suite("Memory")
@MainActor
struct MemoryTests {
    private func memory(
        id: String,
        scope: MemoryScope = .bot(DemoSeed.botID),
        path: String = "notes",
        title: String = "Title",
        body: String = "Body",
        status: MemoryStatus = .active,
        confidence: MemoryConfidence = .confirmed,
        createdAt: Date,
        updatedAt: Date? = nil,
        archivedAt: Date? = nil,
        archiveReason: MemoryArchiveReason? = nil
    ) -> MemoryItem {
        MemoryItem(
            id: id,
            scope: scope,
            path: path,
            title: title,
            body: body,
            status: status,
            confidence: confidence,
            provenance: DemoMemoryProvenance(origin: .user),
            expiresAt: nil,
            archivedAt: archivedAt,
            archiveReason: archiveReason,
            supersededBy: nil,
            createdAt: createdAt,
            updatedAt: updatedAt ?? createdAt
        )
    }

    @Test func groupsPathsAndExpiryMatchRules() {
        let expectedGroups: [DemoMemoryGroup] = [
            .rules,
            .profile,
            .world,
            .workstreams,
            .notes,
            .finishedProjects,
            .other,
        ]
        let groupsMatch: Bool = DemoMemoryGroup.allCases == expectedGroups
        #expect(groupsMatch)
        let groupTitles: [String] = DemoMemoryGroup.allCases.map(\.title)
        let expectedGroupTitles: [String] = [
            "Rules",
            "About you",
            "People, places and things",
            "Projects",
            "Notes",
            "Finished projects",
            "Other",
        ]
        #expect(groupTitles == expectedGroupTitles)
        #expect(DemoMemoryGroup.editableCases == [.profile, .rules, .world, .workstreams, .notes])
        #expect(DemoMemoryGroup.from(path: "rules") == .rules)
        #expect(DemoMemoryGroup.from(path: "profile") == .profile)
        #expect(DemoMemoryGroup.from(path: "world") == .world)
        #expect(DemoMemoryGroup.from(path: "world/hazelnut") == .world)
        #expect(DemoMemoryGroup.from(path: "workstreams/trip") == .workstreams)
        #expect(DemoMemoryGroup.from(path: "notes") == .notes)
        #expect(DemoMemoryGroup.from(path: "archive/old") == .finishedProjects)
        #expect(DemoMemoryGroup.from(path: "misc/thing") == .other)
        #expect(DemoMemoryGroup.from(path: "") == .other)

        #expect(DemoMemoryPath.slug(from: "Café au lait!") == "cafe-au-lait")
        #expect(DemoMemoryPath.slug(from: "  World-Wide  ") == "world-wide")
        #expect(DemoMemoryPath.slug(from: "Hazelnut's allergy") == "hazelnut-s-allergy")
        #expect(DemoMemoryPath.slug(from: "!!!") == "")
        #expect(DemoMemoryPath.slug(from: "_hi_") == "hi_")
        #expect(DemoMemoryPath.slug(from: "___!!!") == "")
        #expect(DemoMemoryPath.slug(from: "-hello") == "hello")
        #expect(DemoMemoryPath.slug(from: "-100% caffè") == "100-caffe")
        #expect(DemoMemoryPath.slug(from: "Hello,   world") == "hello-world")
        #expect(DemoMemoryPath.path(for: .rules, name: "Anything") == "rules")
        #expect(DemoMemoryPath.path(for: .profile, name: "Anything") == "profile")
        #expect(DemoMemoryPath.path(for: .notes, name: "Anything") == "notes")
        #expect(DemoMemoryPath.path(for: .other, name: "Anything") == "notes")
        #expect(DemoMemoryPath.path(for: .world, name: "Hazelnut") == "world/hazelnut")
        #expect(DemoMemoryPath.path(for: .world, name: "!!!") == "world")
        #expect(DemoMemoryPath.path(for: .workstreams, name: "Trip to the coast") == "workstreams/trip-to-the-coast")
        #expect(DemoMemoryPath.path(for: .finishedProjects, name: "Old work") == "archive/old-work")
        let longName = String(repeating: "a", count: 70)
        #expect(DemoMemoryPath.slug(from: longName).count == 64)
        let trailing = String(repeating: "a", count: 63) + "-tail"
        #expect(DemoMemoryPath.slug(from: trailing) == String(repeating: "a", count: 63))
        #expect(DemoMemoryPath.defaultTitle(from: "  one two three four five six seven  ") == "one two three four five six")
        let longDefaultTitle: String = DemoMemoryPath.defaultTitle(
            from: "line one\nline two\tline three line four line five line six line seven"
        )
        #expect(longDefaultTitle == "line one line two line three")
        #expect(DemoMemoryPath.defaultTitle(from: "   ") == "")
        #expect(DemoMemoryPath.defaultTitle(from: String(repeating: "x", count: 250) + " rest").count == 200)

        let date = Date(timeIntervalSince1970: 1_805_000_000)
        let formatted = MemoryExpiry.dateString(from: date)
        #expect(formatted.count == 10)
        #expect(MemoryExpiry.formatDisplay(date).contains("20"))
        let roundTrip = MemoryExpiry.utcDate(year: 2027, month: 3, day: 20)
        #expect(MemoryExpiry.dateString(from: roundTrip) == "2027-03-20")
        #expect(MemoryExpiry.formatDisplay(roundTrip) == "20 Mar 2027")
        #expect(MemoryExpiry.formatUntil(roundTrip) == "Until 20 Mar 2027")
        let record = memory(
            id: "m1",
            path: "rules",
            status: .active,
            createdAt: roundTrip
        )
        let expiring = MemoryItem(
            id: "m2",
            scope: .bot(DemoSeed.botID),
            path: "notes",
            title: "Expiring",
            body: "Body",
            expiresAt: date,
            createdAt: roundTrip,
            updatedAt: roundTrip
        )
        #expect(record.group == .rules)
        #expect(record.isShared == false)
        #expect(expiring.formattedExpiresAt == MemoryExpiry.formatDisplay(date))
        #expect(expiring.formattedUntil == MemoryExpiry.formatUntil(date))
        #expect(MemoryArchiveReason.superseded.isHiddenInArchive)
        #expect(MemoryArchiveReason.duplicate.isHiddenInArchive)
        #expect(!MemoryArchiveReason.manual.isHiddenInArchive)
        #expect(MemoryOrigin.auto.displayLabel == "Taps, by itself")
    }

    @Test func draftValidationTitlePathAndExpiry() async throws {
        let now = TestSupport.defaultNow
        var draft = MemoryDraft()
        #expect(!draft.isEditing)
        #expect(!draft.hasChanges)
        #expect(draft.validationProblem(now: now) == .emptyBody)
        draft.body = "   "
        #expect(draft.validationProblem(now: now) == .emptyBody)
        draft.body = String(repeating: "x", count: 4001)
        #expect(draft.validationProblem(now: now) == .bodyTooLong)
        draft.body = "Plan a balcony garden with herbs and two tomato plants for spring"
        draft.title = String(repeating: "t", count: 201)
        #expect(draft.validationProblem(now: now) == .titleTooLong)
        draft.title = "  "
        #expect(draft.resolvedTitle == "Plan a balcony garden with herbs")
        draft.group = .workstreams
        #expect(draft.resolvedPath == "workstreams/plan-a-balcony-garden-with-herbs")
        draft.title = "  Léa's Café!  "
        draft.group = .world
        draft.hasEndDate = true
        draft.endDate = MemoryExpiry.utcDate(year: 2027, month: 3, day: 20)
        #expect(draft.validationProblem(now: now) == nil)
        let created = draft.makeCreate(scope: .bot(DemoSeed.botID), now: now)
        #expect(created?.title == "Léa's Café!")
        #expect(created?.path == "world/lea-s-cafe")
        #expect(created?.body == "Plan a balcony garden with herbs and two tomato plants for spring")
        #expect(created?.expiresAt == MemoryExpiry.utcDate(year: 2027, month: 3, day: 20))
        draft.endDate = MemoryExpiry.utcDate(year: 2020, month: 1, day: 1)
        #expect(draft.validationProblem(now: now) == .endDateInPast)

        var edit = MemoryDraft(editing: recordFixture())
        #expect(edit.isEditing)
        #expect(!edit.hasChanges)
        #expect(edit.validationProblem(now: now) == .unchanged)
        #expect(edit.makeCreate(scope: .bot(DemoSeed.botID), now: now) == nil)
        edit.body = "Changed body"
        #expect(edit.hasChanges)
        #expect(edit.validationProblem(now: now) == nil)
        #expect(edit.makesEditChange(current: recordFixture()))
        edit.title = edit.original?.title ?? ""
        edit.body = edit.original?.body ?? ""
        edit.hasEndDate = true
        edit.endDate = MemoryExpiry.utcDate(year: 2028, month: 1, day: 1)
        #expect(edit.makesEditChange(current: recordFixture()))
        #expect(edit.expiryValue() == MemoryExpiry.utcDate(year: 2028, month: 1, day: 1))

        let seed = DemoSeed.make(scenario: .standard, now: now, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        let nowBox = TestNowBox(now)
        let store = DemoMemoryStore(
            service: service,
            botId: seed.bot.id,
            searchDebounce: .zero,
            pause: { _ in },
            sleep: { try await clock.sleep(for: $0) },
            now: { nowBox.value }
        )
        await store.load()
        #expect(store.hasLoaded)
        #expect(store.toCheck.map(\.id) == [DemoSeed.retentionMemoryID])
        store.beginNewMemory()
        store.activeForm?.title = String(repeating: "a", count: 201)
        store.activeForm?.body = "Some body"
        let tooLongTitle = await store.saveForm()
        #expect(tooLongTitle == nil)
        #expect(store.formProblem == "Keep the title to 200 characters or fewer.")
        #expect(store.activeForm != nil)
        store.activeForm?.title = "Coffee order"
        store.activeForm?.body = "Flat white with oat milk."
        let createdMemory = await store.saveForm()
        let saved = try #require(createdMemory)
        #expect(saved.title == "Coffee order")
        #expect(saved.path == "profile")
        #expect(saved.confidence == .confirmed)
        #expect(saved.provenance.origin == .user)
        let hasSavedConfirmed: Bool = store.confirmed.contains {
            (item: MemoryItem) -> Bool in
            item.id == saved.id
        }
        #expect(hasSavedConfirmed)
        #expect(store.activeForm == nil)
        store.beginNewMemory()
        store.activeForm?.title = "Coffee order"
        store.activeForm?.body = "Flat white with oat milk."
        let duplicate = await store.saveForm()
        #expect(duplicate == nil)
        #expect(store.formProblem == "You already have this memory.")
        #expect(store.activeForm?.title == "Coffee order")
        store.discardForm()
        store.beginEdit(saved)
        store.activeForm?.body = "Filter coffee now."
        store.activeForm?.group = .notes
        let edited = await store.saveForm()
        let editedItem = try #require(edited)
        #expect(editedItem.body == "Filter coffee now.")
        #expect(editedItem.path == "notes")
        #expect(editedItem.group == .notes)
        #expect(store.memory(id: saved.id)?.body == "Filter coffee now.")

        store.beginEdit(editedItem)
        store.activeForm?.body = "Stale edit."
        let remaining = seed.memories.filter { $0.id != editedItem.id }
        await service.replaceMemories(remaining)
        let staleSave = await store.saveForm()
        #expect(staleSave == nil)
        #expect(store.activeForm == nil)
        #expect(store.inlineProblem == MemoryCopy.staleMessage)
        #expect(store.memory(id: editedItem.id) == nil)
    }

    private func recordFixture() -> MemoryItem {
        MemoryItem(
            id: "m1",
            scope: .bot(DemoSeed.botID),
            path: "world/hazelnut",
            title: "Hazelnut allergy",
            body: "Allergic to hazelnuts.",
            status: .active,
            confidence: .inferred,
            provenance: DemoMemoryProvenance(origin: .auto),
            expiresAt: nil,
            createdAt: TestSupport.defaultNow,
            updatedAt: TestSupport.defaultNow
        )
    }

    @Test func learnedAndKeptUndoWithAccessibilityPause() async throws {
        let seed = DemoSeed.make(scenario: .standard, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        let nowBox = TestNowBox(seed.now)
        let store = DemoMemoryStore(
            service: service,
            botId: seed.bot.id,
            searchDebounce: .zero,
            pause: { _ in },
            sleep: { try await clock.sleep(for: $0) },
            now: { nowBox.value }
        )
        await store.load()
        let archivedLearned = await store.archive(id: DemoSeed.retentionMemoryID)
        #expect(archivedLearned)
        #expect(store.undoBanner?.id == DemoSeed.retentionMemoryID)
        #expect(store.undoBanner?.actionLabel == "Restore as kept")
        #expect(store.undoBanner?.wasInferred == true)
        #expect(store.toCheck.isEmpty)
        let hasArchivedLearned: Bool = store.archived.contains {
            (item: MemoryItem) -> Bool in
            item.id == DemoSeed.retentionMemoryID
        }
        #expect(hasArchivedLearned)

        store.setUndoFocused(true)
        nowBox.value = seed.now.addingTimeInterval(11)
        await clock.advance(to: seed.now.addingTimeInterval(11))
        for _ in 0..<20 {
            await Task.yield()
        }
        #expect(store.undoBanner?.id == DemoSeed.retentionMemoryID)
        store.setUndoFocused(false)
        await TestSupport.waitUntil {
            await clock.pendingWaiterCount() == 1
        }
        await clock.advance(to: seed.now.addingTimeInterval(22))
        nowBox.value = seed.now.addingTimeInterval(22)
        await TestSupport.waitUntil {
            store.undoBanner == nil
        }
        #expect(store.undoBanner == nil)
        let hasArchivedAfterTimeout: Bool = store.archived.contains {
            (item: MemoryItem) -> Bool in
            item.id == DemoSeed.retentionMemoryID
        }
        #expect(hasArchivedAfterTimeout)

        let restored = await store.restore(id: DemoSeed.retentionMemoryID)
        #expect(restored)
        let hasRestoredConfirmed: Bool = store.confirmed.contains {
            (item: MemoryItem) -> Bool in
            item.id == DemoSeed.retentionMemoryID && item.confidence == .confirmed
        }
        #expect(hasRestoredConfirmed)
        let hasRestoredArchived: Bool = store.archived.contains {
            (item: MemoryItem) -> Bool in
            item.id == DemoSeed.retentionMemoryID
        }
        #expect(!hasRestoredArchived)

        let archivedKept = await store.archive(id: "mem-project")
        #expect(archivedKept)
        #expect(store.undoBanner?.actionLabel == "Undo")
        #expect(store.undoBanner?.wasInferred == false)
        let undone = await store.undoArchive()
        #expect(undone)
        #expect(store.undoBanner == nil)
        let hasProjectConfirmed: Bool = store.confirmed.contains {
            (item: MemoryItem) -> Bool in
            item.id == "mem-project"
        }
        #expect(hasProjectConfirmed)
        let restoredServerItem = try? await service.memoryGet(id: "mem-project")
        #expect(restoredServerItem?.status == .active)
    }

    @Test func doubleArchiveKeepsNewNonce() async throws {
        let seed = DemoSeed.make(scenario: .standard, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        let nowBox = TestNowBox(seed.now)
        let store = DemoMemoryStore(
            service: service,
            botId: seed.bot.id,
            searchDebounce: .zero,
            pause: { _ in },
            sleep: { try await clock.sleep(for: $0) },
            undoDuration: 10,
            now: { nowBox.value }
        )
        await store.load()
        let archivedFirst = await store.archive(id: DemoSeed.retentionMemoryID)
        #expect(archivedFirst)
        guard let firstBanner = store.undoBanner else {
            Issue.record("Missing first banner")
            return
        }
        await TestSupport.waitUntil {
            await clock.pendingWaiterCount() >= 1
        }
        nowBox.value = seed.now.addingTimeInterval(5)
        await clock.advance(to: seed.now.addingTimeInterval(5))
        let archivedSecond = await store.archive(id: "mem-project")
        #expect(archivedSecond)
        guard let secondBanner = store.undoBanner else {
            Issue.record("Missing second banner")
            return
        }
        #expect(secondBanner.nonce != firstBanner.nonce)
        #expect(secondBanner.id == "mem-project")
        await TestSupport.waitUntil {
            await clock.pendingWaiterCount() >= 1
        }
        await clock.advance(to: seed.now.addingTimeInterval(11))
        nowBox.value = seed.now.addingTimeInterval(11)
        for _ in 0..<30 {
            await Task.yield()
        }
        #expect(store.undoBanner?.nonce == secondBanner.nonce)
        #expect(store.undoBanner?.id == "mem-project")
        await clock.advance(to: seed.now.addingTimeInterval(16))
        nowBox.value = seed.now.addingTimeInterval(16)
        await TestSupport.waitUntil {
            store.undoBanner == nil
        }
        #expect(store.undoBanner == nil)
    }

    @Test func lockedSearchIsolationAndOldServer() async throws {
        let lockedOptions = DemoOptions(appearance: .system, scenario: .memoryLocked)
        let lockedClock = DemoClock(mode: .manual(startingAt: TestSupport.defaultNow))
        let lockedRuntime = DemoRuntime(
            options: lockedOptions,
            clock: lockedClock,
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        await lockedRuntime.start()
        await lockedRuntime.memoryStore.load()
        #expect(lockedRuntime.memoryStore.loadProblem == .locked)
        #expect(lockedRuntime.memoryStore.needsSampleAccess)
        #expect(lockedRuntime.memoryStore.toCheck.isEmpty)
        #expect(lockedRuntime.memoryStore.confirmed.isEmpty)
        #expect(lockedRuntime.memoryStore.archived.isEmpty)
        #expect(lockedRuntime.memoryStore.settings == nil)
        #expect(lockedRuntime.memoryStore.memory(id: DemoSeed.retentionMemoryID) == nil)
        #expect(lockedRuntime.memoryStore.filteredGroups.isEmpty)
        lockedRuntime.memoryStore.updateSearchQuery("daily")
        for _ in 0..<20 {
            await Task.yield()
        }
        #expect(lockedRuntime.memoryStore.remoteSearchResults.isEmpty)
        #expect(!lockedRuntime.memoryStore.isSearchingRemote)
        #expect(lockedRuntime.memoryStore.filteredToCheck.isEmpty)
        let lockedSearch = try await lockedRuntime.service.search(
            query: "daily",
            types: [.memory],
            limit: 20,
            adminToken: nil
        )
        #expect(lockedSearch.results.isEmpty)
        await lockedRuntime.memoryStore.useSampleAccess()
        #expect(lockedRuntime.memoryStore.loadProblem == nil)
        #expect(lockedRuntime.memoryStore.hasLoaded)
        let hasLockedCheckMemory: Bool = lockedRuntime.memoryStore.toCheck.contains {
            (item: MemoryItem) -> Bool in
            item.id == DemoSeed.retentionMemoryID
        }
        #expect(hasLockedCheckMemory)
        #expect(lockedRuntime.memoryStore.memory(id: DemoSeed.retentionMemoryID)?.provenance.sourceQuote != nil)
        let unlockedSearch = try await lockedRuntime.service.search(
            query: "daily",
            types: [.memory],
            limit: 20,
            adminToken: nil
        )
        let hasUnlockedSearchMemory: Bool = unlockedSearch.results.contains {
            (result: SearchResult) -> Bool in
            result.memoryId == DemoSeed.retentionMemoryID
        }
        #expect(hasUnlockedSearchMemory)

        let seed = DemoSeed.make(scenario: .standard, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        let store = DemoMemoryStore(
            service: service,
            botId: seed.bot.id,
            searchDebounce: .zero,
            pause: { _ in },
            sleep: { try await clock.sleep(for: $0) }
        )
        await store.load()
        #expect(store.hasLoaded)
        await service.setMemoryAvailability(.serverNeedsUpdate)
        await store.load()
        #expect(store.loadProblem == .serverNeedsUpdate)
        #expect(!store.hasLoaded)
        #expect(store.toCheck.isEmpty)
        #expect(store.confirmed.isEmpty)
        await store.loadArchive()
        #expect(store.archived.isEmpty)
        await store.useSampleAccess()
        #expect(store.loadProblem == .serverNeedsUpdate)
    }

    @Test func archiveFilteringSearchPastCapAndSourceReturn() async throws {
        let seed = DemoSeed.make(scenario: .standard, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        let base = seed.now
        let archivedItems = [
            memory(id: "a1", status: .archived, createdAt: base, archivedAt: base, archiveReason: .manual),
            memory(id: "a2", status: .archived, createdAt: base, archivedAt: base.addingTimeInterval(300), archiveReason: .expired),
            memory(id: "a3", status: .archived, createdAt: base, archivedAt: base.addingTimeInterval(200), archiveReason: .duplicate),
            memory(id: "a4", status: .archived, createdAt: base, archivedAt: base.addingTimeInterval(250), archiveReason: .superseded),
            memory(id: "a5", status: .archived, createdAt: base, archivedAt: base.addingTimeInterval(150), archiveReason: .obsolete),
            memory(id: "a6", status: .archived, createdAt: base, archivedAt: base.addingTimeInterval(100), archiveReason: .manual),
        ]
        await service.replaceMemories(archivedItems)
        let archiveStore = DemoMemoryStore(
            service: service,
            botId: seed.bot.id,
            searchDebounce: .zero,
            pause: { _ in },
            sleep: { try await clock.sleep(for: $0) }
        )
        await archiveStore.loadArchive()
        #expect(archiveStore.hasLoadedArchive)
        #expect(archiveStore.archived.map(\.id) == ["a2", "a5", "a6", "a1"])
        let hasHiddenArchived: Bool = archiveStore.archived.contains {
            (item: MemoryItem) -> Bool in
            item.id == "a3" || item.id == "a4"
        }
        #expect(!hasHiddenArchived)

        let longSeed = DemoSeed.make(scenario: .longText, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        #expect(longSeed.memories.count == 205)
        let longClock = DemoClock(mode: .manual(startingAt: longSeed.now))
        let longService = DemoService(seed: longSeed, clock: longClock, generation: 1)
        let longStore = DemoMemoryStore(
            service: longService,
            botId: longSeed.bot.id,
            searchDebounce: .zero,
            pause: { _ in },
            sleep: { try await longClock.sleep(for: $0) }
        )
        await longStore.load()
        #expect(longStore.confirmed.count == 200)
        #expect(longStore.showsLimitNotice)
        #expect(longStore.memory(id: "m-note-000") == nil)
        longStore.updateSearchQuery("lantern")
        await TestSupport.waitUntil {
            !longStore.isSearchingRemote && longStore.filteredGroups.flatMap(\.items).contains(where: { $0.id == "m-note-000" })
        }
        let hasOlderNote: Bool = longStore.filteredGroups.flatMap(\.items).contains {
            (item: MemoryItem) -> Bool in
            item.id == "m-note-000"
        }
        #expect(hasOlderNote)
        #expect(longStore.hasNoSearchResults == false)
        longStore.updateSearchQuery("")
        #expect(longStore.remoteSearchResults.isEmpty)
        #expect(longStore.confirmed.count == 200)

        let runtime = DemoRuntime(
            options: DemoOptions(appearance: .system, scenario: .standard),
            clock: DemoClock(mode: .manual(startingAt: TestSupport.defaultNow)),
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        await runtime.start()
        await runtime.memoryStore.load()
        guard let source = runtime.memoryStore.toCheck.first(where: { $0.id == DemoSeed.retentionMemoryID }) else {
            Issue.record("Missing source memory")
            return
        }
        runtime.router.presentSheet(.memory)
        runtime.router.pushSheet(.memoryDetail(id: source.id))
        let token = runtime.router.openMemorySource(
            memoryId: source.id,
            query: "copies",
            memoryAnchor: "header",
            mainChatId: DemoSeed.mainChatID,
            chatId: source.provenance.sourceChatId ?? DemoSeed.mainChatID,
            messageId: source.provenance.sourceMessageId ?? "",
            anchor: "quote"
        )
        #expect(token.query == "copies")
        #expect(runtime.router.pendingMessageJump?.messageId == DemoSeed.sourceMessageID)
        #expect(runtime.router.sheetStack.isEmpty)
        let returned = runtime.router.backToMemory()
        #expect(returned?.memoryId == source.id)
        #expect(returned?.query == "copies")
        #expect(returned?.sheetStack == [.memory, .memoryDetail(id: source.id)])
    }

    @Test func settingsToggleAndModelSelection() async throws {
        let seed = DemoSeed.make(scenario: .standard, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        let store = DemoMemoryStore(
            service: service,
            botId: seed.bot.id,
            searchDebounce: .zero,
            pause: { _ in },
            sleep: { try await clock.sleep(for: $0) }
        )
        await store.load()
        #expect(store.isLearningOn)
        await store.setLearningEnabled(false)
        #expect(!store.isLearningOn)
        #expect(store.settings?.learningPaused == true)
        await store.setLearningEnabled(true)
        #expect(store.isLearningOn)
        #expect(store.settings?.learningPaused == false)
        await store.setAllowSensitive(true)
        #expect(store.allowSensitive)
        await store.setLearningModel(provider: "local", model: "standard-plus")
        #expect(store.settings?.memoryProvider == "local")
        #expect(store.settings?.memoryModel == "standard-plus")
        #expect(store.settingsProblem == nil)
        let exported = await store.exportFile()
        let file = try #require(exported)
        #expect(file.filename == "taps-memories.json")
        #expect(file.contentTypeIdentifier == "public.json")
        let exportedText: String? = String(data: file.data, encoding: .utf8)
        #expect(exportedText?.contains("Keep daily copies for 14 days.") == true)
    }
}
