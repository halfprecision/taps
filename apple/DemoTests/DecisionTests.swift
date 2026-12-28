import Foundation
import Testing
import TapsCore

@Suite("Decisions")
@MainActor
struct DecisionTests {
    private func makeApproval(
        id: String = "q-test",
        kind: ApprovalKind = .action,
        title: String = "Send mail?",
        facts: [ApprovalFact] = [],
        factsCut: Bool = false,
        actionLabel: String = "Send",
        risk: ApprovalRisk = .normal,
        options: [ApprovalOption] = [],
        recommendedOptionId: String? = nil,
        selectedOptionId: String? = nil,
        status: ApprovalStatus = .pending,
        execution: ApprovalExecution = .none,
        chatId: String? = "c-main",
        taskId: String? = nil,
        connectorName: String? = "Team mail",
        createdAt: Date = Date(timeIntervalSince1970: 1_000),
        expiresAt: Date = Date(timeIntervalSince1970: 100_000)
    ) -> Approval {
        Approval(
            id: id,
            botId: DemoSeed.botID,
            chatId: chatId,
            taskId: taskId,
            kind: kind,
            title: title,
            detail: "Detail",
            facts: facts,
            factsCut: factsCut,
            connectorId: connectorName == nil ? nil : "team-mail",
            connectorName: connectorName,
            toolName: "send_mail",
            actionLabel: actionLabel,
            risk: risk,
            options: options,
            recommendedOptionId: recommendedOptionId,
            selectedOptionId: selectedOptionId,
            status: status,
            execution: execution,
            createdAt: createdAt,
            expiresAt: expiresAt,
            answeredAt: nil
        )
    }

    private func withStatus(
        _ approval: Approval,
        status: ApprovalStatus,
        execution: ApprovalExecution,
        selectedOptionId: String? = nil
    ) -> Approval {
        Approval(
            id: approval.id,
            botId: approval.botId,
            chatId: approval.chatId,
            taskId: approval.taskId,
            kind: approval.kind,
            title: approval.title,
            detail: approval.detail,
            facts: approval.facts,
            factsCut: approval.factsCut,
            connectorId: approval.connectorId,
            connectorName: approval.connectorName,
            toolName: approval.toolName,
            actionLabel: approval.actionLabel,
            risk: approval.risk,
            options: approval.options,
            recommendedOptionId: approval.recommendedOptionId,
            selectedOptionId: selectedOptionId ?? approval.selectedOptionId,
            status: status,
            execution: execution,
            createdAt: approval.createdAt,
            expiresAt: approval.expiresAt,
            answeredAt: approval.answeredAt
        )
    }

