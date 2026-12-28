import Foundation
import Testing
import TapsCore

@Suite("Library: pages, search and memory sources")
@MainActor
struct LibraryTests {
    private func makeService(
        scenario: DemoScenario = .standard
    ) -> (DemoService, DemoClock, DemoSeed) {
        let seed = DemoSeed.make(scenario: scenario, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        return (service, clock, seed)
    }

    @Test func createEditAndConflictBothResolutions() async throws {
        let (service, clock, seed) = makeService()
        let library = PagesModel(botId: seed.bot.id, service: service)
        await library.load()
        let created = await library.create(
            title: "Garden notes",
            content: "Line one\nLine two"
        )
        let createdRecord = try #require(created)
        #expect(createdRecord.item.version == 1)
        #expect(createdRecord.item.contentType == .markdown)
        let hasCreatedPage: Bool = library.items.contains { (item: PageListItem) -> Bool in
            item.id == createdRecord.id
        }
        #expect(hasCreatedPage)
        await library.loadDetail(id: createdRecord.id)
        let editor = PageEditor(pageLibrary: library)
        let record = try #require(library.detail)
        editor.begin(record)
        editor.title = "Garden notes updated"
        editor.content = "Line one\nLine two changed"
        let saved = await editor.save()
        #expect(saved)
        let updated = try await service.getPage(id: createdRecord.id)
        #expect(updated.item.version == 2)
        #expect(updated.item.title == "Garden notes updated")
        #expect(updated.content == "Line one\nLine two changed")
        let revisions = try await service.listPageRevisions(pageId: createdRecord.id, limit: nil, before: nil)
        #expect(revisions.map(\.version) == [2, 1])
        let first = try await service.getPageRevision(pageId: createdRecord.id, version: 1)
        #expect(first.content == "Line one\nLine two")
        #expect(first.item.author == .user)

        let (conflictService, conflictClock, conflictSeed) = makeService(scenario: .conflict)
        _ = conflictClock
        let conflictLibrary = PagesModel(botId: conflictSeed.bot.id, service: conflictService)
        await conflictLibrary.load()
        await conflictLibrary.loadDetail(id: DemoSeed.handoverPageID)
        let original = try #require(conflictLibrary.detail)
        #expect(original.item.version == 3)
        let keepEditor = PageEditor(pageLibrary: conflictLibrary)
        keepEditor.begin(original)
        keepEditor.content = "# Backup handover\n\nMy own line."
        let firstSave = await keepEditor.save()
        #expect(!firstSave)
        let conflict = try #require(keepEditor.conflict)
        #expect(conflict.latest.item.version == 4)
        #expect(conflict.latest.content.contains("Edited elsewhere before this save."))
        let latest = try await conflictService.getPage(id: DemoSeed.handoverPageID)
        #expect(latest.item.version == 4)
        let kept = await keepEditor.keepMine()
        #expect(kept)
        let afterKeep = try await conflictService.getPage(id: DemoSeed.handoverPageID)
        #expect(afterKeep.item.version == 5)
        #expect(afterKeep.content == "# Backup handover\n\nMy own line.")
        let keptRevisions = try await conflictService.listPageRevisions(
            pageId: DemoSeed.handoverPageID,
            limit: nil,
            before: nil
        )
        #expect(keptRevisions.map(\.version) == [5, 4, 3, 2, 1])

        let (theirsService, _, theirsSeed) = makeService(scenario: .conflict)
        let theirsLibrary = PagesModel(botId: theirsSeed.bot.id, service: theirsService)
        await theirsLibrary.load()
        await theirsLibrary.loadDetail(id: DemoSeed.handoverPageID)
        let theirsOriginal = try #require(theirsLibrary.detail)
        let theirsEditor = PageEditor(pageLibrary: theirsLibrary)
        theirsEditor.begin(theirsOriginal)
        theirsEditor.content = "# Backup handover\n\nMy line before theirs."
        let theirsFirstSave = await theirsEditor.save()
        #expect(!theirsFirstSave)
        #expect(theirsEditor.conflict?.latest.item.version == 4)
        let usedTheirs = await theirsEditor.useTheirs()
        #expect(usedTheirs)
        let finalRecord = try await theirsService.getPage(id: DemoSeed.handoverPageID)
        #expect(finalRecord.item.version == 6)
        #expect(finalRecord.content.contains("Edited elsewhere before this save."))
        let allRevisions = try await theirsService.listPageRevisions(
            pageId: DemoSeed.handoverPageID,
            limit: nil,
            before: nil
        )
        #expect(allRevisions.map(\.version) == [6, 5, 4, 3, 2, 1])
        let mineRevision = try await theirsService.getPageRevision(
            pageId: DemoSeed.handoverPageID,
            version: 5
        )
        #expect(mineRevision.content == "# Backup handover\n\nMy line before theirs.")
        let theirsRevision = try await theirsService.getPageRevision(
            pageId: DemoSeed.handoverPageID,
            version: 6
        )
        #expect(theirsRevision.content.contains("Edited elsewhere before this save."))
    }

    @Test func appendOnlyRestoreCreatesNewVersion() async throws {
        let (service, _, seed) = makeService()
        let library = PagesModel(botId: seed.bot.id, service: service)
        await library.load()
        await library.loadDetail(id: "p-storage")
        let current = try #require(library.detail)
        #expect(current.item.version == 1)
        let revisions = try await service.listPageRevisions(pageId: "p-storage", limit: nil, before: nil)
        #expect(revisions.map(\.version) == [1])
        let first = try await service.getPageRevision(pageId: "p-storage", version: 1)
        let editor = PageEditor(pageLibrary: library)
        let restored = await editor.restore(first, current: current)
        #expect(restored)
        let afterRestore = try await service.getPage(id: "p-storage")
        #expect(afterRestore.item.version == 2)
        #expect(afterRestore.content == first.content)
        let history = try await service.listPageRevisions(pageId: "p-storage", limit: nil, before: nil)
        #expect(history.map(\.version) == [2, 1])
        #expect(editor.restored?.restoredVersion == 1)
        #expect(editor.restored?.newVersion == 2)
        await editor.undoRestore()
        let afterUndo = try await service.getPage(id: "p-storage")
        #expect(afterUndo.item.version == 3)
        let historyAfterUndo = try await service.listPageRevisions(
            pageId: "p-storage",
            limit: nil,
            before: nil
        )
        #expect(historyAfterUndo.map(\.version) == [3, 2, 1])
    }

    @Test func irreversiblePageDeletionRemovesHistory() async throws {
        let (service, _, seed) = makeService()
        let library = PagesModel(botId: seed.bot.id, service: service)
        await library.load()
        let before = try await service.listPageRevisions(pageId: "p-handover", limit: nil, before: nil)
        #expect(before.count == 3)
        let deleted = await library.delete(id: "p-handover")
        #expect(deleted)
        let hasHandover: Bool = library.items.contains { (item: PageListItem) -> Bool in
            item.id == "p-handover"
        }
        #expect(!hasHandover)
        do {
            _ = try await service.getPage(id: "p-handover")
            Issue.record("Deleted page should be missing")
        } catch let error as TapsClientError {
            #expect(error == .server(status: 404, code: "not_found", message: "That page no longer exists."))
        }
        do {
            _ = try await service.listPageRevisions(pageId: "p-handover", limit: nil, before: nil)
            Issue.record("Deleted history should be missing")
        } catch is TapsClientError {
        }
        do {
            _ = try await service.getPageRevision(pageId: "p-handover", version: 1)
            Issue.record("Deleted revision should be missing")
        } catch is TapsClientError {
        }
        do {
            try await service.deletePage(id: "p-handover")
            Issue.record("Second delete should fail")
        } catch is TapsClientError {
        }
        let remaining = try await service.listPages(botId: seed.bot.id, chatId: nil, query: nil, limit: nil)
        let remainingHasHandover: Bool = remaining.contains { (item: PageListItem) -> Bool in
            item.id == "p-handover"
        }
        #expect(!remainingHasHandover)
    }

    @Test func sourceJumpAfterOlderFetchAndReturn() async throws {
        let options = DemoOptions(appearance: .system, scenario: .standard)
        let clock = DemoClock(mode: .manual(startingAt: TestSupport.defaultNow))
        let runtime = DemoRuntime(
            options: options,
            clock: clock,
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        await runtime.start()
        #expect(runtime.session.mainChat.transcript.messages.count == 50)
        let hasSourceBeforeOlder: Bool = runtime.session.mainChat.transcript.messages.contains {
            (message: Message) -> Bool in
            message.id == DemoSeed.sourceMessageID
        }
        #expect(!hasSourceBeforeOlder)
        await runtime.session.mainChat.loadOlder()
        let all = runtime.session.mainChat.transcript.messages
        let sourceMessage: Message? = all.first { (message: Message) -> Bool in
            message.id == DemoSeed.sourceMessageID
        }
        let source = try #require(sourceMessage)
        #expect(source.text == "Keep daily copies for 14 days.")
        #expect(all.count > 55)
        #expect(runtime.session.mainChat.transcript.nextBefore == nil)
        await runtime.memoryStore.load()
        guard let memory = runtime.memoryStore.toCheck.first(where: { $0.id == DemoSeed.retentionMemoryID }) else {
            Issue.record("Missing inferred memory")
            return
        }
        #expect(memory.provenance.sourceChatId == DemoSeed.mainChatID)
        #expect(memory.provenance.sourceMessageId == DemoSeed.sourceMessageID)
        #expect(memory.provenance.sourceQuote == "Keep daily copies for 14 days.")
        runtime.router.presentSheet(.memory)
        runtime.router.pushSheet(.memoryDetail(id: memory.id))
        let token = runtime.router.openMemorySource(
            memoryId: memory.id,
            query: "daily",
            memoryAnchor: "memory-row",
            mainChatId: DemoSeed.mainChatID,
            chatId: memory.provenance.sourceChatId ?? DemoSeed.mainChatID,
            messageId: memory.provenance.sourceMessageId ?? "",
            anchor: "source-line"
        )
        #expect(runtime.router.pendingMessageJump?.messageId == DemoSeed.sourceMessageID)
        #expect(!runtime.router.hasSheet)
        #expect(runtime.router.canReturnToMemory)
        let sourceStillThere = runtime.session.mainChat.transcript.messages.contains(where: {
            $0.id == token.memoryId || $0.id == DemoSeed.sourceMessageID
        })
        #expect(sourceStillThere)
        let back = runtime.router.backToMemory()
        #expect(back?.memoryId == memory.id)
        #expect(back?.query == "daily")
        #expect(back?.anchor == "source-line")
        #expect(back?.memoryAnchor == "memory-row")
        #expect(runtime.router.sheetStack == [.memory, .memoryDetail(id: memory.id)])
        #expect(runtime.router.canReturnToMemory == false)
    }

    @Test func searchOrderTypesAndMissingItems() async throws {
        let (service, _, seed) = makeService()
        let response = try await service.search(
            query: "STORAGE",
            types: nil,
            limit: nil,
            adminToken: nil
        )
        #expect(!response.results.isEmpty)
        let ranks: [Int] = response.results.map { result in
            switch result.type {
            case .chat: return 0
            case .message: return 1
            case .task: return 2
            case .page: return 3
            case .memory: return 4
            }
        }
        #expect(ranks == ranks.sorted())
        let hasStorageChat: Bool = response.results.contains { (result: SearchResult) -> Bool in
            result.type == .chat && result.chatId == DemoSeed.storageChatID
        }
        #expect(hasStorageChat)
        let hasTaskResult: Bool = response.results.contains { (result: SearchResult) -> Bool in
            result.type == .task && result.taskId != nil
        }
        #expect(hasTaskResult)
        let hasStoragePage: Bool = response.results.contains { (result: SearchResult) -> Bool in
            result.type == .page && result.pageId == "p-storage"
        }
        #expect(hasStoragePage)
        let hasProjectMemory: Bool = response.results.contains { (result: SearchResult) -> Bool in
            result.type == .memory && result.memoryId == "mem-project"
        }
        #expect(hasProjectMemory)
        let pagesOnly = try await service.search(
            query: "storage",
            types: [.page],
            limit: nil,
            adminToken: nil
        )
        #expect(!pagesOnly.results.isEmpty)
        let pagesOnlyHasPages: Bool = pagesOnly.results.allSatisfy {
            (result: SearchResult) -> Bool in
            result.type == .page
        }
        #expect(pagesOnlyHasPages)
        let limited = try await service.search(
            query: "storage",
            types: nil,
            limit: 2,
            adminToken: nil
        )
        #expect(limited.results.count == 2)
        let emptyQuery = try await service.search(
            query: "   ",
            types: nil,
            limit: nil,
            adminToken: nil
        )
        #expect(emptyQuery.results.isEmpty)
        let missing = try await service.search(
            query: "zzz-nothing",
            types: nil,
            limit: nil,
            adminToken: nil
        )
        #expect(missing.results.isEmpty)
        do {
            _ = try await service.getPage(id: "p-gone")
            Issue.record("Missing page should fail")
        } catch let error as TapsClientError {
            #expect(error == .server(status: 404, code: "not_found", message: "That page no longer exists."))
        }
        do {
            _ = try await service.getTask(id: "t-gone")
            Issue.record("Missing task should fail")
        } catch is TapsClientError {
        }
        do {
            _ = try await service.getRoutine(id: "r-gone")
            Issue.record("Missing routine should fail")
        } catch is TapsClientError {
        }
        do {
            _ = try await service.messages(chatId: "c-gone", limit: 50, before: nil)
            Issue.record("Missing chat should fail")
        } catch is TapsClientError {
        }
        try await service.deletePage(id: "p-storage")
        let afterDelete = try await service.search(
            query: "storage",
            types: [.page],
            limit: nil,
            adminToken: nil
        )
        let hasDeletedStoragePage: Bool = afterDelete.results.contains {
            (result: SearchResult) -> Bool in
            result.pageId == "p-storage"
        }
        #expect(!hasDeletedStoragePage)
        _ = seed
    }

    @Test func canceledStaleQueriesDoNotWin() async throws {
        let (service, clock, _) = makeService()
        let pause: @Sendable (Duration) async throws -> Void = { duration in
            try await clock.sleep(for: duration)
        }
        let search = SearchModel(
            service: service,
            adminToken: { nil },
            debounce: .milliseconds(250),
            pause: pause
        )
        search.updateQuery("storage")
        await TestSupport.waitUntil {
            await clock.pendingWaiterCount() >= 1
        }
        search.updateQuery("photo")
        for _ in 0..<5 {
            await Task.yield()
        }
        for _ in 0..<3 {
            await clock.advance(by: 0.3)
            for _ in 0..<50 {
                await Task.yield()
            }
            if case .loaded = search.phase {
                break
            }
        }
        await TestSupport.waitUntil {
            if case .loaded = search.phase {
                return true
            }
            return false
        }
        #expect(search.query == "photo")
        if case .loaded(let results) = search.phase {
            #expect(!results.isEmpty)
            let hasStaleStorageChat: Bool = results.contains {
                (result: SearchResult) -> Bool in
                result.type == .chat && result.title == "Storage renewal"
            }
            #expect(!hasStaleStorageChat)
            let hasPhotoResult: Bool = results.contains { (result: SearchResult) -> Bool in
                result.snippet.contains("photo")
                    || result.title.contains("photo")
                    || result.snippet.lowercased().contains("photo")
            }
            #expect(hasPhotoResult)
        } else {
            Issue.record("Expected loaded photo results")
        }
        search.updateQuery("storage")
        search.clear()
        await clock.advance(by: 0.3)
        #expect(search.query.isEmpty)
        #expect(search.phase == .idle)
    }

    @Test func italicWrapsAndUnwrapsWithoutTouchingBold() {
        let wrapped = PageFormatting.italic(
            text: "one two",
            selection: NSRange(location: 4, length: 3)
        )
        #expect(wrapped.text == "one *two*")
        #expect(wrapped.selection == NSRange(location: 5, length: 3))
        let unwrapped = PageFormatting.italic(
            text: "one *two*",
            selection: NSRange(location: 4, length: 5)
        )
        #expect(unwrapped.text == "one two")
        let bold = PageFormatting.italic(
            text: "**two**",
            selection: NSRange(location: 0, length: 7)
        )
        #expect(bold.text == "***two***")
        let empty = PageFormatting.italic(
            text: "ab",
            selection: NSRange(location: 1, length: 0)
        )
        #expect(empty.text == "a**b")
        #expect(empty.selection == NSRange(location: 2, length: 0))
    }

    @Test func pageListSectionsGroupAndFormat() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 12)) ?? Date()
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now) ?? now
        let earlier = calendar.date(byAdding: .day, value: -30, to: now) ?? now
        let locale = Locale(identifier: "en_US_POSIX")

        func page(_ id: String, _ date: Date) -> PageListItem {
            PageListItem(
                id: id,
                botId: "bot",
                chatId: nil,
                title: id,
                summary: "Summary",
                contentType: .markdown,
                version: 1,
                createdAt: date,
                updatedAt: date
            )
        }

        let today = page("today", now)
        let week = page("week", yesterday)
        let old = page("old", earlier)
        #expect(PageListSections.group(for: now, now: now, calendar: calendar) == .today)
        #expect(PageListSections.group(for: yesterday, now: now, calendar: calendar) == .thisWeek)
        #expect(PageListSections.group(for: earlier, now: now, calendar: calendar) == .earlier)
        let groups = PageListSections.groups(
            [old, today, week],
            now: now,
            calendar: calendar
        )
        #expect(groups.map(\.group) == [.today, .thisWeek, .earlier])
        #expect(groups.map(\.group.title) == ["Today", "This week", "Earlier"])
        #expect(groups[0].pages.map(\.id) == ["today"])
        #expect(groups[1].pages.map(\.id) == ["week"])
        #expect(groups[2].pages.map(\.id) == ["old"])
        let editedTodayText: String = PageListSections.editedText(
            for: now,
            now: now,
            calendar: calendar,
            locale: locale
        )
        #expect(editedTodayText == "Edited today")
        let editedYesterdayText: String = PageListSections.editedText(
            for: yesterday,
            now: now,
            calendar: calendar,
            locale: locale
        )
        #expect(editedYesterdayText == "Edited yesterday")
        let editedEarlierText: String = PageListSections.editedText(
            for: earlier,
            now: now,
            calendar: calendar,
            locale: locale
        )
        let editedEarlierHasPrefix: Bool = editedEarlierText.hasPrefix("Edited on ")
        #expect(editedEarlierHasPrefix)
        #expect(!PageListSections.timeText(for: now, now: now, calendar: calendar, locale: locale).isEmpty)
        let yesterdayTimeText: String = PageListSections.timeText(
            for: yesterday,
            now: now,
            calendar: calendar,
            locale: locale
        )
        #expect(yesterdayTimeText == "Yesterday")
    }

    @Test func searchSectionsUseRequestedOrderAndTitles() {
        let date = TestSupport.defaultNow
        func result(_ type: SearchResultType, _ id: String) -> SearchResult {
            SearchResult(
                type: type,
                id: id,
                title: id,
                snippet: "line",
                updatedAt: date,
                chatId: type == .chat || type == .message ? "c-main" : nil,
                messageId: type == .message ? id : nil,
                pageId: type == .page ? id : nil,
                taskId: type == .task ? id : nil,
                memoryId: type == .memory ? id : nil
            )
        }
        let coreGroups = [
            SearchResultGroup(kind: .memories, items: [result(.memory, "m1")]),
            SearchResultGroup(kind: .pages, items: [result(.page, "p1")]),
            SearchResultGroup(kind: .tasks, items: [result(.task, "t1")]),
            SearchResultGroup(
                kind: .chatsAndMessages,
                items: [result(.chat, "c1"), result(.message, "m2")]
            ),
        ]
        let ordered = SearchSections.groups(from: coreGroups)
        #expect(ordered.map(\.kind) == [.chatsAndMessages, .tasks, .pages, .memories])
        #expect(ordered.map(\.title) == ["Chats", "Tasks", "Pages", "Memories"])
        #expect(ordered[0].items.map(\.id) == ["c1", "m2"])
        let withoutPages = SearchSections.groups(from: coreGroups.filter { $0.kind != .pages })
        #expect(withoutPages.map(\.kind) == [.chatsAndMessages, .tasks, .memories])

        var router = WorkspaceRouter()
        router.presentSheet(.search)
        let opened = router.openFromSheet(
            .chatMessage(place: .main, chatId: "c-main", messageId: "m-old")
        )
        #expect(opened)
        #expect(!router.hasSheet)
        router.finishSheetDismissal()
        #expect(router.selectedTab == .chat)
        #expect(router.chatPlace == .main)
        let pendingJump: PendingMessageJump? = router.pendingMessageJump
        let expectedJump = PendingMessageJump(
            chatId: "c-main",
            messageId: "m-old"
        )
        #expect(pendingJump == expectedJump)
    }
}
