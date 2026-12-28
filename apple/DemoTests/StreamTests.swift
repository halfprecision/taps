import Foundation
import Testing
import TapsCore

@Suite("Streams and runtime")
@MainActor
struct StreamTests {
    @Test func decodedIteratorHandlesSplitUnicode() async throws {
        let delta = TurnEvent.blockDelta(
            turnId: "turn-1",
            messageId: "m-1",
            index: 0,
            text: "hé日"
        )
        let completed = TurnEvent.turnCompleted(turnId: "turn-1")
        guard let deltaFrame = DemoWire.turnEvent(delta).flatMap(DemoWire.frame),
              let completedFrame = DemoWire.turnEvent(completed).flatMap(DemoWire.frame) else {
            Issue.record("Could not build frames")
            return
        }
        let bytes = [UInt8](deltaFrame)
        let needle = [UInt8]("日".utf8)
        guard let start = bytes.firstRange(of: needle)?.lowerBound else {
            Issue.record("Could not find split point")
            return
        }
        let splitIndex = start + 1
        let first = Data(bytes[..<splitIndex])
        let second = Data(bytes[splitIndex...])
        let (chunks, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        continuation.yield(first)
        continuation.yield(second)
        continuation.yield(completedFrame)
        continuation.finish()
        guard let url = URL(string: "https://demo.invalid/stream"),
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: 200,
                  httpVersion: "HTTP/1.1",
                  headerFields: ["Content-Type": "text/event-stream"]
              ) else {
            Issue.record("Could not create response")
            return
        }
        let streaming = StreamingResponse(
            response: response,
            chunks: chunks,
            cancel: {}
        )
        let stream = TurnEventStream(streaming)
        var events: [TurnEvent] = []
        for try await event in stream {
            events.append(event)
        }
        #expect(events == [delta, completed])
    }

