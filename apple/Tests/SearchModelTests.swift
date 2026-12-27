import Foundation
import Testing
@testable import TapsCore

private func searchResult(
    _ type: SearchResultType,
    id: String,
    title: String = "Title",
    snippet: String = "Snippet",
    chatId: String? = nil,
    messageId: String? = nil,
    pageId: String? = nil,
    taskId: String? = nil,
    memoryId: String? = nil,
    updated: TimeInterval = 100
) -> SearchResult {
    SearchResult(
        type: type,
        id: id,
        title: title,
        snippet: snippet,
        updatedAt: testDate(updated),
        chatId: chatId,
        messageId: messageId,
        pageId: pageId,
        taskId: taskId,
        memoryId: memoryId
    )
}

@MainActor
struct SearchModelTests {
    @Test func debouncedTransitionsAndEmptyQueryReset() async {
        let service = FakeTapsService()
        let gate = AsyncGate()
        service.setSearchGate(gate)
        let result = searchResult(.chat, id: "c1", title: "Trip chat", chatId: "c1")
        service.setSearchResults([result], query: "trip")
        let recorder = SleepRecorder()
        let model = SearchModel(
            service: service,
            adminToken: { "admin-token" },
            debounce: .milliseconds(250),
            pause: { try await recorder.sleep($0) }
        )
        #expect(model.phase == .idle)
        #expect(model.query.isEmpty)
        #expect(model.groups.isEmpty)

        model.updateQuery("  trip  ")
        #expect(model.query == "  trip  ")
        #expect(model.phase == .idle)
        await waitUntil { service.searchCalls.count == 1 && model.phase == .loading }
        #expect(recorder.durations == [.milliseconds(250)])
        #expect(service.searchCalls == [
            SearchCall(query: "trip", types: nil, limit: 20, adminToken: "admin-token"),
        ])
        gate.open()
        await waitUntil { model.phase == .loaded([result]) }
        #expect(model.groups == [
            SearchResultGroup(kind: .chatsAndMessages, items: [result]),
        ])

        model.updateQuery("   ")
        #expect(model.query == "   ")
        #expect(model.phase == .idle)
        await Task.yield()
        #expect(service.searchCalls.count == 1)
        #expect(model.groups.isEmpty)
    }

    @Test func staleOutOfOrderResponseIsIgnored() async {
        let service = FakeTapsService()
        let oldResult = searchResult(.chat, id: "old", title: "Old", chatId: "old")
        let newResult = searchResult(.chat, id: "new", title: "New", chatId: "new")
        let oldPair = AsyncStream<Void>.makeStream()
        let newPair = AsyncStream<Void>.makeStream()
        let oldStream = oldPair.stream
        let newStream = newPair.stream
        let oldContinuation = oldPair.continuation
        let newContinuation = newPair.continuation
        service.setSearchHandler { query, _, _, _ in
            if query == "old" {
                for await _ in oldStream {
                    break
                }
                return SearchResponse(query: "old", results: [oldResult])
            }
            for await _ in newStream {
                break
            }
            return SearchResponse(query: "new", results: [newResult])
        }
        let model = SearchModel(service: service, pause: { _ in })

        model.updateQuery("old")
        await waitUntil { service.searchCalls.count == 1 && model.phase == .loading }
        model.updateQuery("new")
        await waitUntil { service.searchCalls.count == 2 && model.phase == .loading }
        newContinuation.yield(())
        await waitUntil { model.phase == .loaded([newResult]) }
        #expect(model.query == "new")

        // The superseded request finishes late and must not overwrite the newer result.
        oldContinuation.yield(())
        for _ in 0..<5 {
            await Task.yield()
        }
        #expect(model.phase == .loaded([newResult]))
        oldContinuation.finish()
        newContinuation.finish()
    }

    @Test func failureStateAndRetryRecovery() async {
        let service = FakeTapsService()
        service.setSearchError(.unreachable(.cannotConnectToHost))
        let result = searchResult(.chat, id: "c1", title: "Trip chat", chatId: "c1")
        let model = SearchModel(service: service, pause: { _ in })

        model.updateQuery("trip")
        await waitUntil {
            if case .failed = model.phase {
                return true
            }
            return false
        }
        #expect(model.phase == .failed(ConnectionProblem(.unreachable(.cannotConnectToHost))))
        #expect(service.searchCalls.count == 1)

        service.setSearchError(nil)
        service.setSearchResults([result], query: "trip")
        model.retry()
        #expect(model.phase == .loading)
        await waitUntil { model.phase == .loaded([result]) }
        #expect(service.searchCalls == [
            SearchCall(query: "trip", types: nil, limit: 20, adminToken: nil),
            SearchCall(query: "trip", types: nil, limit: 20, adminToken: nil),
        ])

        model.clear()
        #expect(model.query.isEmpty)
        #expect(model.phase == .idle)
        model.retry()
        await Task.yield()
        #expect(service.searchCalls.count == 2)
    }

    @Test func groupsResultsAndOmitsEmptyGroups() async {
        let service = FakeTapsService()
        let chat = searchResult(.chat, id: "c1", title: "Chat", chatId: "c1", updated: 10)
        let message = searchResult(.message, id: "m1", title: "Chat", chatId: "c1", messageId: "m1", updated: 20)
        let page = searchResult(.page, id: "p1", title: "Page", chatId: "c1", pageId: "p1", updated: 30)
        let task = searchResult(.task, id: "t1", title: "Task", pageId: nil, taskId: "t1", updated: 40)
        let memory = searchResult(.memory, id: "mem1", title: "Memory", memoryId: "mem1", updated: 50)
        service.setSearchResults([chat, message, page, task, memory], query: "any")
        let model = SearchModel(service: service, pause: { _ in })
        model.updateQuery("any")
        await waitUntil { model.phase == .loaded([chat, message, page, task, memory]) }

        let groups = model.groups
        #expect(groups.map(\.kind) == [.chatsAndMessages, .pages, .tasks, .memories])
        #expect(groups.map(\.title) == ["Chats & Messages", "Pages", "Tasks", "Memories"])
        #expect(groups[0].items == [chat, message])
        #expect(groups[1].items == [page])
        #expect(groups[2].items == [task])
        #expect(groups[3].items == [memory])
        #expect(groups[0].id == .chatsAndMessages)

        let secondService = FakeTapsService()
        secondService.setSearchResults([page, memory], query: "partial")
        let second = SearchModel(service: secondService, pause: { _ in })
        second.updateQuery("partial")
        await waitUntil { second.phase == .loaded([page, memory]) }
        #expect(second.groups.map(\.kind) == [.pages, .memories])
    }

    @Test func displayTitleHandlesEmptyTitles() {
        #expect(searchResult(.chat, id: "c1", title: "").displayTitle == "Untitled chat")
        #expect(searchResult(.message, id: "m1", title: "").displayTitle == "Untitled chat")
        #expect(searchResult(.page, id: "p1", title: "").displayTitle == "Untitled")
        #expect(searchResult(.task, id: "t1", title: "").displayTitle == "Untitled")
        #expect(searchResult(.memory, id: "mem1", title: "").displayTitle == "Untitled")
        #expect(searchResult(.page, id: "p1", title: "Kept").displayTitle == "Kept")
        #expect(SearchResultType.allCases.map(\.queryName) == [
            "chats", "messages", "pages", "tasks", "memories",
        ])
    }

    @Test func navigationResolutionAndDispatchForEveryResultType() {
        let mainChatId = "main"

        let mainChat = searchResult(.chat, id: "main", chatId: "main")
        #expect(SearchNavigation.resolve(result: mainChat, mainChatId: mainChatId) == .openMainChat(messageId: nil))
        let mainNavigation = NavigationModel(pause: { _ in })
        SearchNavigation.dispatch(
            result: mainChat,
            navigation: mainNavigation,
            mainChatId: mainChatId,
            onShowMemory: { _ in Issue.record("Unexpected memory action") }
        )
        #expect(mainNavigation.section == .chat)
        #expect(mainNavigation.chatPlace == .main)
        #expect(mainNavigation.targetMessageId == nil)

        let sideChat = searchResult(.chat, id: "side", chatId: "side")
        #expect(
            SearchNavigation.resolve(result: sideChat, mainChatId: mainChatId)
                == .openSideChat(chatId: "side", messageId: nil)
        )
        let sideNavigation = NavigationModel(pause: { _ in })
        SearchNavigation.dispatch(
            result: sideChat,
            navigation: sideNavigation,
            mainChatId: mainChatId,
            onShowMemory: { _ in Issue.record("Unexpected memory action") }
        )
        #expect(sideNavigation.section == .chat)
        #expect(sideNavigation.chatPlace == .side("side"))
        #expect(sideNavigation.targetMessageId == nil)

        let mainMessage = searchResult(.message, id: "m1", chatId: "main", messageId: "m1")
        #expect(
            SearchNavigation.resolve(result: mainMessage, mainChatId: mainChatId)
                == .openMainChat(messageId: "m1")
        )
        let messageNavigation = NavigationModel(pause: { _ in })
        SearchNavigation.dispatch(
            result: mainMessage,
            navigation: messageNavigation,
            mainChatId: mainChatId,
            onShowMemory: { _ in Issue.record("Unexpected memory action") }
        )
        #expect(messageNavigation.section == .chat)
        #expect(messageNavigation.chatPlace == .main)
        #expect(messageNavigation.targetMessageId == "m1")
        #expect(messageNavigation.overlay == nil)

        let sideMessage = searchResult(.message, id: "m2", chatId: "side", messageId: "m2")
        #expect(
            SearchNavigation.resolve(result: sideMessage, mainChatId: mainChatId)
                == .openSideChat(chatId: "side", messageId: "m2")
        )
        let sideMessageNavigation = NavigationModel(pause: { _ in })
        SearchNavigation.dispatch(
            result: sideMessage,
            navigation: sideMessageNavigation,
            mainChatId: mainChatId,
            onShowMemory: { _ in Issue.record("Unexpected memory action") }
        )
        #expect(sideMessageNavigation.chatPlace == .side("side"))
        #expect(sideMessageNavigation.targetMessageId == "m2")

        let page = searchResult(.page, id: "p1", chatId: "main", pageId: "p1")
        #expect(SearchNavigation.resolve(result: page, mainChatId: mainChatId) == .openPage(pageId: "p1"))
        let pageNavigation = NavigationModel(pause: { _ in })
        pageNavigation.overlay = .search
        pageNavigation.openTaskId = "old-task"
        pageNavigation.targetMessageId = "old-message"
        SearchNavigation.dispatch(
            result: page,
            navigation: pageNavigation,
            mainChatId: mainChatId,
            onShowMemory: { _ in Issue.record("Unexpected memory action") }
        )
        #expect(pageNavigation.section == .pages)
        #expect(pageNavigation.openPageId == "p1")
        #expect(pageNavigation.openTaskId == nil)
        #expect(pageNavigation.targetMessageId == nil)
        #expect(pageNavigation.overlay == nil)

        let task = searchResult(.task, id: "t1", taskId: "t1")
        #expect(SearchNavigation.resolve(result: task, mainChatId: mainChatId) == .openTask(taskId: "t1"))
        let taskNavigation = NavigationModel(pause: { _ in })
        taskNavigation.openPageId = "old-page"
        taskNavigation.isSidebarOpen = true
        taskNavigation.overlay = .search
        taskNavigation.showingAllRoutines = true
        taskNavigation.openRoutineId = "old-routine"
        taskNavigation.taskSheetMode = .new
        taskNavigation.targetMessageId = "old-message"
        SearchNavigation.dispatch(
            result: task,
            navigation: taskNavigation,
            mainChatId: mainChatId,
            onShowMemory: { _ in Issue.record("Unexpected memory action") }
        )
        #expect(taskNavigation.section == .tasks)
        #expect(taskNavigation.openTaskId == "t1")
        #expect(taskNavigation.openPageId == nil)
        #expect(taskNavigation.targetMessageId == nil)
        #expect(!taskNavigation.isSidebarOpen)
        #expect(taskNavigation.overlay == nil)
        #expect(!taskNavigation.showingAllRoutines)
        #expect(taskNavigation.openRoutineId == nil)
        #expect(taskNavigation.taskSheetMode == nil)

        let memory = searchResult(
            .memory,
            id: "mem1",
            chatId: "main",
            messageId: "m1",
            memoryId: "mem1"
        )
        #expect(
            SearchNavigation.resolve(result: memory, mainChatId: mainChatId) == .showMemory(memory)
        )
        let memoryNavigation = NavigationModel(pause: { _ in })
        var shown: SearchResult?
        SearchNavigation.dispatch(
            result: memory,
            navigation: memoryNavigation,
            mainChatId: mainChatId,
            onShowMemory: { shown = $0 }
        )
        #expect(shown == memory)
        #expect(memoryNavigation.chatPlace == .main)
        #expect(memoryNavigation.targetMessageId == nil)
    }
}
