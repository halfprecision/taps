import Foundation
import Testing
@testable import TapsCore

@MainActor
struct SessionModelTests {
    private func makeSession(
        service: FakeTapsService,
        bot: Bot = fixtureBot(id: "b1"),
        main: Chat = fixtureChat(id: "main", botId: "b1", title: "Main chat")
    ) -> SessionModel {
        SessionModel(
            assistant: Assistant(bot: bot, mainChat: main),
            service: service
        )
    }

    @Test func refreshKeepsServerOrderAndExcludesTheMainChat() async {
        let bot = fixtureBot(id: "b1")
        let main = fixtureChat(id: "main", botId: "b1", title: "Main chat")
        let first = fixtureChat(id: "c2", botId: "b1", title: "Second", created: 20)
        let second = fixtureChat(id: "c1", botId: "b1", title: "First", created: 10)
        let service = FakeTapsService(
            providers: [Provider(id: "local")],
            bots: [bot],
            chats: ["b1": [first, main, second]]
        )
        let session = makeSession(service: service, bot: bot, main: main)
        #expect(session.tasks.workItems.isEmpty)
        #expect(session.pages.isEmpty)
        #expect(session.pendingDecision == nil)

        await session.refresh()
        #expect(session.sideChats.map(\.id) == ["c2", "c1"])
        #expect(session.sideChatsProblem == nil)

        service.assistant.setFailChats()
        await session.refresh()
        #expect(session.sideChats.map(\.id) == ["c2", "c1"])
        #expect(session.sideChatsProblem == .server(nil))

        service.assistant.setFailChats(false)
        await session.refresh()
        #expect(session.sideChatsProblem == nil)
    }

    @Test func chatModelsAreCachedPerChat() {
        let bot = fixtureBot(id: "b1")
        let main = fixtureChat(id: "main", botId: "b1", title: "Main chat")
        let side = fixtureChat(id: "c1", botId: "b1", title: "Side")
        let service = FakeTapsService(
            providers: [Provider(id: "local")],
            bots: [bot],
            chats: ["b1": [side, main]]
        )
        let session = makeSession(service: service, bot: bot, main: main)
        #expect(session.chatModel(for: main) === session.mainChat)
        #expect(session.mainChat.isMain)
        let first = session.chatModel(for: side)
        let second = session.chatModel(for: side)
        #expect(first === second)
        #expect(!first.isMain)
        #expect(first.chat?.id == "c1")
    }

