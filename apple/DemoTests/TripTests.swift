import Foundation
import Testing
import TapsCore

@Suite("Trip, scenarios and source guards")
@MainActor
struct TripTests {
    @Test func firstTripInDarkAndLight() async throws {
        try await runFirstTrip(appearance: .dark)
        try await runFirstTrip(appearance: .light)
    }

    private func runFirstTrip(appearance: AppearanceChoice) async throws {
        let options = DemoOptions(appearance: appearance, scenario: .standard)
        let clock = DemoClock(mode: .manual(startingAt: TestSupport.defaultNow))
        let runtime = DemoRuntime(
            options: options,
            clock: clock,
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        await runtime.start()
        let session = runtime.session
        let now = TestSupport.defaultNow
        runtime.router.openChat(.main)
        _ = runtime.router.tapTab(.chat)

        // 1. Read yesterday's answer in the main chat.
        #expect(runtime.router.selectedTab == .chat)
        #expect(runtime.router.chatPlace == .main)
        #expect(session.mainChat.loadState == .loaded)
        let yesterdayAnswerOptional: Message? = session.mainChat.transcript.messages.first {
            (message: Message) -> Bool in
            message.id == "m-answer-backup"
        }
        let yesterdayAnswer = try #require(yesterdayAnswerOptional)
        #expect(yesterdayAnswer.role == .assistant)
        #expect(yesterdayAnswer.status == .complete)
        #expect(yesterdayAnswer.text == "All four volumes finished at 02:14. The photo volume grew by 38 GB.")
        #expect(runtime.appearance == appearance)

        // 2. Type a long draft; the field grows and stays tall until empty.
        let longDraft = (1...6).map { "Line \($0): " + String(repeating: "draft words ", count: 8) }
            .joined(separator: " ")
        session.mainChat.draftText = longDraft
        var fieldSizing = FieldSizingState()
        let becameTall = fieldSizing.update(
            text: longDraft,
            fitsCompactWidth: false,
            hasAttachments: false,
            accessibilityTextSize: false
        )
        #expect(becameTall)
        #expect(session.mainChat.draftText == longDraft)

        // 3. Pull the drawer half open, catch it, let it go. The draft is intact.
        let drawerWidth = GeometryTokens.drawerWidth(windowWidth: 393)
        let openWhilePulled = SidebarDrag.endsOpen(
            isOpen: false,
            translation: drawerWidth * 0.35,
            velocity: 120,
            width: drawerWidth
        )
        #expect(openWhilePulled)
        let closedWhilePulled = SidebarDrag.endsOpen(
            isOpen: false,
            translation: drawerWidth * 0.35,
            velocity: -120,
            width: drawerWidth
        )
        #expect(!closedWhilePulled)
        let pageDriver = SettleDriver(
            from: drawerWidth * 0.35,
            to: drawerWidth,
            startTime: 0
        )
        let caught = SettleContinuation(driver: pageDriver, sampledAt: 0.1)
        let reversed = caught.catching(toward: 0)
        let initial = reversed.sample(at: 0.1)
        #expect(initial.position == caught.position)
        #expect(initial.velocity == caught.velocity)
        #expect(initial.position >= 0)
        #expect(initial.position <= drawerWidth)
        #expect(LayoutCheck.pageCornerRadius(hasHomeIndicator: true) == 55)
        #expect(session.mainChat.draftText == longDraft)
        let chatAnchorKey = runtime.router.anchorKey(tab: .chat, place: .main)
        runtime.router.setAnchor("reading-line-42", for: chatAnchorKey)

        // 4. Review all facts and approve. Approved. Not done yet. becomes Done.
        await session.approvals.load()
        let mailOptional: Approval? = session.approvals.pending.first {
            (approval: Approval) -> Bool in
            approval.id == DemoSeed.mailApprovalID
        }
        let mail = try #require(mailOptional)
        let factValues: [String] = mail.facts.map(\.value)
        let expectedFactValues: [String] = [
            "ops@example.invalid",
            "Nightly backup report",
            "All four volumes finished at 02:14. The photo volume grew by 38 GB.",
        ]
        #expect(factValues == expectedFactValues)
        let controller = runtime.decisions
        runtime.router.presentSheet(.question(approvalId: mail.id))
        #expect(runtime.router.topSheet == .question(approvalId: mail.id))
        let approvalTask = Task { @MainActor in
            await controller.submit(mail, approve: true)
        }
        await TestSupport.waitUntil {
            await runtime.service.pendingValidationCount() == 1
        }
        await runtime.advance(by: 0.3)
        let approvalResult = await approvalTask.value
        if case .accepted(let outcome) = approvalResult {
            #expect(outcome == .approvedReady)
        } else {
            Issue.record("Approval was not accepted")
        }
        #expect(controller.outcomeText(for: mail.id) == "Approved. Not done yet.")
        await runtime.syncProjection()
        #expect(runtime.workspace.activity.outcomeText(for: mail) == "Approved. Not done yet.")
        #expect(runtime.feedbackCount == 1)
        await runtime.advance(by: 2)
        controller.apply(await TestSupport.reconcile(service: runtime.service, id: mail.id))
        #expect(controller.outcomeText(for: mail.id) == "Approved. Running.")
        #expect(runtime.workspace.activity.outcomeText(for: mail) == "Approved. Running.")
        await runtime.advance(by: 4)
        controller.apply(await TestSupport.reconcile(service: runtime.service, id: mail.id))
        #expect(controller.outcomeText(for: mail.id) == "Done")
        #expect(runtime.workspace.activity.outcomeText(for: mail) == "Done")
        #expect(runtime.feedbackCount == 1)
        runtime.workspace.requestSheetClose()
        #expect(!runtime.router.hasSheet)

        // 5. Slide to Tasks. The same task is done there; create another from the field.
        let toTasks = runtime.router.tapTab(.tasks)
        #expect(toTasks == .switched)
        #expect(runtime.router.selectedTab == .tasks)
        await session.tasks.load()
        #expect(session.tasks.task(id: DemoSeed.reportTaskID)?.status == .completed)
        let reportDetail = try await runtime.service.getTask(id: DemoSeed.reportTaskID)
        #expect(reportDetail.task.result == "The nightly backup report was sent to ops@example.invalid.")
        #expect(reportDetail.task.item.summary == "Report sent to ops@example.invalid.")
        let parsedQuickDraft = TaskFormDraft.quickTask(from: "Check the spare shelf and report what changed.")
        guard case .success(let quickDraft) = parsedQuickDraft else {
            Issue.record("Quick task draft was rejected")
            return
        }
        let createdTask: TaskRecord? = await session.tasks.create(
            title: quickDraft.title,
            prompt: quickDraft.prompt,
            chatId: session.mainChat.chat?.id
        )
        let newTask = try #require(createdTask)
        #expect(newTask.item.status == .queued)
        await runtime.advance(by: 4.5)
        await runtime.reconcileOnForeground()
        #expect(session.tasks.task(id: newTask.id)?.status == .completed)
        #expect(runtime.activity.task(id: newTask.id)?.status == .completed)
        let newDetail = try await runtime.service.getTask(id: newTask.id)
        #expect(newDetail.task.item.status == .completed)
        #expect(newDetail.task.result == "The sample task finished.\nNothing else needs attention.")
        await runtime.advance(by: 1)
        controller.apply(await TestSupport.reconcile(service: runtime.service, id: mail.id))
        #expect(controller.outcomeText(for: mail.id) == "Done")

        // 6. Open it and swipe back from the middle of the screen.
        _ = runtime.router.push(.task(id: newTask.id), in: .tasks)
        #expect(runtime.router.path(for: .tasks) == [.task(id: newTask.id)])
        let swipeOwner = GestureArbiter.owner(
            GestureContext(
                isInnerPage: true,
                startsOnRow: true,
                startX: 196,
                containerWidth: 393,
                velocity: CGSize(width: 140, height: 6)
            )
        )
        #expect(swipeOwner == .back)
        let poppedTask = runtime.router.pop(in: .tasks)
        #expect(poppedTask == .task(id: newTask.id))
        #expect(runtime.router.path(for: .tasks).isEmpty)

        // 7. Open a page, change a line and save.
        runtime.workspace.openDetailRoute(.page(id: DemoSeed.handoverPageID), in: .pages)
        #expect(runtime.router.selectedTab == .pages)
        #expect(runtime.router.currentRoute(for: .pages) == .page(id: DemoSeed.handoverPageID))
        await session.pageLibrary.loadDetail(id: DemoSeed.handoverPageID)
        let pageRecord = try #require(session.pageLibrary.detail)
        #expect(pageRecord.item.version == 3)
        let pageEditor = session.pageEditor
        pageEditor.begin(pageRecord)
        pageEditor.content = pageEditor.content.replacingOccurrences(of: "38 GB", with: "39 GB")
        let pageSaved = await pageEditor.save()
        #expect(pageSaved)
        let changedPage = try await runtime.service.getPage(id: DemoSeed.handoverPageID)
        #expect(changedPage.item.version == 4)
        #expect(changedPage.content.contains("39 GB"))
        let pageHistory = try await runtime.service.listPageRevisions(
            pageId: DemoSeed.handoverPageID,
            limit: nil,
            before: nil
        )
        #expect(pageHistory.map(\.version) == [4, 3, 2, 1])

        // 8. Return to Chat. Draft and reading position are the same.
        let toChat = runtime.router.tapTab(.chat)
        #expect(toChat == .switched)
        #expect(runtime.router.selectedTab == .chat)
        #expect(runtime.router.chatPlace == .main)
        #expect(runtime.router.anchor(for: chatAnchorKey) == "reading-line-42")
        #expect(session.mainChat.draftText == longDraft)
        let chatAgain = runtime.router.tapTab(.chat)
        #expect(chatAgain == .scrollToNewest)

        // 9. Open Memory, choose Not right, then Restore as kept.
        runtime.router.open(.memory)
        #expect(runtime.router.topSheet == .memory)
        await runtime.workspace.memory.load()
        let hasRetentionToCheck: Bool = runtime.memoryStore.toCheck.contains {
            (item: MemoryItem) -> Bool in
            item.id == DemoSeed.retentionMemoryID
        }
        #expect(hasRetentionToCheck)
        let notRight = await runtime.memoryStore.archive(id: DemoSeed.retentionMemoryID)
        #expect(notRight)
        #expect(runtime.memoryStore.undoBanner?.actionLabel == "Restore as kept")
        let restored = await runtime.memoryStore.undoArchive()
        #expect(restored)
        let hasRetentionConfirmed: Bool = runtime.memoryStore.confirmed.contains {
            (item: MemoryItem) -> Bool in
            item.id == DemoSeed.retentionMemoryID && item.confidence == .confirmed
        }
        #expect(hasRetentionConfirmed)
        #expect(runtime.memoryStore.undoBanner == nil)
        let restoredMemory = try await runtime.service.memoryGet(id: DemoSeed.retentionMemoryID)
        #expect(restoredMemory.confidence == .confirmed)
        _ = now
    }

    @Test func launchArgumentsSeedOnceAndOnlyAppearancePersists() {
        let suite = "taps.demo.tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            Issue.record("Could not create test defaults")
            return
        }
        defaults.removePersistentDomain(forName: suite)
        let initial = DemoOptions.load(arguments: [], defaults: defaults)
        #expect(initial == DemoOptions(appearance: .system, scenario: .standard))
        let fromArgs = DemoOptions.load(
            arguments: ["-appearance", "dark", "-scenario", "empty"],
            defaults: defaults
        )
        #expect(fromArgs.appearance == .dark)
        #expect(fromArgs.scenario == .empty)
        #expect(defaults.string(forKey: DemoOptions.appearanceKey) == nil)
        let equalsForm = DemoOptions.load(
            arguments: ["-appearance=light", "-scenario=long-text"],
            defaults: defaults
        )
        #expect(equalsForm.appearance == .light)
        #expect(equalsForm.scenario == .longText)
        DemoOptions.saveAppearance(.dark, in: defaults)
        #expect(defaults.string(forKey: DemoOptions.appearanceKey) == "dark")
        #expect(DemoOptions.load(arguments: [], defaults: defaults).appearance == .dark)
        let seededOnce = DemoOptions.load(
            arguments: ["-appearance", "light", "-scenario", "slow"],
            defaults: defaults
        )
        #expect(seededOnce.appearance == .light)
        #expect(seededOnce.scenario == .slow)
        #expect(defaults.string(forKey: DemoOptions.appearanceKey) == "dark")
        #expect(defaults.string(forKey: "scenario") == nil)
        #expect(DemoOptions.load(arguments: [], defaults: defaults).appearance == .dark)
        let invalid = DemoOptions.load(
            arguments: ["-appearance", "purple", "-scenario", "does-not-exist"],
            defaults: defaults
        )
        #expect(invalid.appearance == .dark)
        #expect(invalid.scenario == .standard)
        #expect(DemoScenario.allCases.count == 9)
        for scenario in DemoScenario.allCases {
            let parsed = DemoOptions.load(
                arguments: ["-scenario", scenario.rawValue],
                defaults: defaults
            )
            #expect(parsed.scenario == scenario)
        }
        let darkArgumentOptions: DemoOptions = DemoOptions.parse(
            arguments: ["-appearance", "dark"],
            storedAppearance: .light
        )
        #expect(darkArgumentOptions.appearance == .dark)
        let missingValueOptions: DemoOptions = DemoOptions.parse(
            arguments: ["-appearance"],
            storedAppearance: .light
        )
        #expect(missingValueOptions.appearance == .light)
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func screenArgumentParsesAllScreensAndDefaultsToChat() {
        #expect(DemoScreen.allCases == [.chat, .tasks, .pages, .settings])
        #expect(DemoOptions(appearance: .dark, scenario: .empty).screen == .chat)
        for screen in DemoScreen.allCases {
            let shortSpace = DemoOptions.parse(
                arguments: ["-screen", screen.rawValue],
                storedAppearance: .light
            )
            #expect(shortSpace.screen == screen)
            let longSpace = DemoOptions.parse(
                arguments: ["--screen", screen.rawValue],
                storedAppearance: .light
            )
            #expect(longSpace.screen == screen)
            let shortEquals = DemoOptions.parse(
                arguments: ["-screen=\(screen.rawValue)"],
                storedAppearance: .light
            )
            #expect(shortEquals.screen == screen)
            let longEquals = DemoOptions.parse(
                arguments: ["--screen=\(screen.rawValue)"],
                storedAppearance: .light
            )
            #expect(longEquals.screen == screen)
        }
        let unknownShort = DemoOptions.parse(
            arguments: ["-screen", "unknown"],
            storedAppearance: .light
        )
        #expect(unknownShort.screen == .chat)
        let unknownEquals = DemoOptions.parse(
            arguments: ["--screen=unknown"],
            storedAppearance: .light
        )
        #expect(unknownEquals.screen == .chat)
        let missingShort = DemoOptions.parse(
            arguments: ["-screen"],
            storedAppearance: .light
        )
        #expect(missingShort.screen == .chat)
        let missingLong = DemoOptions.parse(
            arguments: ["--screen"],
            storedAppearance: .light
        )
        #expect(missingLong.screen == .chat)
        let noArgument = DemoOptions.parse(
            arguments: [],
            storedAppearance: .light
        )
        #expect(noArgument.screen == .chat)
    }

    @Test func startingKeepsTheRequestedFirstScreen() async {
        let options = DemoOptions(appearance: .system, scenario: .standard)
        let tasks = DemoRuntime(options: options)
        tasks.router.selectTab(.tasks)
        await tasks.start()
        #expect(tasks.router.selectedTab == .tasks)
        let settings = DemoRuntime(options: options)
        settings.router.presentSheet(.settings)
        await settings.start()
        #expect(settings.router.sheetStack == [.settings])
    }

    @Test func scenarioEmptyKeepsRoutineEntryAndConnectorCatalog() async throws {
        let runtime = DemoRuntime(
            options: DemoOptions(appearance: .system, scenario: .empty),
            clock: DemoClock(mode: .manual(startingAt: TestSupport.defaultNow)),
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        await runtime.start()
        await runtime.workspace.memory.load()
        await runtime.session.mainChat.load()
        #expect(runtime.session.mainChat.loadState == .loaded)
        #expect(runtime.session.mainChat.transcript.messages.isEmpty)
        #expect(runtime.session.mainChat.draftText.isEmpty)
        #expect(runtime.session.sideChats.isEmpty)
        await runtime.session.tasks.load()
        #expect(runtime.session.tasks.hasLoaded)
        #expect(runtime.session.tasks.tasks.isEmpty)
        #expect(TaskListSections.inProgress([]).isEmpty)
        #expect(TaskListSections.finished([]).isEmpty)
        #expect(QuestionAttention.needsYou(approvals: [], tasks: []).isEmpty)
        await runtime.session.pageLibrary.load()
        #expect(runtime.session.pageLibrary.hasLoaded)
        #expect(runtime.session.pageLibrary.items.isEmpty)
        await runtime.session.routines.load()
        #expect(runtime.session.routines.hasLoaded)
        #expect(runtime.session.routines.routines.isEmpty)
        #expect(runtime.memoryStore.isEmpty)
        #expect(runtime.memoryStore.hasLoaded)
        #expect(!runtime.memoryStore.hasSearchQuery)
        #expect(!runtime.memoryStore.hasNoSearchResults)
        #expect(MemoryCopy.emptyTitle == "Nothing saved yet.")
        #expect(MemoryCopy.emptyText == "Taps remembers what you tell it, or add something yourself.")
        await runtime.connectors.load()
        #expect(runtime.connectors.listing != nil)
        #expect(runtime.connectors.connectors.count == 3)
        let hasAvailableOffer: Bool = runtime.seed.connectorOffers.contains {
            (offer: DemoConnectorOffer) -> Bool in
            offer.available
        }
        #expect(hasAvailableOffer)
        let hasUnavailableOffer: Bool = runtime.seed.connectorOffers.contains {
            (offer: DemoConnectorOffer) -> Bool in
            !offer.available
        }
        #expect(hasUnavailableOffer)
        let catalog = ConnectorRules.organize(
            connectors: runtime.connectors.connectors,
            offers: runtime.workspace.connectorOffers(),
            query: ""
        )
        #expect(!catalog.isEmpty)
        #expect(!catalog.available.isEmpty)
        let emptyToTasks = runtime.router.tapTab(.tasks)
        #expect(emptyToTasks == .switched)
        #expect(runtime.session.mainChat.loadState == .loaded)
        #expect(runtime.session.mainChat.transcript.messages.isEmpty)
        runtime.session.search.updateQuery("anything")
        try await Task.sleep(nanoseconds: 320_000_000)
        await TestSupport.waitUntil {
            if case .loaded = runtime.session.search.phase {
                return true
            }
            return false
        }
        #expect(runtime.session.search.groups.isEmpty)
    }

    @Test func scenarioSlowDelaysLoadAndFirstToken() async throws {
        let options = DemoOptions(appearance: .system, scenario: .slow)
        let clock = DemoClock(mode: .manual(startingAt: TestSupport.defaultNow))
        let runtime = DemoRuntime(
            options: options,
            clock: clock,
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        let startTask = Task { @MainActor in
            await runtime.start()
        }
        for _ in 0..<10 {
            await Task.yield()
        }
        #expect(runtime.session.mainChat.loadState == .notLoaded)
        await runtime.advance(to: TestSupport.defaultNow.addingTimeInterval(0.8))
        #expect(runtime.session.mainChat.loadState == .notLoaded)
        await runtime.advance(to: TestSupport.defaultNow.addingTimeInterval(1.3))
        await startTask.value
        await runtime.syncProjection()
        #expect(runtime.session.mainChat.loadState == .loaded)
        let hasBackupAnswer: Bool = runtime.session.mainChat.transcript.messages.contains {
            (message: Message) -> Bool in
            message.id == "m-answer-backup"
        }
        #expect(hasBackupAnswer)
        runtime.session.mainChat.draftText = "Check last night's backup"
        runtime.session.mainChat.send()
        await TestSupport.waitUntil {
            runtime.session.mainChat.activity == .answering
        }
        let sendClock = await clock.now()
        await runtime.advance(to: sendClock.addingTimeInterval(7.5))
        await TestSupport.waitUntil {
            runtime.session.mainChat.transcript.messages.contains(where: {
                $0.role == .assistant && $0.status == .streaming
            })
        }
        let partialOptional: Message? = runtime.session.mainChat.transcript.messages.last {
            (message: Message) -> Bool in
            message.role == .assistant
        }
        let partial = try #require(partialOptional)
        #expect(partial.status == .streaming)
        #expect(partial.text.isEmpty)
        #expect(ThinkingPresentation.text(step: nil, elapsed: 7.5) == "Thinking · 7 s")
        #expect(ThinkingPresentation.text(step: nil, elapsed: 4.9) == "Thinking")
        #expect(ThinkingPresentation.text(step: "Reading the backup log", elapsed: 9) == "Reading the backup log")
        await runtime.advance(to: sendClock.addingTimeInterval(8.3))
        await TestSupport.waitUntil {
            guard let last = runtime.session.mainChat.transcript.messages.last(where: { $0.role == .assistant }) else {
                return false
            }
            return !last.text.isEmpty
        }
        let streamedOptional: Message? = runtime.session.mainChat.transcript.messages.last {
            (message: Message) -> Bool in
            message.role == .assistant
        }
        let streamed = try #require(streamedOptional)
        #expect(!streamed.text.isEmpty)
        #expect(DemoStories.backupText.hasPrefix(streamed.text))

        let seed = DemoSeed.make(scenario: .slow, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let serviceClock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: serviceClock, generation: 1)
        await serviceClock.advance(to: seed.now.addingTimeInterval(1.3))
        let beforeStream = try await service.sendMessage(
            chatId: seed.mainChat.id,
            text: "Check last night's backup",
            attachmentIds: []
        )
        var beforeIterator = beforeStream.makeAsyncIterator()
        guard let firstBefore = try await beforeIterator.next(),
              case .turnStarted(let turnBefore, _, _) = firstBefore else {
            Issue.record("Missing slow first turn")
            return
        }
        await service.advanceClock(by: 2)
        try await service.cancelTurn(id: turnBefore)
        let beforePage = try await service.messages(chatId: seed.mainChat.id, limit: 5, before: nil)
        let beforeAssistant: Message? = beforePage.messages.last {
            (message: Message) -> Bool in
            message.role == .assistant
        }
        #expect(beforeAssistant?.status == .aborted)
        #expect(beforeAssistant?.text.isEmpty == true)

        let afterStream = try await service.sendMessage(
            chatId: seed.mainChat.id,
            text: "Check last night's backup",
            attachmentIds: []
        )
        var afterIterator = afterStream.makeAsyncIterator()
        guard let firstAfter = try await afterIterator.next(),
              case .turnStarted(let turnAfter, _, _) = firstAfter else {
            Issue.record("Missing slow second turn")
            return
        }
        await service.advanceClock(by: 8.2)
        let afterPage = try await service.messages(chatId: seed.mainChat.id, limit: 5, before: nil)
        let partialAfterOptional: Message? = afterPage.messages.last {
            (message: Message) -> Bool in
            message.role == .assistant
        }
        let partialAfter = try #require(partialAfterOptional)
        #expect(partialAfter.status == .streaming)
        #expect(!partialAfter.text.isEmpty)
        #expect(DemoStories.backupText.hasPrefix(partialAfter.text))
        #expect(turnAfter != turnBefore)
        try await service.cancelTurn(id: turnAfter)
        let stoppedPage = try await service.messages(chatId: seed.mainChat.id, limit: 5, before: nil)
        let stoppedAssistantOptional: Message? = stoppedPage.messages.last {
            (message: Message) -> Bool in
            message.role == .assistant
        }
        let stoppedAssistant = try #require(stoppedAssistantOptional)
        #expect(stoppedAssistant.status == .aborted)
        #expect(stoppedAssistant.text == partialAfter.text)
    }

    @Test func scenarioOfflinePrimesCacheAndRecovers() async throws {
        let runtime = DemoRuntime(
            options: DemoOptions(appearance: .system, scenario: .offline),
            clock: DemoClock(mode: .manual(startingAt: TestSupport.defaultNow)),
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        await runtime.start()
        let onlineAfterStart = await runtime.service.isOnline()
        #expect(!onlineAfterStart)
        #expect(runtime.session.mainChat.loadState == .loaded)
        let cached = runtime.session.mainChat.transcript.messages
        #expect(!cached.isEmpty)
        await runtime.session.refresh()
        #expect(runtime.session.sideChatsProblem != nil)
        #expect(runtime.session.mainChat.transcript.messages.count == cached.count)
        runtime.session.mainChat.draftText = "Offline draft"
        runtime.session.mainChat.send()
        await TestSupport.waitUntil {
            runtime.session.mainChat.activity == .idle && runtime.session.mainChat.notice != nil
        }
        #expect(runtime.session.mainChat.draftText == "Offline draft")
        if case .notSent = runtime.session.mainChat.notice {
        } else {
            Issue.record("Expected not sent notice while offline")
        }
        await runtime.session.tasks.load()
        #expect(runtime.session.tasks.problem != nil)
        await runtime.session.pageLibrary.load()
        #expect(runtime.session.pageLibrary.problem != nil)
        await runtime.session.routines.load()
        #expect(runtime.session.routines.problem != nil)
        await runtime.connectors.load()
        #expect(runtime.connectors.loadProblem != nil)
        await runtime.workspace.memory.load()
        #expect(runtime.workspace.memory.loadProblem != nil)
        #expect(runtime.session.mainChat.draftText == "Offline draft")
        await runtime.controls.setConnectivity(.online)
        let onlineAfterControls = await runtime.service.isOnline()
        #expect(onlineAfterControls)
        await runtime.session.tasks.load()
        #expect(runtime.session.tasks.problem == nil)
        #expect(!runtime.session.tasks.tasks.isEmpty)
        await runtime.session.pageLibrary.load()
        #expect(runtime.session.pageLibrary.problem == nil)
        #expect(!runtime.session.pageLibrary.items.isEmpty)
        await runtime.session.routines.load()
        #expect(runtime.session.routines.problem == nil)
        await runtime.connectors.load()
        #expect(runtime.connectors.loadProblem == nil)
        await runtime.workspace.memory.load()
        #expect(runtime.workspace.memory.loadProblem == nil)
        runtime.session.mainChat.send()
        await TestSupport.waitUntil {
            runtime.session.mainChat.activity != .idle
        }
        await runtime.advance(by: 2)
        await TestSupport.waitUntil {
            runtime.session.mainChat.activity == .idle
        }
        let last = runtime.session.mainChat.transcript.messages.last(where: { $0.role == .assistant })
        #expect(last?.status == .complete)
        #expect(last?.text == DemoStories.fallbackText)
        #expect(runtime.session.mainChat.draftText.isEmpty)
    }

    @Test func scenarioConflictRacesPageAndDecisionAndBulkDelete() async throws {
        let runtime = DemoRuntime(
            options: DemoOptions(appearance: .system, scenario: .conflict),
            clock: DemoClock(mode: .manual(startingAt: TestSupport.defaultNow)),
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        await runtime.start()
        await runtime.session.pageLibrary.loadDetail(id: DemoSeed.handoverPageID)
        let record = try #require(runtime.session.pageLibrary.detail)
        let editor = runtime.session.pageEditor
        editor.begin(record)
        editor.content = editor.content + "\nMine."
        let firstSave = await editor.save()
        #expect(!firstSave)
        #expect(editor.conflict?.latest.item.version == 4)
        let keptMine = await editor.keepMine()
        #expect(keptMine)
        let keptPage = try await runtime.service.getPage(id: DemoSeed.handoverPageID)
        #expect(keptPage.item.version == 5)

        await runtime.session.approvals.load()
        let mailOptional: Approval? = runtime.session.approvals.pending.first {
            (approval: Approval) -> Bool in
            approval.id == DemoSeed.mailApprovalID
        }
        let mail = try #require(mailOptional)
        let controller = runtime.decisions
        let task = Task { @MainActor in
            await controller.submit(mail, approve: true)
        }
        await TestSupport.waitUntil {
            await runtime.service.pendingValidationCount() == 1
        }
        await runtime.service.simulateOtherDeviceDecision(id: mail.id)
        await runtime.advance(by: 0.3)
        let result = await task.value
        if case .alreadyAnswered = result {
        } else {
            Issue.record("Expected raced decision result")
        }
        #expect(runtime.feedbackCount == 0)
        #expect(controller.isAnsweredElsewhere(mail.id))
        #expect(controller.outcomeText(for: mail.id) == "Done")
        do {
            try await runtime.service.deleteTask(id: "t-done-20")
            Issue.record("Conflict delete should fail")
        } catch let error as TapsClientError {
            if case .server(status: 500, code: "server_error", message: "One task could not be deleted.") = error {
            } else {
                Issue.record("Unexpected delete error")
            }
        }
    }

    @Test func scenarioExpiredQuestionDisablesAndShowsOutcome() async throws {
        let runtime = DemoRuntime(
            options: DemoOptions(appearance: .system, scenario: .expired),
            clock: DemoClock(mode: .manual(startingAt: TestSupport.defaultNow)),
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        await runtime.start()
        await runtime.session.approvals.load()
        let mailOptional: Approval? = runtime.session.approvals.pending.first {
            (approval: Approval) -> Bool in
            approval.id == DemoSeed.mailApprovalID
        }
        let mail = try #require(mailOptional)
        #expect(mail.createdAt == mail.expiresAt.addingTimeInterval(-24 * 60 * 60))
        #expect(abs(mail.expiresAt.timeIntervalSince(TestSupport.defaultNow) - 3) < 0.001)
        await runtime.advance(by: 3.2)
        let expiredApproval = try #require(await runtime.service.approval(id: mail.id))
        #expect(expiredApproval.status == .expired)
        #expect(expiredApproval.execution == .none)
        let controller = runtime.decisions
        controller.apply(await TestSupport.reconcile(service: runtime.service, id: mail.id))
        #expect(controller.outcomeText(for: mail.id) == "No answer in 24 hours. Nothing was done.")
        #expect(!controller.canConfirm(expiredApproval))
        let submit = await controller.submit(expiredApproval, approve: true)
        #expect(submit == .expired)
        await runtime.session.approvals.load()
        let hasExpiredPendingApproval: Bool = runtime.session.approvals.pending.contains {
            (approval: Approval) -> Bool in
            approval.id == mail.id
        }
        #expect(!hasExpiredPendingApproval)
        await runtime.session.tasks.load()
        #expect(runtime.session.tasks.task(id: DemoSeed.reportTaskID)?.status == .canceled)
        let canceledTask = try await runtime.service.getTask(id: DemoSeed.reportTaskID)
        #expect(canceledTask.task.item.status == .canceled)
    }

    @Test func scenarioUnknownResultPersistsWithoutRepeat() async throws {
        let runtime = DemoRuntime(
            options: DemoOptions(appearance: .system, scenario: .unknownResult),
            clock: DemoClock(mode: .manual(startingAt: TestSupport.defaultNow)),
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        await runtime.start()
        let answerTask = Task { @MainActor in
            try await runtime.service.answerApproval(
                id: DemoSeed.mailApprovalID,
                .approve(optionId: nil)
            )
        }
        await TestSupport.waitUntil {
            await runtime.service.pendingValidationCount() == 1
        }
        await runtime.advance(by: 0.3)
        let accepted = try await answerTask.value
        #expect(accepted.status == .approved)
        #expect(accepted.execution == .ready)
        await runtime.advance(by: 2)
        let runningApproval = await runtime.service.approval(id: DemoSeed.mailApprovalID)
        #expect(runningApproval?.execution == .running)
        await runtime.advance(by: 4)
        let unknown = try #require(await runtime.service.approval(id: DemoSeed.mailApprovalID))
        #expect(unknown.status == .approved)
        #expect(unknown.execution == .unknown)
        let firstUnknownOutcome = await runtime.service.outcome(for: DemoSeed.mailApprovalID)
        #expect(firstUnknownOutcome == .unknown)
        let unknownTask = try await runtime.service.getTask(id: DemoSeed.reportTaskID)
        #expect(unknownTask.task.item.status == .unknown)
        #expect(unknownTask.task.item.status != .completed)
        await runtime.service.setOnline(false)
        await runtime.service.setOnline(true)
        await runtime.reconcileOnForeground()
        let afterReconnect = try #require(await runtime.service.approval(id: DemoSeed.mailApprovalID))
        #expect(afterReconnect.execution == .unknown)
        let afterReconnectOutcome = await runtime.service.outcome(for: DemoSeed.mailApprovalID)
        #expect(afterReconnectOutcome == .unknown)
        #expect(afterReconnect.taskId == unknown.taskId)
        let pending = try await runtime.service.listApprovals(
            botId: DemoSeed.botID,
            status: .pending,
            limit: 20
        )
        let hasPendingMailApproval: Bool = pending.contains { (approval: Approval) -> Bool in
            approval.id == DemoSeed.mailApprovalID
        }
        #expect(!hasPendingMailApproval)
        let search = try await runtime.service.search(
            query: "Report sent",
            types: [.task],
            limit: 20,
            adminToken: nil
        )
        #expect(search.results.isEmpty)
        do {
            let text = DecisionPresentation.text(for: .unknown)
            #expect(text == "May not have worked. Check before you try again.")
        }
        await runtime.syncProjection()
        let shownUnknown = try #require(await runtime.service.approval(id: DemoSeed.mailApprovalID))
        runtime.decisions.apply(await TestSupport.reconcile(
            service: runtime.service,
            id: DemoSeed.mailApprovalID
        ))
        #expect(runtime.decisions.outcomeText(for: shownUnknown) == "May not have worked. Check before you try again.")
        #expect(runtime.decisions.outcomeText(for: shownUnknown) != "Done")
        let activityTask = try #require(runtime.workspace.activity.task(id: DemoSeed.reportTaskID))
        #expect(runtime.workspace.activity.workPresentation(for: activityTask).text == "Status unknown")
        #expect(runtime.workspace.activity.workPresentation(for: activityTask).text != "Done")
        let taskCountBefore = try await runtime.service.listTasks(
            botId: DemoSeed.botID,
            status: nil,
            limit: 200
        ).count
        await runtime.advance(by: 20)
        await runtime.syncProjection()
        let taskCountAfter = try await runtime.service.listTasks(
            botId: DemoSeed.botID,
            status: nil,
            limit: 200
        ).count
        #expect(taskCountAfter == taskCountBefore)
        let stillUnknown = try #require(await runtime.service.approval(id: DemoSeed.mailApprovalID))
        #expect(stillUnknown.execution == .unknown)
        #expect(await runtime.service.outcome(for: DemoSeed.mailApprovalID) == .unknown)
    }

    @Test func scenarioMemoryLockedHidesUntilSampleAccess() async throws {
        let runtime = DemoRuntime(
            options: DemoOptions(appearance: .system, scenario: .memoryLocked),
            clock: DemoClock(mode: .manual(startingAt: TestSupport.defaultNow)),
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        await runtime.start()
        await runtime.workspace.memory.load()
        #expect(runtime.memoryStore.loadProblem == .locked)
        #expect(runtime.workspace.memory.loadProblem == .locked)
        #expect(runtime.memoryStore.needsSampleAccess)
        #expect(runtime.memoryStore.toCheck.isEmpty)
        #expect(runtime.memoryStore.confirmed.isEmpty)
        #expect(runtime.memoryStore.memory(id: DemoSeed.retentionMemoryID) == nil)
        let hidden = try await runtime.service.search(
            query: "daily",
            types: [.memory],
            limit: 20,
            adminToken: nil
        )
        #expect(hidden.results.isEmpty)
        await runtime.workspace.memory.useSampleAccess()
        #expect(runtime.memoryStore.loadProblem == nil)
        #expect(!runtime.memoryStore.needsSampleAccess)
        #expect(runtime.memoryStore.hasLoaded)
        let hasVisibleCheckMemory: Bool = runtime.memoryStore.toCheck.contains {
            (item: MemoryItem) -> Bool in
            item.id == DemoSeed.retentionMemoryID
        }
        #expect(hasVisibleCheckMemory)
        let visible = try await runtime.service.search(
            query: "daily",
            types: [.memory],
            limit: 20,
            adminToken: nil
        )
        let hasVisibleSearchMemory: Bool = visible.results.contains {
            (result: SearchResult) -> Bool in
            result.memoryId == DemoSeed.retentionMemoryID
        }
        #expect(hasVisibleSearchMemory)
    }

    @Test func scenarioLongTextHasLongTitlesRTLDraftChoicesFactsAndMemories() async throws {
        let runtime = DemoRuntime(
            options: DemoOptions(appearance: .system, scenario: .longText),
            clock: DemoClock(mode: .manual(startingAt: TestSupport.defaultNow)),
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        await runtime.start()
        #expect(runtime.session.mainChat.draftText.split(separator: "\n").count == 40)
        let sideTitle = try #require(runtime.session.sideChats.first?.title)
        #expect(sideTitle.count > 40)
        let hasArabicMessage: Bool = runtime.session.mainChat.transcript.messages.contains {
            (message: Message) -> Bool in
            message.text.contains("يرجى التحقق")
        }
        #expect(hasArabicMessage)
        #expect(runtime.seed.memories.count == 205)
        #expect(DemoSamples.oversizedFile().data.count > AttachmentDraft.maxBytes)
        runtime.session.mainChat.draftText = DemoStories.chooseRetentionPrompt
        runtime.session.mainChat.send()
        await TestSupport.waitUntil {
            runtime.session.mainChat.activity != .idle
        }
        await runtime.advance(by: 2)
        await runtime.session.approvals.load()
        let afterRetention = try await runtime.service.listApprovals(
            botId: DemoSeed.botID,
            status: .pending,
            limit: 20
        )
        let retentionOptional: Approval? = afterRetention.first {
            (approval: Approval) -> Bool in
            approval.kind == .choice
        }
        let retention = try #require(retentionOptional)
        let hasRetentionPending: Bool = runtime.session.approvals.pending.contains {
            (approval: Approval) -> Bool in
            approval.id == retention.id
        }
        #expect(hasRetentionPending)
        #expect(retention.options.count == 6)
        #expect(retention.recommendedOptionId == DemoStories.retentionRecommendedID)
        #expect(retention.selectedOptionId == nil)
        _ = try await runtime.service.sendMessage(
            chatId: DemoSeed.mainChatID,
            text: DemoStories.reviewReportPrompt,
            attachmentIds: []
        )
        await runtime.advance(by: 2)
        let afterReport = try await runtime.service.listApprovals(
            botId: DemoSeed.botID,
            status: .pending,
            limit: 20
        )
        let reportOptional: Approval? = afterReport.first { (approval: Approval) -> Bool in
            approval.kind == .action && approval.factsCut
        }
        let report = try #require(reportOptional)
        let fullFacts = try await runtime.service.fullFacts(id: report.id)
        #expect(fullFacts.count == 3)
        let bodyFactOptional: ApprovalFact? = fullFacts.first { (fact: ApprovalFact) -> Bool in
            fact.label == "Body"
        }
        let bodyValueOptional: String? = bodyFactOptional?.value
        let body = try #require(bodyValueOptional)
        #expect(body.count > 100)
        #expect(body.contains("Überblick"))
        #expect(body.contains("تفاصيل"))
        let older = try await runtime.service.search(
            query: "lantern",
            types: [.memory],
            limit: 20,
            adminToken: nil
        )
        let hasOlderNote: Bool = older.results.contains { (result: SearchResult) -> Bool in
            result.memoryId == "m-note-000"
        }
        #expect(hasOlderNote)
    }

    @Test func resetWhilePendingLeavesNoStaleMutations() async throws {
        let runtime = DemoRuntime(
            options: DemoOptions(appearance: .dark, scenario: .standard),
            clock: DemoClock(mode: .manual(startingAt: TestSupport.defaultNow)),
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        await runtime.start()
        let oldService = runtime.service
        let oldClock = runtime.clock
        let oldSession = runtime.session
        let oldGeneration = runtime.generation
        let oldApprovalTask = Task { @MainActor in
            try await oldService.answerApproval(
                id: DemoSeed.mailApprovalID,
                .approve(optionId: nil)
            )
        }
        await TestSupport.waitUntil {
            await oldService.pendingValidationCount() == 1
        }
        runtime.session.mainChat.draftText = "Compare storage while resetting"
        runtime.session.mainChat.send()
        await TestSupport.waitUntil {
            runtime.session.mainChat.activity == .answering
        }
        await runtime.advance(by: 0.21)
        let oldTasksBefore = try await oldService.listTasks(botId: DemoSeed.botID, status: nil, limit: 200)
        let hasOldNewTask: Bool = oldTasksBefore.contains { (task: TaskListItem) -> Bool in
            task.id == "t-new-1"
        }
        #expect(hasOldNewTask)

        await runtime.reset(to: .standard)
        #expect(runtime.generation == oldGeneration + 1)
        #expect(ObjectIdentifier(runtime.service) != ObjectIdentifier(oldService))
        #expect(ObjectIdentifier(runtime.session) != ObjectIdentifier(oldSession))
        #expect(ObjectIdentifier(runtime.clock) != ObjectIdentifier(oldClock))
        do {
            _ = try await oldApprovalTask.value
            Issue.record("Old validation should be cancelled")
        } catch is CancellationError {
        } catch {
            Issue.record("Unexpected old validation error")
        }
        let newPendingValidations = await runtime.service.pendingValidationCount()
        #expect(newPendingValidations == 0)
        let newApprovalStatus = await runtime.service.approval(id: DemoSeed.mailApprovalID)?.status
        #expect(newApprovalStatus == .pending)
        let newReceipt = await runtime.service.receipt(for: DemoSeed.mailApprovalID)
        #expect(newReceipt == nil)
        #expect(runtime.feedbackCount == 0)
        #expect(runtime.session.mainChat.draftText.isEmpty)
        let newMessages = runtime.session.mainChat.transcript.messages
        let hasResetDraftMessage: Bool = newMessages.contains { (message: Message) -> Bool in
            message.text == "Compare storage while resetting"
        }
        #expect(!hasResetDraftMessage)
        let newTasksBefore = try await runtime.service.listTasks(botId: DemoSeed.botID, status: nil, limit: 200)
        let hasResetTask: Bool = newTasksBefore.contains { (task: TaskListItem) -> Bool in
            task.id == "t-new-1"
        }
        #expect(!hasResetTask)
        #expect(runtime.appearance == .dark)
        await oldClock.advance(to: TestSupport.defaultNow.addingTimeInterval(20))
        for _ in 0..<30 {
            await Task.yield()
        }
        await runtime.syncProjection()
        let newTasksAfter = try await runtime.service.listTasks(botId: DemoSeed.botID, status: nil, limit: 200)
        #expect(newTasksAfter.map(\.id).sorted() == newTasksBefore.map(\.id).sorted())
        #expect(runtime.session.mainChat.transcript.messages.count == newMessages.count)
        let hasResetMessageAfterSync: Bool = runtime.session.mainChat.transcript.messages.contains {
            (message: Message) -> Bool in
            message.text == "Compare storage while resetting"
        }
        #expect(!hasResetMessageAfterSync)
        #expect(runtime.generation == oldGeneration + 1)
    }

    @Test func demoControlsDiscloseScriptedPartsAndConfirmReset() async throws {
        let runtime = DemoRuntime(
            options: DemoOptions(appearance: .dark, scenario: .standard),
            clock: DemoClock(mode: .manual(startingAt: TestSupport.defaultNow)),
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        await runtime.start()
        #expect(runtime.controls.note == "Demo only. Nothing leaves this device.")
        #expect(runtime.controls.scenarioChoices.map(\.rawValue) == DemoScenario.allCases.map(\.rawValue))
        #expect(runtime.controls.explanation.contains("Answers are scripted"))
        #expect(runtime.controls.explanation.contains("Step text"))
        #expect(runtime.controls.explanation.contains("decisions"))
        #expect(runtime.controls.explanation.contains("Background tasks"))
        #expect(runtime.controls.explanation.contains("Sample pictures"))
        #expect(runtime.controls.explanation.contains("Connection changes"))
        #expect(runtime.controls.explanation.contains("Previews"))
        #expect(runtime.controls.explanation.contains("Flick's look is stored only on this device."))
        #expect(!runtime.controls.hasEdits)
        await runtime.controls.startAgain()
        #expect(!runtime.controls.isConfirmingReset)
        #expect(runtime.generation == 2)
        runtime.session.mainChat.draftText = "Unsaved draft"
        #expect(runtime.controls.hasEdits)
        await runtime.controls.startAgain()
        #expect(runtime.controls.isConfirmingReset)
        await runtime.controls.confirmStartAgain()
        #expect(!runtime.controls.isConfirmingReset)
        #expect(runtime.generation == 3)
        #expect(runtime.session.mainChat.draftText.isEmpty)
        await runtime.controls.selectScenario(.empty)
        #expect(runtime.controls.scenario == .empty)
        #expect(runtime.scenario == .empty)
    }

    @Test func resetWhileStreamingAndSheetOpenIsClean() async throws {
        let runtime = DemoRuntime(
            options: DemoOptions(appearance: .dark, scenario: .standard),
            clock: DemoClock(mode: .manual(startingAt: TestSupport.defaultNow)),
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        await runtime.start()
        let oldWorkspace = runtime.workspace
        let oldClock = runtime.clock
        let oldGeneration = runtime.generation
        runtime.session.mainChat.draftText = "Check last night's backup"
        runtime.session.mainChat.send()
        await TestSupport.waitUntil {
            runtime.session.mainChat.activity == .answering
        }
        await runtime.advance(by: 0.21)
        runtime.workspace.router.presentSheet(.settings)
        #expect(runtime.workspace.router.hasSheet)
        #expect(!runtime.workspace.dirtyForms.hasDirtyForm(scope: .main))
        await runtime.controls.selectScenario(.empty)
        #expect(!runtime.controls.isConfirmingReset)
        #expect(runtime.generation == oldGeneration + 1)
        #expect(runtime.scenario == .empty)
        #expect(oldWorkspace.isRetired)
        #expect(!runtime.workspace.router.hasSheet)
        #expect(runtime.workspace.activity.announcements.isEmpty)
        #expect(runtime.session.mainChat.transcript.messages.isEmpty)
        await oldClock.advance(by: 30)
        for _ in 0..<30 {
            await Task.yield()
        }
        await runtime.syncProjection()
        #expect(runtime.session.mainChat.transcript.messages.isEmpty)
        #expect(!runtime.workspace.router.hasSheet)
        #expect(runtime.workspace.activity.announcements.isEmpty)
        #expect(runtime.feedbackCount == 0)
        let tasks = try await runtime.service.listTasks(
            botId: DemoSeed.botID,
            status: nil,
            limit: 200
        )
        #expect(tasks.isEmpty)
    }

    @Test func dirtyFormAsksFirstAndScenarioSwitchClearsSheetAndForm() async throws {
        let runtime = DemoRuntime(
            options: DemoOptions(appearance: .light, scenario: .standard),
            clock: DemoClock(mode: .manual(startingAt: TestSupport.defaultNow)),
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        await runtime.start()
        let oldWorkspace = runtime.workspace
        let oldGeneration = runtime.generation
        runtime.workspace.router.presentSheet(.newTask)
        var dirty = true
        let registration = DirtyFormRegistration(
            id: "trip-dirty-form",
            name: "New page",
            scope: .main,
            isDirty: { dirty },
            canSave: { true },
            save: {
                dirty = false
                return true
            },
            discard: {
                dirty = false
            },
            finish: {}
        )
        oldWorkspace.dirtyForms.register(registration)
        oldWorkspace.dirtyForms.refresh()
        #expect(runtime.controls.hasEdits)
        await runtime.controls.selectScenario(.empty)
        #expect(runtime.controls.isConfirmingReset)
        #expect(runtime.controls.pendingScenario == .empty)
        #expect(runtime.generation == oldGeneration)
        #expect(runtime.workspace.router.hasSheet)
        runtime.controls.cancelStartAgain()
        #expect(!runtime.controls.isConfirmingReset)
        #expect(runtime.controls.pendingScenario == nil)
        #expect(runtime.generation == oldGeneration)
        #expect(runtime.workspace.router.hasSheet)
        #expect(oldWorkspace.dirtyForms.hasDirtyForm(scope: .main))
        await runtime.controls.selectScenario(.empty)
        await runtime.controls.confirmStartAgain()
        #expect(runtime.generation == oldGeneration + 1)
        #expect(runtime.scenario == .empty)
        #expect(oldWorkspace.isRetired)
        #expect(!runtime.workspace.router.hasSheet)
        #expect(runtime.workspace.dirtyForms.dirtyRegistrations.isEmpty)
        #expect(!runtime.workspace.dirtyForms.hasDirtyForm(scope: .main))
        #expect(runtime.workspace.activity.announcements.isEmpty)
    }

    @Test func sourceGuardAgainstProductionAndExternalAccess() throws {
        #if !os(iOS)
        let testFile = URL(fileURLWithPath: #filePath)
        let appleDir = testFile.deletingLastPathComponent().deletingLastPathComponent()
        let fileManager = FileManager.default
        var files: [(relative: String, url: URL)] = []
        var countsByRoot: [String: Int] = [:]
        for root in ["Interface", "Demo"] {
            let rootURL = appleDir.appendingPathComponent(root, isDirectory: true)
            guard let enumerator = fileManager.enumerator(at: rootURL, includingPropertiesForKeys: nil) else {
                Issue.record("Could not enumerate \(root)")
                continue
            }
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                let relative = url.path.replacingOccurrences(of: appleDir.path + "/", with: "")
                files.append((relative, url))
                countsByRoot[root, default: 0] += 1
            }
        }
        #expect(!files.isEmpty)
        #expect((countsByRoot["Interface"] ?? 0) > 0)
        #expect((countsByRoot["Demo"] ?? 0) > 0)
        let forbidden: [(String, String)] = [
            ("AppModel", #"\bAppModel\b"#),
            ("SettingsModel", #"\bSettingsModel\b"#),
            ("TapsApp", #"\bTapsApp\b"#),
            ("URLSession", #"\bURLSession\b"#),
            ("URLSessionTransport", #"\bURLSessionTransport\b"#),
            ("TapsClient", #"\bTapsClient\("#),
            ("Keychain", #"KeychainAdminTokenStore"#),
            ("openURL", #"UIApplication\.shared\.open"#),
            ("camera", #"AVCapture|AVFoundation|UIImagePickerController"#),
            ("photos", #"PHPicker|PhotosUI|PHPhotoLibrary|NSPhotoLibrary"#),
            ("files", #"UIDocumentPicker|FileManager|Data\(contentsOf:|\.write\(to:"#),
            ("network", #"URLSession|NWConnection|Network\.framework|CFStream"#),
        ]
        let urlRegex = try NSRegularExpression(pattern: #"https?://[^"\s)]+"#)
        var violations: [String] = []
        for file in files {
            let content = try String(contentsOf: file.url, encoding: .utf8)
            let full = NSRange(content.startIndex..., in: content)
            for (name, pattern) in forbidden {
                guard let regex = try? NSRegularExpression(pattern: pattern) else {
                    continue
                }
                for match in regex.matches(in: content, range: full) {
                    let line = lineNumber(in: content, at: match.range.location)
                    violations.append("\(file.relative):\(line) \(name)")
                }
            }
            if file.relative != "Demo/Runtime/DemoOptions.swift" {
                let defaults = try NSRegularExpression(pattern: #"\bUserDefaults\b"#)
                for match in defaults.matches(in: content, range: full) {
                    let line = lineNumber(in: content, at: match.range.location)
                    violations.append("\(file.relative):\(line) UserDefaults")
                }
            }
            for match in urlRegex.matches(in: content, range: full) {
                guard let range = Range(match.range, in: content) else {
                    continue
                }
                let raw = String(content[range])
                let host = URL(string: raw)?.host ?? ""
                if !host.hasSuffix(".invalid") {
                    let line = lineNumber(in: content, at: match.range.location)
                    violations.append("\(file.relative):\(line) url")
                }
            }
            let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
            var guardedPlatform = false
            var guardStack: [Bool] = []
            for (index, line) in lines.enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("#if ") {
                    if trimmed.contains("os(iOS)") || trimmed.contains("os(macOS)") {
                        guardStack.append(true)
                    } else {
                        guardStack.append(false)
                    }
                    guardedPlatform = guardStack.contains(true)
                } else if trimmed.hasPrefix("#else") {
                    if let last = guardStack.indices.last {
                        guardStack[last] = false
                    }
                    guardedPlatform = guardStack.contains(true)
                } else if trimmed.hasPrefix("#endif") {
                    if !guardStack.isEmpty {
                        guardStack.removeLast()
                    }
                    guardedPlatform = guardStack.contains(true)
                } else if trimmed == "import UIKit" || trimmed == "import AppKit" {
                    if !guardedPlatform {
                        violations.append("\(file.relative):\(index + 1) platform-import")
                    }
                }
            }
        }
        for violation in violations {
            Issue.record("\(violation)")
        }
        #expect(violations.isEmpty)
        #endif
    }

    private func lineNumber(in content: String, at location: Int) -> Int {
        guard let index = content.utf16.index(
            content.utf16.startIndex,
            offsetBy: location,
            limitedBy: content.utf16.endIndex
        ) else {
            return 1
        }
        return content[..<index].reduce(1) { count, character in
            character == "\n" ? count + 1 : count
        }
    }
}

enum LayoutCheck {
    static func pageCornerRadius(hasHomeIndicator: Bool) -> CGFloat {
        GeometryTokens.drawerCornerRadius(hasHomeIndicator: hasHomeIndicator)
    }
}

@MainActor
final class TestCounter {
    var value = 0
}

@MainActor
final class TestNowBox {
    var value: Date

    init(_ value: Date) {
        self.value = value
    }
}

@MainActor
enum TestSupport {
    static let defaultNow = Date(timeIntervalSince1970: 1_800_000_000)
    static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    static func waitUntil(
        _ condition: @escaping @MainActor () async -> Bool
    ) async {
        for _ in 0..<6000 {
            if await condition() {
                return
            }
            await Task.yield()
        }
    }

    static func reconcile(
        service: DemoService,
        id: String
    ) async -> DecisionReconciliation {
        let approval = await service.approval(id: id)
        let receipt = await service.receipt(for: id)
        let outcome = await service.outcome(for: id)
        return DecisionReconciliation(
            approvalId: id,
            approval: approval,
            receipt: receipt,
            outcome: outcome,
            answeredElsewhere: receipt?.answeredElsewhere ?? false,
            missing: approval == nil
        )
    }

    static func makeDecisionController(
        service: DemoService,
        approvals: ApprovalsModel,
        feedback: TestCounter,
        now: TestNowBox
    ) -> DecisionController {
        DecisionController(
            dependencies: DecisionDependencies(
                answer: { approval, answer in
                    await approvals.answer(approval, with: answer)
                },
                loadFullFacts: { id in
                    try await service.fullFacts(id: id)
                },
                reconcile: { id in
                    await reconcile(service: service, id: id)
                },
                receipt: { id in
                    await service.receipt(for: id)
                },
                feedback: {
                    feedback.value += 1
                },
                now: {
                    now.value
                }
            )
        )
    }
}