    @Test func decisionVersusExecutionTable() {
        let action = makeApproval()
        #expect(DecisionPresentation.outcome(for: action) == nil)
        let ready = withStatus(action, status: .approved, execution: .ready)
        #expect(DecisionPresentation.outcome(for: ready) == .approvedReady)
        #expect(DecisionPresentation.text(for: .approvedReady) == "Approved. Not done yet.")
        let running = withStatus(action, status: .approved, execution: .running)
        #expect(DecisionPresentation.outcome(for: running) == .approvedRunning)
        #expect(DecisionPresentation.text(for: .approvedRunning) == "Approved. Running.")
        let succeeded = withStatus(action, status: .approved, execution: .succeeded)
        #expect(DecisionPresentation.outcome(for: succeeded) == .succeeded)
        #expect(DecisionPresentation.text(for: .succeeded) == "Done")
        let failed = withStatus(action, status: .approved, execution: .failed)
        #expect(DecisionPresentation.outcome(for: failed) == .failed)
        #expect(DecisionPresentation.text(for: .failed) == "Approved, but it failed")
        let skipped = withStatus(action, status: .approved, execution: .skipped)
        #expect(DecisionPresentation.outcome(for: skipped) == .skipped)
        #expect(DecisionPresentation.text(for: .skipped) == "Approved, but not done")
        let unknown = withStatus(action, status: .approved, execution: .unknown)
        #expect(DecisionPresentation.outcome(for: unknown) == .unknown)
        #expect(DecisionPresentation.text(for: .unknown) == "May not have worked. Check before you try again.")
        let none = withStatus(action, status: .approved, execution: .none)
        #expect(DecisionPresentation.outcome(for: none) == .approvedReady)
        let denied = withStatus(action, status: .denied, execution: .none)
        #expect(DecisionPresentation.outcome(for: denied) == .denied)
        #expect(DecisionPresentation.text(for: .denied) == "You said no")
        #expect(DecisionPresentation.text(for: .denied, answeredElsewhere: true) == "Denied")
        let expired = withStatus(action, status: .expired, execution: .none)
        #expect(DecisionPresentation.outcome(for: expired) == .expired)
        #expect(DecisionPresentation.text(for: .expired) == "No answer in 24 hours. Nothing was done.")
        let canceled = withStatus(action, status: .canceled, execution: .none)
        #expect(DecisionPresentation.outcome(for: canceled) == .canceled)
        #expect(DecisionPresentation.text(for: .canceled) == "No longer needed")
        let unknownStatus = withStatus(action, status: .unknown, execution: .none)
        #expect(DecisionPresentation.outcome(for: unknownStatus) == .unknown)

        let options = [
            ApprovalOption(id: "a", label: "Keep 14 days", detail: ""),
            ApprovalOption(id: "b", label: "Keep 30 days", detail: ""),
        ]
        let choice = makeApproval(
            kind: .choice,
            title: "Choose",
            actionLabel: "Choose",
            risk: .normal,
            options: options,
            recommendedOptionId: "b"
        )
        let choiceApproved = withStatus(
            choice,
            status: .approved,
            execution: .none,
            selectedOptionId: "a"
        )
        #expect(DecisionPresentation.outcome(for: choiceApproved) == .choice(optionId: "a", label: "Keep 14 days"))
        #expect(DecisionPresentation.text(for: .choice(optionId: "a", label: "Keep 14 days")) == "You chose “Keep 14 days”")
        let answeredElsewhereChoiceText: String = DecisionPresentation.text(
            for: .choice(optionId: "a", label: "Keep 14 days"),
            answeredElsewhere: true
        )
        #expect(answeredElsewhereChoiceText == "Chose “Keep 14 days”")
        let presentation = DecisionPresentation(approval: makeApproval(risk: .permanent))
        #expect(presentation.serviceText == "Uses Team mail.")
        #expect(presentation.consequenceText == "This can't be undone.")
        #expect(presentation.footnote == "Uses Team mail. This can't be undone.")
        #expect(presentation.confirmLabel == "Send")
        #expect(presentation.declineLabel == "Don't send")
        #expect(presentation.isDestructive == false)
        let choicePresentation = DecisionPresentation(approval: choice)
        #expect(choicePresentation.confirmLabel == "Choose")
        #expect(choicePresentation.declineLabel == "None of these")
        #expect(choicePresentation.recommendedOptionId == "b")
    }

    @Test func destructiveVerbsAndSendStaysInk() {
        for verb in [
            "Delete",
            "Remove",
            "Destroy",
            "Drop",
            "Purge",
            "Erase",
            "Wipe",
            "Revoke",
        ] {
            #expect(DecisionPresentation.destructiveActionLabel("\(verb) the backup"))
            #expect(DecisionPresentation.destructiveActionLabel("\(verb.lowercased()) file"))
            #expect(DecisionPresentation(approval: makeApproval(actionLabel: "\(verb) it")).isDestructive)
        }
        #expect(!DecisionPresentation.destructiveActionLabel("Send mail"))
        #expect(!DecisionPresentation.destructiveActionLabel("Undelete the note"))
        #expect(!DecisionPresentation.destructiveActionLabel("Keep it"))
        #expect(!DecisionPresentation.destructiveActionLabel(""))
        #expect(DecisionPresentation(approval: makeApproval(actionLabel: "Send mail")).isDestructive == false)
        #expect(DecisionPresentation(approval: makeApproval(actionLabel: "Delete task")).isDestructive)
    }