    @Test func serviceTurnRoundTripAndAnswerStep() async throws {
        let seed = DemoSeed.make(scenario: .standard, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        let stream = try await service.sendMessage(
            chatId: seed.mainChat.id,
            text: "Check last night's backup",
            attachmentIds: []
        )
        var iterator = stream.makeAsyncIterator()
        guard let first = try await iterator.next(),
              case .turnStarted(let turnId, _, _) = first else {
            Issue.record("Missing turn start")
            return
        }
        let second = try await iterator.next()
        if case .messageStarted = second {
        } else {
            Issue.record("Missing message start")
        }
        let third = try await iterator.next()
        if case .blockStarted = third {
        } else {
            Issue.record("Missing block start")
        }
        await service.advanceClock(by: 1.5)
        let stepSnapshot = await service.projectionSnapshot()
        #expect(stepSnapshot.answerSteps[turnId] == "Reading the backup log")
        var events: [TurnEvent] = [first]
        if let second { events.append(second) }
        if let third { events.append(third) }
        await service.advanceClock(by: 4)
        while let next = try await iterator.next() {
            events.append(next)
            if next.isTerminal {
                break
            }
        }
        let containsTurnCompleted: Bool = events.contains { (event: TurnEvent) -> Bool in
            if case .turnCompleted(let id) = event {
                return id == turnId
            }
            return false
        }
        #expect(containsTurnCompleted)
        let page = try await service.messages(chatId: seed.mainChat.id, limit: 5, before: nil)
        guard let assistant = page.messages.last(where: { $0.role == .assistant }) else {
            Issue.record("Missing assistant message")
            return
        }
        #expect(assistant.status == .complete)
        #expect(assistant.text == DemoStories.backupText)
        #expect(assistant.turnId == turnId)
    }

    @Test func stoppingBeforeFirstTokenAndAfterPartialOutput() async throws {
        let seed = DemoSeed.make(scenario: .standard, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        let before = try await service.sendMessage(
            chatId: seed.mainChat.id,
            text: "Check last night's backup",
            attachmentIds: []
        )
        var beforeIterator = before.makeAsyncIterator()
        guard let beforeFirst = try await beforeIterator.next(),
              case .turnStarted(let turnBefore, _, _) = beforeFirst else {
            Issue.record("Missing first turn")
            return
        }
        await service.advanceClock(by: 1.0)
        try await service.cancelTurn(id: turnBefore)
        let beforePage = try await service.messages(chatId: seed.mainChat.id, limit: 5, before: nil)
        guard let beforeAssistant = beforePage.messages.last(where: { $0.role == .assistant }) else {
            Issue.record("Missing aborted assistant")
            return
        }
        #expect(beforeAssistant.status == .aborted)
        #expect(beforeAssistant.text.isEmpty)
        #expect(beforeAssistant.turnId == turnBefore)

        let after = try await service.sendMessage(
            chatId: seed.mainChat.id,
            text: "Check last night's backup",
            attachmentIds: []
        )
        var afterIterator = after.makeAsyncIterator()
        guard let afterFirst = try await afterIterator.next(),
              case .turnStarted(let turnAfter, _, _) = afterFirst else {
            Issue.record("Missing second turn")
            return
        }
        await service.advanceClock(by: 3.15)
        try await service.cancelTurn(id: turnAfter)
        let afterPage = try await service.messages(chatId: seed.mainChat.id, limit: 5, before: nil)
        guard let afterAssistant = afterPage.messages.last(where: { $0.role == .assistant }) else {
            Issue.record("Missing partial assistant")
            return
        }
        #expect(afterAssistant.status == .aborted)
        #expect(!afterAssistant.text.isEmpty)
        #expect(afterAssistant.text.count < DemoStories.backupText.count)
        #expect(DemoStories.backupText.hasPrefix(afterAssistant.text))
        #expect(afterAssistant.turnId == turnAfter)
    }

    @Test func twoGlobalReadersAndDetailAreIndependent() async throws {
        let seed = DemoSeed.make(scenario: .standard, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        let globalOne = try await service.streamAllTaskEvents(botId: seed.bot.id)
        let globalTwo = try await service.streamAllTaskEvents(botId: nil)
        let detail = try await service.streamTaskEvents(id: "t-capacity")
        let initialSubscriptions = await service.allTaskSubscriptionCount()
        #expect(initialSubscriptions == 2)
        var iteratorOne = globalOne.makeAsyncIterator()
        var iteratorTwo = globalTwo.makeAsyncIterator()
        var detailIterator = detail.makeAsyncIterator()

        let firstTask = try await service.createTask(
            botId: seed.bot.id,
            title: "First background task",
            prompt: "Do the first thing.",
            chatId: nil
        )
        guard let oneEvent = try await iteratorOne.next(),
              case .created(let oneItem) = oneEvent else {
            Issue.record("Missing first created event")
            return
        }
        #expect(oneItem.id == firstTask.id)
        guard let twoEvent = try await iteratorTwo.next(),
              case .created(let twoItem) = twoEvent else {
            Issue.record("Missing second global created event")
            return
        }
        #expect(twoItem.id == firstTask.id)

        globalOne.stop()
        await TestSupport.waitUntil {
            await service.allTaskSubscriptionCount() == 1
        }
        let afterStopSubscriptions = await service.allTaskSubscriptionCount()
        #expect(afterStopSubscriptions == 1)

        let secondTask = try await service.createTask(
            botId: seed.bot.id,
            title: "Second background task",
            prompt: "Do the second thing.",
            chatId: nil
        )
        var sawSecond = false
        for _ in 0..<4 {
            guard let event = try await iteratorTwo.next() else {
                break
            }
            if case .created(let item) = event, item.id == secondTask.id {
                sawSecond = true
                break
            }
        }
        #expect(sawSecond)
        let now = await clock.now()
        await service.advanceClock(to: now.addingTimeInterval(5.5))
        guard let detailEvent = try await detailIterator.next() else {
            Issue.record("Detail stream closed too soon")
            return
        }
        if case .progress(let taskId, _, _, let record) = detailEvent {
            #expect(taskId == "t-capacity")
            #expect(record.message == "Checking available capacity")
            #expect(record.kind == .progress)
        } else {
            Issue.record("Expected detail progress event")
        }
        globalTwo.stop()
    }

    @Test func preSendFailureRestoresDraft() async throws {
        let seed = DemoSeed.make(scenario: .standard, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        let model = ChatModel(chat: seed.mainChat, service: service, isMain: true)
        model.draftText = "Keep this draft"
        await service.dropNextSend(.beforeAcknowledgement)
        model.send()
        await TestSupport.waitUntil {
            model.activity == .idle && model.notice != nil
        }
        #expect(model.draftText == "Keep this draft")
        if case .notSent = model.notice {
        } else {
            Issue.record("Expected not sent notice")
        }
        #expect(model.transcript.messages.isEmpty)
        let page = try await service.messages(chatId: seed.mainChat.id, limit: 5, before: nil)
        let pageHasDraftMessage: Bool = page.messages.contains { (message: Message) -> Bool in
            message.text == "Keep this draft"
        }
        #expect(pageHasDraftMessage == false)
    }

    @Test func timelineMergesAndFollowsWithinThreshold() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        let dayStart = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_700_000_000))
        func message(_ id: String, seq: Int, at time: TimeInterval, chat: String = "c") -> Message {
            Message(
                id: id,
                chatId: chat,
                turnId: "turn-\(id)",
                seq: seq,
                role: .user,
                status: .complete,
                blocks: [.text(id)],
                createdAt: dayStart.addingTimeInterval(time)
            )
        }
        func task(_ id: String, title: String, at time: TimeInterval, updated: TimeInterval, chat: String = "c") -> TaskListItem {
            TaskListItem(
                id: id,
                botId: "b",
                chatId: chat,
                title: title,
                status: .completed,
                summary: nil,
                createdAt: dayStart.addingTimeInterval(time),
                updatedAt: dayStart.addingTimeInterval(updated)
            )
        }
        let first = message("m-1", seq: 1, at: 60)
        let second = message("m-2", seq: 2, at: 60)
        let other = message("m-other", seq: 3, at: 70, chat: "other")
        let oldTask = task("t-1", title: "Old", at: 60, updated: 100)
        let updatedTask = task("t-1", title: "New", at: 60, updated: 200)
        let later = message("m-3", seq: 4, at: 120 + 1_800)
        let nextDay = message("m-4", seq: 5, at: 30 + 86_400)
        let rows = TimelineBuilder.rows(
            messages: [nextDay, later, second, other, first],
            tasks: [updatedTask, oldTask, task("t-other", title: "Other", at: 10, updated: 10, chat: "x")],
            chatId: "c",
            calendar: calendar
        )
        #expect(rows.map(\.id) == ["m-1", "m-2", "task-t-1", "time-m-3", "m-3", "time-m-4", "m-4"])
        #expect(rows[2].task?.title == "New")
        #expect(rows[3].timeBreak == .pause)
        #expect(rows[5].timeBreak == .day)
        let sameMinute = TimelineBuilder.rows(
            messages: [first],
            tasks: [task("t-tie", title: "Tie", at: 60, updated: 60)],
            chatId: "c",
            calendar: calendar
        )
        #expect(sameMinute.map(\.id) == ["m-1", "task-t-tie"])

        #expect(FollowRule.isNearBottom(distanceFromBottom: 47.9))
        #expect(!FollowRule.isNearBottom(distanceFromBottom: 48))
        #expect(FollowRule.isNearBottom(distanceFromBottom: -1))
        #expect(FollowRule.shouldFollow(distanceFromBottom: 200, contentFits: true))
        var follow = FollowTracker()
        #expect(follow.isFollowing)
        #expect(!follow.showsNewestButton)
        follow.scrollChanged(distanceFromBottom: 60, contentFits: false)
        #expect(!follow.isFollowing)
        #expect(follow.showsNewestButton)
        follow.scrollChanged(distanceFromBottom: 20, contentFits: false)
        #expect(follow.isFollowing)
        follow.dragUp()
        #expect(!follow.isFollowing)
        follow.scrollChanged(distanceFromBottom: 10, contentFits: false)
        #expect(!follow.isFollowing)
        follow.dragEnded()
        #expect(!follow.isFollowing)
        follow.scrollChanged(distanceFromBottom: 10, contentFits: false)
        #expect(follow.isFollowing)
        follow.dragUp()
        follow.restore()
        #expect(follow.isFollowing)
        follow.scrollChanged(distanceFromBottom: 48, contentFits: false)
        #expect(!follow.isFollowing)
        follow.dragUp()
        follow.scrollChanged(distanceFromBottom: 500, contentFits: true)
        #expect(follow.isFollowing)
    }

    @Test func foregroundCatchUpDrainsOverdueWorkInOrder() async throws {
        let options = DemoOptions(appearance: .system, scenario: .standard)
        let clock = DemoClock(mode: .manual(startingAt: TestSupport.defaultNow))
        let runtime = DemoRuntime(
            options: options,
            clock: clock,
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        await runtime.start()
        let created = await runtime.session.tasks.create(
            title: "Background task",
            prompt: "Finish later.",
            chatId: runtime.session.mainChat.chat?.id
        )
        guard let created else {
            Issue.record("Could not create task")
            return
        }
        let snapshot = await runtime.reconcileOnForeground(
            at: TestSupport.defaultNow.addingTimeInterval(5)
        )
        #expect(snapshot.generation == runtime.generation)
        #expect(runtime.session.tasks.task(id: created.id)?.status == .completed)
        #expect(runtime.activity.task(id: created.id)?.status == .completed)
        let detail = try await runtime.service.getTask(id: created.id)
        #expect(detail.events.map(\.kind) == [.created, .started, .progress, .completed])
        #expect(detail.task.result == "The sample task finished.\nNothing else needs attention.")
    }
}

private extension Array where Element == UInt8 {
    func firstRange(of pattern: [UInt8]) -> Range<Int>? {
        guard !pattern.isEmpty, pattern.count <= count else {
            return nil
        }
        for start in 0...(count - pattern.count) {
            if Array(self[start..<(start + pattern.count)]) == pattern {
                return start..<(start + pattern.count)
            }
        }
        return nil
    }
}