    @Test func oneUntouchedDraftAndFirstSendCreatesTheChat() async {
        let bot = fixtureBot(id: "b1")
        let main = fixtureChat(id: "main", botId: "b1", title: "Main chat")
        let service = FakeTapsService(
            providers: [Provider(id: "local")],
            bots: [bot],
            chats: ["b1": [main]]
        )
        let session = makeSession(service: service, bot: bot, main: main)
        let draft = session.startDraft()
        #expect(draft.chat == nil)
        #expect(session.startDraft() === draft)
        #expect(session.draftChat === draft)
        #expect(!(service.assistant.calls.contains { call in
            if case .createChat(_, _) = call {
                return true
            }
            return false
        }))

        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueStream(.stream(response))
        let text = "Plan the trip\nwith notes"
        continuation.yield(turnStartedSSE(
            id: 1,
            messageJSON: fixtureUserJSON(id: "m1", turnId: "t1", seq: 1, text: text)
        ))
        continuation.yield(turnCompletedSSE(id: 2))
        draft.draftText = text
        draft.send()
        await waitUntil {
            session.sideChats.first?.id == "chat-1" && draft.activity == .idle
        }

        #expect(draft.chat?.id == "chat-1")
        #expect(draft.title == "Plan the trip")
        #expect(session.sideChats.map(\.id) == ["chat-1"])
        #expect(session.sideChats.first?.title == "Plan the trip")
        #expect(session.chatModel(forChatId: "chat-1") === draft)
        #expect(service.sendCalls == [SendCall(chatId: "chat-1", text: text)])
        #expect(service.assistant.calls.contains(.createChat(
            botId: "b1",
            title: "Plan the trip"
        )))
        let freshDraft = session.startDraft()
        #expect(freshDraft !== draft)
        #expect(freshDraft.chat == nil)
    }

    @Test func draftTitleUsesFirstLineTrimmedAndCutAtAWord() {
        #expect(ChatModel.draftTitle(for: "  Hello there  \nsecond line") == "Hello there")
        #expect(ChatModel.draftTitle(for: "\n  First real line \nsecond") == "First real line")
        let exact = String(repeating: "a", count: 60)
        #expect(ChatModel.draftTitle(for: exact) == exact)
        let words = String(repeating: "word ", count: 20).trimmingCharacters(in: .whitespaces)
        let title = ChatModel.draftTitle(for: words)
        #expect(title.hasSuffix("…"))
        #expect(title.count <= 60)
        #expect(title.dropLast().hasSuffix("word"))
        let longWord = String(repeating: "x", count: 80)
        let cut = ChatModel.draftTitle(for: longWord)
        #expect(cut.count == 60)
        #expect(cut.hasSuffix("…"))
    }

    @Test func pendingDecisionIsTheNewestPendingApprovalInTheMainChat() async {
        let bot = fixtureBot(id: "b1")
        let main = fixtureChat(id: "main", botId: "b1", title: "Main chat")
        let service = FakeTapsService(
            providers: [Provider(id: "local")],
            bots: [bot],
            chats: ["b1": [main]]
        )
        let messages = [
            fixtureMessage(
                id: "m1",
                chatId: "main",
                seq: 1,
                role: .assistant,
                blocks: [.approval(approvalId: "a1", title: "Old", state: .pending)]
            ),
            fixtureMessage(
                id: "m2",
                chatId: "main",
                seq: 2,
                role: .assistant,
                blocks: [.approval(approvalId: "a2", title: "Approved", state: .approved)]
            ),
            fixtureMessage(
                id: "m3",
                chatId: "main",
                seq: 3,
                role: .assistant,
                blocks: [
                    .status(state: .info, text: "Doing work"),
                    .approval(approvalId: "a3", title: "New", state: .pending),
                ]
            ),
        ]
        let script = PageScript(pages: [fixturePage(messages)])
        service.setMessagesHandler(script.handler())
        let session = makeSession(service: service, bot: bot, main: main)
        await session.mainChat.load()
        #expect(
            session.pendingDecision == PendingDecision(approvalId: "a3", title: "New")
        )
    }

    @Test func pendingDecisionIsNilWithoutAPendingApproval() async {
        let bot = fixtureBot(id: "b1")
        let main = fixtureChat(id: "main", botId: "b1", title: "Main chat")
        let service = FakeTapsService(
            providers: [Provider(id: "local")],
            bots: [bot],
            chats: ["b1": [main]]
        )
        let messages = [
            fixtureMessage(
                id: "m1",
                chatId: "main",
                seq: 1,
                role: .assistant,
                blocks: [.approval(approvalId: "a1", title: "Done", state: .denied)]
            ),
            fixtureMessage(
                id: "m2",
                chatId: "main",
                seq: 2,
                role: .user,
                blocks: [.text("Hi")]
            ),
        ]
        service.setMessagesHandler(PageScript(pages: [fixturePage(messages)]).handler())
        let session = makeSession(service: service, bot: bot, main: main)
        await session.mainChat.load()
        #expect(session.pendingDecision == nil)
    }

    @Test func stopWhileDraftChatIsBeingCreatedStillKeepsTheChat() async {
        let bot = fixtureBot(id: "b1")
        let main = fixtureChat(id: "main", botId: "b1", title: "Main chat")
        let service = FakeTapsService(
            providers: [Provider(id: "local")],
            bots: [bot],
            chats: ["b1": [main]]
        )
        let session = makeSession(service: service, bot: bot, main: main)
        let draft = session.startDraft()
        let gate = AsyncGate()
        service.setCreateChatGate(gate)
        draft.draftText = "Hello there"
        draft.send()
        await waitUntil { service.createChatEntries == 1 }
        draft.stop()
        gate.open()
        await waitUntil {
            draft.chat?.id == "chat-1" && session.sideChats.first?.id == "chat-1"
        }
        #expect(draft.chat?.id == "chat-1")
        #expect(session.sideChats.first?.id == "chat-1")
        #expect(session.sideChats.first?.title == "Hello there")
        #expect(session.chatModel(forChatId: "chat-1") === draft)
        await waitUntil { draft.activity == .idle }
        #expect(draft.activity == .idle)
    }

    @Test func refreshReloadsPagesOnlyAfterTheFirstLoad() async {
        let bot = fixtureBot(id: "b1")
        let main = fixtureChat(id: "main", botId: "b1", title: "Main chat")
        let service = FakeTapsService(
            providers: [Provider(id: "local")],
            bots: [bot],
            chats: ["b1": [main]]
        )
        let session = makeSession(service: service, bot: bot, main: main)
        #expect(!session.pageLibrary.hasLoaded)

        await session.refresh()
        #expect(!service.pageStore.calls.contains { call in
            if case .listPages = call {
                return true
            }
            return false
        })

        await session.pageLibrary.load()
        #expect(session.pageLibrary.hasLoaded)
        #expect(service.pageStore.calls == [
            .listPages(botId: "b1", chatId: nil, query: nil, limit: 200),
        ])

        await session.refresh()
        #expect(service.pageStore.calls == [
            .listPages(botId: "b1", chatId: nil, query: nil, limit: 200),
            .listPages(botId: "b1", chatId: nil, query: nil, limit: 200),
        ])
    }
}