    @Test func optionsTwoAndSixAndUnsupportedStates() async {
        let two = makeApproval(
            kind: .choice,
            actionLabel: "Choose",
            risk: .normal,
            options: [
                ApprovalOption(id: "a", label: "One", detail: ""),
                ApprovalOption(id: "b", label: "Two", detail: ""),
            ],
            recommendedOptionId: "b"
        )
        let six = makeApproval(
            kind: .choice,
            actionLabel: "Choose",
            risk: .normal,
            options: (0..<6).map { ApprovalOption(id: "o\($0)", label: "Option \($0)", detail: "") },
            recommendedOptionId: "o4"
        )
        #expect(DecisionPresentation.support(for: two) == .supported)
        #expect(DecisionPresentation.support(for: six) == .supported)
        let one = makeApproval(
            kind: .choice,
            actionLabel: "Choose",
            risk: .normal,
            options: [ApprovalOption(id: "a", label: "One", detail: "")]
        )
        #expect(DecisionPresentation.support(for: one) != .supported)
        let seven = makeApproval(
            kind: .choice,
            actionLabel: "Choose",
            risk: .normal,
            options: (0..<7).map { ApprovalOption(id: "o\($0)", label: "Option \($0)", detail: "") }
        )
        #expect(DecisionPresentation.support(for: seven) != .supported)
        let unknownKindSupport: DecisionSupport = DecisionPresentation.support(
            for: makeApproval(kind: .unknown, risk: .normal)
        )
        #expect(unknownKindSupport != .supported)
        let unknownRiskSupport: DecisionSupport = DecisionPresentation.support(
            for: makeApproval(kind: .action, risk: .unknown)
        )
        #expect(unknownRiskSupport != .supported)
        let counter = TestCounter()
        let answerCalls = TestCounter()
        let controller = DecisionController(
            dependencies: DecisionDependencies(
                answer: { _, _ in
                    answerCalls.value += 1
                },
                loadFullFacts: { _ in [] },
                reconcile: { id in DecisionReconciliation(approvalId: id, approval: two) },
                receipt: { _ in nil },
                feedback: { counter.value += 1 },
                now: { Date(timeIntervalSince1970: 1_500) }
            )
        )
        #expect(!controller.canConfirm(two))
        #expect(controller.selectedOption(for: two.id) == nil)
        #expect(!controller.canConfirm(six))
        #expect(controller.select(optionId: "missing", for: two) == false)
        #expect(controller.select(optionId: "b", for: two))
        #expect(controller.selectedOption(for: two.id) == "b")
        #expect(controller.canConfirm(two))
        #expect(controller.select(optionId: "o5", for: six))
        #expect(controller.canConfirm(six))
        #expect(!controller.canDeny(makeApproval(kind: .unknown, risk: .normal)))
        let unsupportedResult = await controller.submit(
            makeApproval(kind: .unknown, risk: .normal),
            approve: true
        )
        #expect(unsupportedResult == .unsupported)
        #expect(answerCalls.value == 0)
        #expect(counter.value == 0)
    }

    @Test func cutFactsNeedShowEverythingFirst() async {
        let facts = [
            ApprovalFact(label: "To", value: "ops@example.invalid"),
            ApprovalFact(label: "Text", value: "All four volumes…"),
        ]
        let fullFacts = [
            ApprovalFact(label: "To", value: "ops@example.invalid"),
            ApprovalFact(label: "Text", value: "All four volumes finished at 02:14 and grew by 38 GB."),
        ]
        let approval = makeApproval(
            id: "q-cut",
            facts: facts,
            factsCut: true,
            risk: .permanent
        )
        var loaded = false
        var payload: ApprovalAnswer?
        let controller = DecisionController(
            dependencies: DecisionDependencies(
                answer: { _, answer in
                    payload = answer
                },
                loadFullFacts: { id in
                    if id == "q-cut" {
                        loaded = true
                        return fullFacts
                    }
                    return []
                },
                reconcile: { id in
                    let approved = withStatus(approval, status: .approved, execution: .ready)
                    return DecisionReconciliation(approvalId: id, approval: approved, outcome: .approvedReady)
                },
                receipt: { id in
                    DecisionReceipt(
                        approvalId: id,
                        nonce: nil,
                        kind: .accepted,
                        recordedAt: Date(timeIntervalSince1970: 2_000)
                    )
                },
                feedback: {},
                now: { Date(timeIntervalSince1970: 1_500) }
            )
        )
        #expect(!controller.canConfirm(approval))
        #expect(controller.displayedFacts(for: approval) == facts)
        #expect(DecisionPresentation(approval: approval).factsCutNotice == "Some values are not shown in full.")
        #expect(controller.select(optionId: "x", for: approval) == false)
        let ignored = await controller.submit(approval, approve: true)
        #expect(ignored == .ignored)
        #expect(payload == nil)
        let shown = await controller.showEverything(for: approval)
        #expect(shown)
        #expect(loaded)
        #expect(controller.factsAreShown(for: approval.id))
        #expect(controller.displayedFacts(for: approval) == fullFacts)
        #expect(controller.canConfirm(approval))
        let result = await controller.submit(approval, approve: true)
        #expect(payload == .approve(optionId: nil))
        if case .accepted = result {
        } else {
            Issue.record("Expected accepted result")
        }
        let failing = DecisionController(
            dependencies: DecisionDependencies(
                answer: { _, _ in },
                loadFullFacts: { _ in throw TapsClientError.server(status: 500, code: nil, message: "Failed.") },
                reconcile: { id in DecisionReconciliation(approvalId: id, approval: approval, missing: false) },
                receipt: { _ in nil },
                feedback: {},
                now: { Date(timeIntervalSince1970: 1_500) }
            )
        )
        let failed = await failing.showEverything(for: approval)
        #expect(!failed)
        #expect(!failing.canConfirm(approval))
        #expect(failing.fullFactsProblems[approval.id] == "Failed.")
    }

    @Test func returnNeverApproves() async {
        #expect(DecisionController.approvesOnReturn == false)
        let answerCalls = TestCounter()
        let controller = DecisionController(
            dependencies: DecisionDependencies(
                answer: { _, _ in
                    answerCalls.value += 1
                },
                loadFullFacts: { _ in [] },
                reconcile: { id in DecisionReconciliation(approvalId: id, approval: nil, missing: true) },
                receipt: { _ in nil },
                feedback: {},
                now: { Date(timeIntervalSince1970: 1_500) }
            )
        )
        #expect(controller.shouldSubmitOnReturn() == false)
        #expect(answerCalls.value == 0)
    }

    @Test func acceptedAnswerHapticsOnceAndLockIsPerID() async throws {
        let seed = DemoSeed.make(scenario: .standard, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        let approvals = ApprovalsModel(botId: seed.bot.id, service: service)
        await approvals.load()
        guard let approval = approvals.pending.first(where: { $0.id == DemoSeed.mailApprovalID }) else {
            Issue.record("Missing seed question")
            return
        }
        let feedback = TestCounter()
        let nowBox = TestNowBox(seed.now)
        let controller = TestSupport.makeDecisionController(
            service: service,
            approvals: approvals,
            feedback: feedback,
            now: nowBox
        )
        let first = Task { @MainActor in
            await controller.submit(approval, approve: true)
        }
        await TestSupport.waitUntil {
            await service.pendingValidationCount() == 1
        }
        let duplicate = await controller.submit(approval, approve: true)
        #expect(duplicate == .ignored)
        await service.advanceClock(by: 0.3)
        nowBox.value = await clock.now()
        let result = await first.value
        if case .accepted(let outcome) = result {
            #expect(outcome == .approvedReady)
        } else {
            Issue.record("Expected accepted answer")
        }
        #expect(feedback.value == 1)
        #expect(controller.workingIDs.isEmpty)
        let receipt = await service.receipt(for: approval.id)
        #expect(receipt?.kind == .accepted)
        #expect(receipt?.nonce != nil)
        #expect(receipt?.approvalId == approval.id)
        await service.advanceClock(by: 2)
        nowBox.value = await clock.now()
        let reconciliation = await TestSupport.reconcile(service: service, id: approval.id)
        controller.apply(reconciliation)
        #expect(controller.outcome(for: approval.id) == .approvedRunning)
        controller.apply(reconciliation)
        #expect(feedback.value == 1)
        await service.advanceClock(by: 4)
        nowBox.value = await clock.now()
        let finalRec = await TestSupport.reconcile(service: service, id: approval.id)
        controller.apply(finalRec)
        #expect(controller.outcome(for: approval.id) == .succeeded)
        #expect(controller.outcomeText(for: approval.id) == "Done")
        #expect(feedback.value == 1)
        let secondTask = Task { @MainActor in
            await controller.submit(approval, approve: true)
        }
        await TestSupport.waitUntil {
            await service.pendingValidationCount() == 1
        }
        await service.advanceClock(by: 0.3)
        nowBox.value = await clock.now()
        let secondAttempt = await secondTask.value
        if case .alreadyAnswered = secondAttempt {
        } else {
            Issue.record("Expected already answered")
        }
        #expect(feedback.value == 1)
    }

    @Test func conflictTimeoutAndMissingRecords() async throws {
        let seed = DemoSeed.make(scenario: .expired, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let expiredService = DemoService(seed: seed, clock: clock, generation: 1)
        let expiredApprovals = ApprovalsModel(botId: seed.bot.id, service: expiredService)
        await expiredApprovals.load()
        guard let expiring = expiredApprovals.pending.first(where: { $0.id == DemoSeed.mailApprovalID }) else {
            Issue.record("Missing expiring question")
            return
        }
        let nowBox = TestNowBox(seed.now)
        let expiredController = TestSupport.makeDecisionController(
            service: expiredService,
            approvals: expiredApprovals,
            feedback: TestCounter(),
            now: nowBox
        )
        #expect(expiring.createdAt == expiring.expiresAt.addingTimeInterval(-24 * 60 * 60))
        await expiredService.advanceClock(by: 3.2)
        nowBox.value = await clock.now()
        let expiredStored = await expiredService.approval(id: expiring.id)
        #expect(expiredStored?.status == .expired)
        let expired = await expiredController.submit(expiring, approve: true)
        #expect(expired == .expired)
        #expect(expiredController.outcome(for: expiring.id) == .expired)
        #expect(expiredController.presentedOutcome(for: expiring) == .expired)
        #expect(!expiredController.canConfirm(expiring))

        let standard = DemoSeed.make(scenario: .standard, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let raceClock = DemoClock(mode: .manual(startingAt: standard.now))
        let raceService = DemoService(seed: standard, clock: raceClock, generation: 1)
        let raceApprovals = ApprovalsModel(botId: standard.bot.id, service: raceService)
        await raceApprovals.load()
        guard let racing = raceApprovals.pending.first(where: { $0.id == DemoSeed.mailApprovalID }) else {
            Issue.record("Missing race question")
            return
        }
        let raceFeedback = TestCounter()
        let raceNow = TestNowBox(standard.now)
        let raceController = TestSupport.makeDecisionController(
            service: raceService,
            approvals: raceApprovals,
            feedback: raceFeedback,
            now: raceNow
        )
        let submitTask = Task { @MainActor in
            await raceController.submit(racing, approve: true)
        }
        await TestSupport.waitUntil {
            await raceService.pendingValidationCount() == 1
        }
        await raceService.simulateOtherDeviceDecision(id: racing.id)
        await raceService.advanceClock(by: 0.3)
        raceNow.value = await raceClock.now()
        let raced = await submitTask.value
        if case .alreadyAnswered(let outcome) = raced {
            #expect(outcome == .succeeded)
        } else {
            Issue.record("Expected neutral conflict result")
        }
        #expect(raceFeedback.value == 0)
        #expect(raceController.isAnsweredElsewhere(racing.id))
        #expect(raceController.outcomeText(for: racing.id) == "Done")

        let missingFeedback = TestCounter()
        let missingApproval = makeApproval(id: "q-missing", factsCut: false)
        let missingController = DecisionController(
            dependencies: DecisionDependencies(
                answer: { _, _ in },
                loadFullFacts: { _ in [] },
                reconcile: { id in
                    DecisionReconciliation(approvalId: id, approval: nil, missing: true)
                },
                receipt: { _ in nil },
                feedback: { missingFeedback.value += 1 },
                now: { Date(timeIntervalSince1970: 1_500) }
            )
        )
        let missing = await missingController.submit(missingApproval, approve: true)
        #expect(missing == .missing)
        #expect(missingController.missingIDs.contains("q-missing"))
        #expect(missingController.displayProblem(for: "q-missing") == "This question is no longer here.")
        #expect(missingFeedback.value == 0)
        #expect(missingController.outcome(for: "q-missing") == nil)
    }

    @Test func chatOnlyQuestionsAndIndependentIDs() async throws {
        let seed = DemoSeed.make(scenario: .standard, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        _ = try await service.sendMessage(
            chatId: seed.mainChat.id,
            text: DemoStories.reviewReportPrompt,
            attachmentIds: []
        )
        await service.advanceClock(by: 1.0)
        let pendingBefore = try await service.listApprovals(botId: seed.bot.id, status: .pending, limit: 20)
        guard let report = pendingBefore.first(where: { $0.title == "Send report?" }) else {
            Issue.record("Missing report question")
            return
        }
        #expect(report.chatId == seed.mainChat.id)
        #expect(report.taskId == nil)
        #expect(report.factsCut)
        let fullFacts = try await service.fullFacts(id: report.id)
        #expect(fullFacts.count >= 3)
        let approvals = ApprovalsModel(botId: seed.bot.id, service: service)
        await approvals.load()
        guard let loadedReport = approvals.pending.first(where: { $0.id == report.id }),
              let mail = approvals.pending.first(where: { $0.id == DemoSeed.mailApprovalID }) else {
            Issue.record("Missing pending approvals")
            return
        }
        let feedback = TestCounter()
        let nowBox = TestNowBox(seed.now)
        let controller = TestSupport.makeDecisionController(
            service: service,
            approvals: approvals,
            feedback: feedback,
            now: nowBox
        )
        let reportFactsShown = await controller.showEverything(for: loadedReport)
        #expect(reportFactsShown)
        let taskOne = Task { @MainActor in
            await controller.submit(loadedReport, approve: true)
        }
        let taskTwo = Task { @MainActor in
            await controller.submit(mail, approve: true)
        }
        await TestSupport.waitUntil {
            await service.pendingValidationCount() == 2
        }
        await service.advanceClock(by: 0.3)
        nowBox.value = await clock.now()
        let resultOne = await taskOne.value
        let resultTwo = await taskTwo.value
        if case .accepted = resultOne {
        } else {
            Issue.record("First independent ID failed")
        }
        if case .accepted = resultTwo {
        } else {
            Issue.record("Second independent ID failed")
        }
        #expect(feedback.value == 2)
        #expect(controller.workingIDs.isEmpty)
        let approvalsAfter = try await service.listApprovals(botId: seed.bot.id, status: .pending, limit: 20)
        #expect(approvalsAfter.isEmpty)
        let waitingTasks = try await service.listTasks(botId: seed.bot.id, status: .waitingApproval, limit: 100)
        #expect(waitingTasks.isEmpty)
        await service.advanceClock(by: 6.5)
        let storedReport = await service.approval(id: loadedReport.id)
        #expect(storedReport?.status == .approved)
        #expect(storedReport?.execution == .succeeded)
        #expect(storedReport?.taskId != nil)
        let finishedMail = try await service.getTask(id: DemoSeed.reportTaskID)
        #expect(finishedMail.task.item.status == .completed)
        let page = try await service.messages(chatId: seed.mainChat.id, limit: 20, before: nil)
        let reportBlock = page.messages.flatMap(\.blocks).contains { block in
            if case .approval(let approvalId, _, let state, _, let outcome, _) = block {
                return approvalId == loadedReport.id && state == .approved && outcome == "succeeded"
            }
            return false
        }
        #expect(reportBlock)
    }
}
