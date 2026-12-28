import CoreGraphics
import Foundation
import Observation
import TapsCore

enum DecisionRequestContext {
    @TaskLocal static var nonce: String?
}

enum DecisionReceiptKind: Equatable, Sendable {
    case accepted
    case alreadyAnswered
    case expired
    case conflict
    case unsupported
    case missing
}

struct DecisionReceipt: Equatable, Sendable {
    let approvalId: String
    let nonce: String?
    let kind: DecisionReceiptKind
    let recordedAt: Date
    let answeredElsewhere: Bool

    init(
        approvalId: String,
        nonce: String?,
        kind: DecisionReceiptKind,
        recordedAt: Date,
        answeredElsewhere: Bool = false
    ) {
        self.approvalId = approvalId
        self.nonce = nonce
        self.kind = kind
        self.recordedAt = recordedAt
        self.answeredElsewhere = answeredElsewhere
    }
}

struct DecisionReconciliation: Equatable, Sendable {
    let approvalId: String?
    let approval: Approval?
    let receipt: DecisionReceipt?
    let outcome: DecisionOutcome?
    let answeredElsewhere: Bool
    let missing: Bool

    init(
        approvalId: String? = nil,
        approval: Approval?,
        receipt: DecisionReceipt? = nil,
        outcome: DecisionOutcome? = nil,
        answeredElsewhere: Bool = false,
        missing: Bool = false
    ) {
        self.approvalId = approvalId ?? approval?.id ?? receipt?.approvalId
        self.approval = approval
        self.receipt = receipt
        self.outcome = outcome ?? approval.flatMap { DecisionPresentation.outcome(for: $0) }
        self.answeredElsewhere = answeredElsewhere
        self.missing = missing || (approval == nil)
    }
}

enum DecisionSubmitResult: Equatable, Sendable {
    case accepted(DecisionOutcome?)
    case alreadyAnswered(DecisionOutcome?)
    case expired
    case missing
    case unsupported
    case ignored
    case failed(String)
}

struct DecisionDependencies {
    let answer: @MainActor (Approval, ApprovalAnswer) async -> Void
    let loadFullFacts: @MainActor (String) async throws -> [ApprovalFact]
    let reconcile: @MainActor (String) async -> DecisionReconciliation
    let receipt: @MainActor (String) async -> DecisionReceipt?
    let feedback: @MainActor () -> Void
    let now: @MainActor () -> Date

    init(
        answer: @escaping @MainActor (Approval, ApprovalAnswer) async -> Void,
        loadFullFacts: @escaping @MainActor (String) async throws -> [ApprovalFact],
        reconcile: @escaping @MainActor (String) async -> DecisionReconciliation,
        receipt: @escaping @MainActor (String) async -> DecisionReceipt?,
        feedback: @escaping @MainActor () -> Void,
        now: @escaping @MainActor () -> Date
    ) {
        self.answer = answer
        self.loadFullFacts = loadFullFacts
        self.reconcile = reconcile
        self.receipt = receipt
        self.feedback = feedback
        self.now = now
    }
}

@MainActor
@Observable
final class DecisionController {
    private(set) var workingIDs: Set<String> = []
    private(set) var problems: [String: String] = [:]
    private(set) var outcomes: [String: DecisionOutcome] = [:]
    private(set) var answeredElsewhereIDs: Set<String> = []
    private(set) var receipts: [String: DecisionReceipt] = [:]
    private(set) var selectedOptions: [String: String] = [:]
    private(set) var fullFacts: [String: [ApprovalFact]] = [:]
    private(set) var fullFactsShown: Set<String> = []
    private(set) var fullFactsLoading: Set<String> = []
    private(set) var fullFactsProblems: [String: String] = [:]
    private(set) var missingIDs: Set<String> = []
    private(set) var expiredIDs: Set<String> = []

    @ObservationIgnored private let dependencies: DecisionDependencies
    @ObservationIgnored private var nonces: [String: String] = [:]
    @ObservationIgnored private var feedbackReceipts: Set<String> = []

    static let approvesOnReturn = false

    init(dependencies: DecisionDependencies) {
        self.dependencies = dependencies
    }

    func isWorking(_ approvalId: String) -> Bool {
        workingIDs.contains(approvalId)
    }

    func displayProblem(for approvalId: String) -> String? {
        problems[approvalId]
    }

    func presentation(for approval: Approval) -> DecisionPresentation {
        DecisionPresentation(approval: approval)
    }

    func canConfirm(_ approval: Approval) -> Bool {
        guard DecisionPresentation.support(for: approval).isSupported else {
            return false
        }
        guard approval.status == .pending else {
            return false
        }
        guard !workingIDs.contains(approval.id) else {
            return false
        }
        guard !isExpired(approval) else {
            return false
        }
        if approval.kind == .choice {
            guard let selected = selectedOptions[approval.id] else {
                return false
            }
            return approval.options.contains { $0.id == selected }
        }
        if approval.factsCut {
            return fullFactsShown.contains(approval.id)
        }
        return true
    }

    func canDeny(_ approval: Approval) -> Bool {
        guard DecisionPresentation.support(for: approval).isSupported else {
            return false
        }
        guard approval.status == .pending else {
            return false
        }
        guard !workingIDs.contains(approval.id) else {
            return false
        }
        return !isExpired(approval)
    }

    func isExpired(_ approval: Approval) -> Bool {
        if expiredIDs.contains(approval.id) {
            return true
        }
        return approval.status == .expired || dependencies.now() >= approval.expiresAt
    }

    @discardableResult
    func select(optionId: String, for approval: Approval) -> Bool {
        guard approval.kind == .choice,
              DecisionPresentation.support(for: approval).isSupported,
              approval.status == .pending,
              approval.options.contains(where: { $0.id == optionId }) else {
            return false
        }
        selectedOptions[approval.id] = optionId
        problems.removeValue(forKey: approval.id)
        return true
    }

    func selectedOption(for approvalId: String) -> String? {
        selectedOptions[approvalId]
    }

    func clearSelection(for approvalId: String) {
        selectedOptions.removeValue(forKey: approvalId)
    }

    func displayedFacts(for approval: Approval) -> [ApprovalFact] {
        if approval.factsCut && fullFactsShown.contains(approval.id),
           let facts = fullFacts[approval.id] {
            return facts
        }
        return approval.facts
    }

    func factsAreShown(for approvalId: String) -> Bool {
        fullFactsShown.contains(approvalId)
    }

    @discardableResult
    func showEverything(for approval: Approval) async -> Bool {
        guard approval.factsCut else {
            return false
        }
        if fullFactsShown.contains(approval.id) && fullFacts[approval.id] != nil {
            return true
        }
        guard !fullFactsLoading.contains(approval.id) else {
            return false
        }
        fullFactsLoading.insert(approval.id)
        fullFactsProblems.removeValue(forKey: approval.id)
        defer {
            fullFactsLoading.remove(approval.id)
        }
        do {
            let facts = try await dependencies.loadFullFacts(approval.id)
            guard !Task.isCancelled else {
                return false
            }
            guard !facts.isEmpty else {
                fullFactsProblems[approval.id] = "The full values could not be loaded."
                return false
            }
            fullFacts[approval.id] = facts
            fullFactsShown.insert(approval.id)
            problems.removeValue(forKey: approval.id)
            return true
        } catch is CancellationError {
            return false
        } catch {
            if Task.isCancelled {
                return false
            }
            fullFactsProblems[approval.id] = Self.problemText(for: error)
            return false
        }
    }

    func outcome(for approvalId: String) -> DecisionOutcome? {
        outcomes[approvalId]
    }

    func presentedOutcome(for approval: Approval) -> DecisionOutcome? {
        if let local = outcomes[approval.id] {
            return local
        }
        return DecisionPresentation.outcome(for: approval)
    }

    func outcomeText(for approval: Approval) -> String? {
        guard let outcome = presentedOutcome(for: approval) else {
            return nil
        }
        return DecisionPresentation.text(
            for: outcome,
            answeredElsewhere: answeredElsewhereIDs.contains(approval.id)
        )
    }

    func outcomeText(for approvalId: String) -> String? {
        guard let outcome = outcomes[approvalId] else {
            return nil
        }
        return DecisionPresentation.text(
            for: outcome,
            answeredElsewhere: answeredElsewhereIDs.contains(approvalId)
        )
    }

    func isAnsweredElsewhere(_ approvalId: String) -> Bool {
        answeredElsewhereIDs.contains(approvalId)
    }

    func applyApproval(_ approval: Approval) {
        if let outcome = DecisionPresentation.outcome(for: approval) {
            outcomes[approval.id] = outcome
            expiredIDs.remove(approval.id)
        }
        if approval.status != .pending {
            selectedOptions.removeValue(forKey: approval.id)
        }
    }

    func apply(_ reconciliation: DecisionReconciliation) {
        if let receipt = reconciliation.receipt {
            mergeReceipt(receipt)
        }
        let id = reconciliation.approvalId ?? reconciliation.approval?.id ?? reconciliation.receipt?.approvalId
        if let approval = reconciliation.approval {
            applyApproval(approval)
            if let outcome = DecisionPresentation.outcome(for: approval) {
                outcomes[approval.id] = outcome
            }
            if reconciliation.answeredElsewhere {
                answeredElsewhereIDs.insert(approval.id)
            }
            missingIDs.remove(approval.id)
        } else if let id {
            missingIDs.insert(id)
        }
        if let id, let outcome = reconciliation.outcome {
            outcomes[id] = outcome
            if outcome == .expired {
                expiredIDs.insert(id)
            }
        }
        if let id, reconciliation.answeredElsewhere {
            answeredElsewhereIDs.insert(id)
        }
    }

    @discardableResult
    func checkExpiry(for approval: Approval) async -> Bool {
        guard approval.status == .pending, dependencies.now() >= approval.expiresAt else {
            return false
        }
        expiredIDs.insert(approval.id)
        outcomes[approval.id] = .expired
        problems[approval.id] = DecisionPresentation.text(for: .expired)
        let reconciliation = await dependencies.reconcile(approval.id)
        apply(reconciliation)
        if outcomes[approval.id] == nil {
            outcomes[approval.id] = .expired
        }
        return true
    }

    @discardableResult
    func submit(
        _ approval: Approval,
        approve: Bool,
        answer: ApprovalAnswer? = nil
    ) async -> DecisionSubmitResult {
        let id = approval.id
        guard !workingIDs.contains(id) else {
            return .ignored
        }
        guard DecisionPresentation.support(for: approval).isSupported else {
            let support = DecisionPresentation.support(for: approval)
            problems[id] = support.message
            return .unsupported
        }
        if approval.status == .expired || isExpired(approval) {
            expiredIDs.insert(id)
            outcomes[id] = .expired
            problems[id] = DecisionPresentation.text(for: .expired)
            let reconciliation = await dependencies.reconcile(id)
            apply(reconciliation)
            if outcomes[id] == nil {
                outcomes[id] = .expired
            }
            return .expired
        }
        guard approval.status == .pending else {
            applyApproval(approval)
            return .alreadyAnswered(presentedOutcome(for: approval))
        }
        let payload: ApprovalAnswer
        if approve {
            guard canConfirm(approval) else {
                if approval.kind == .choice {
                    problems[id] = "Choose an option first."
                } else if approval.factsCut && !fullFactsShown.contains(id) {
                    problems[id] = "Show everything first."
                }
                return .ignored
            }
            if approval.kind == .choice {
                guard let selected = selectedOptions[id],
                      approval.options.contains(where: { $0.id == selected }) else {
                    problems[id] = "Choose an option first."
                    return .ignored
                }
                payload = answer ?? .approve(optionId: selected)
            } else {
                payload = answer ?? .approve(optionId: nil)
            }
        } else {
            guard canDeny(approval) else {
                return .ignored
            }
            payload = answer ?? .deny
        }
        workingIDs.insert(id)
        problems.removeValue(forKey: id)
        let nonce = UUID().uuidString
        nonces[id] = nonce
        await DecisionRequestContext.$nonce.withValue(nonce) {
            await dependencies.answer(approval, payload)
        }
        workingIDs.remove(id)
        let localReceipt = await dependencies.receipt(id)
        if let localReceipt {
            receipts[id] = localReceipt
        }
        if let localReceipt, localReceipt.nonce == nonce {
            return await finishKnownReceipt(
                localReceipt,
                approval: approval,
                nonce: nonce
            )
        }
        let reconciliation = await dependencies.reconcile(id)
        apply(reconciliation)
        if let receipt = reconciliation.receipt, receipt.nonce == nonce {
            return await finishKnownReceipt(
                receipt,
                approval: approval,
                nonce: nonce
            )
        }
        if let outcome = reconciliation.outcome {
            if outcome == .expired {
                return .expired
            }
            if let approval = reconciliation.approval {
                applyApproval(approval)
                if approval.status == .denied {
                    return .accepted(outcomes[id])
                }
                if reconciliation.answeredElsewhere {
                    answeredElsewhereIDs.insert(id)
                    return .alreadyAnswered(outcomes[id])
                }
                return .accepted(outcomes[id])
            }
        }
        if reconciliation.missing || reconciliation.approval == nil {
            missingIDs.insert(id)
            problems[id] = "This question is no longer here."
            return .missing
        }
        if let refreshed = reconciliation.approval, refreshed.status == .pending {
            problems[id] = "The server didn't confirm the answer. Try again."
            return .failed(problems[id] ?? "")
        }
        if let refreshed = reconciliation.approval {
            applyApproval(refreshed)
            if refreshed.status == .expired {
                return .expired
            }
            if refreshed.status == .denied {
                return .accepted(presentedOutcome(for: refreshed))
            }
            if answeredElsewhereIDs.contains(id) {
                return .alreadyAnswered(presentedOutcome(for: refreshed))
            }
            return .accepted(presentedOutcome(for: refreshed))
        }
        missingIDs.insert(id)
        problems[id] = "This question is no longer here."
        return .missing
    }

    private func finishKnownReceipt(
        _ receipt: DecisionReceipt,
        approval: Approval,
        nonce: String
    ) async -> DecisionSubmitResult {
        mergeReceipt(receipt)
        switch receipt.kind {
        case .accepted:
            if !feedbackReceipts.contains(receiptKey(receipt)) {
                feedbackReceipts.insert(receiptKey(receipt))
                dependencies.feedback()
            }
            let reconciliation = await dependencies.reconcile(approval.id)
            apply(reconciliation)
            if outcomes[approval.id] == nil {
                outcomes[approval.id] = DecisionPresentation.outcome(for: approval)
            }
            selectedOptions.removeValue(forKey: approval.id)
            return .accepted(outcomes[approval.id])
        case .alreadyAnswered, .conflict:
            if receipt.answeredElsewhere || receipt.kind == .alreadyAnswered {
                answeredElsewhereIDs.insert(approval.id)
            }
            let reconciliation = await dependencies.reconcile(approval.id)
            apply(reconciliation)
            if receipt.answeredElsewhere || receipt.kind == .alreadyAnswered {
                answeredElsewhereIDs.insert(approval.id)
            }
            if reconciliation.approval == nil && reconciliation.missing {
                missingIDs.insert(approval.id)
                problems[approval.id] = "This question is no longer here."
                return .missing
            }
            if let refreshed = reconciliation.approval,
               refreshed.status == .pending,
               receipt.kind == .conflict {
                problems[approval.id] = "This question changed. Try again."
                return .failed(problems[approval.id] ?? "")
            }
            let approvalNow = reconciliation.approval ?? approval
            let outcome = outcomes[approval.id]
                ?? DecisionPresentation.outcome(for: approvalNow)
            if let outcome {
                outcomes[approval.id] = outcome
            }
            if approvalNow.status == .expired || outcome == .expired {
                return .expired
            }
            return .alreadyAnswered(outcome)
        case .expired:
            expiredIDs.insert(approval.id)
            outcomes[approval.id] = .expired
            problems[approval.id] = DecisionPresentation.text(for: .expired)
            _ = await dependencies.reconcile(approval.id)
            return .expired
        case .unsupported:
            let message = "This question can't be shown here."
            problems[approval.id] = message
            return .unsupported
        case .missing:
            missingIDs.insert(approval.id)
            problems[approval.id] = "This question is no longer here."
            return .missing
        }
    }

    func shouldSubmitOnReturn() -> Bool {
        Self.approvesOnReturn
    }

    private func mergeReceipt(_ receipt: DecisionReceipt) {
        receipts[receipt.approvalId] = receipt
        if receipt.answeredElsewhere || receipt.kind == .alreadyAnswered {
            answeredElsewhereIDs.insert(receipt.approvalId)
        }
        if receipt.kind == .expired {
            expiredIDs.insert(receipt.approvalId)
            outcomes[receipt.approvalId] = .expired
        }
    }

    private func receiptKey(_ receipt: DecisionReceipt) -> String {
        if let nonce = receipt.nonce {
            return "\(receipt.approvalId)|\(nonce)"
        }
        return "\(receipt.approvalId)|\(receipt.recordedAt.timeIntervalSince1970)"
    }

    private static func problemText(for error: any Error) -> String {
        if let taps = error as? TapsClientError,
           case .server(status: _, code: _, message: let message) = taps,
           let message,
           !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return message
        }
        let connection = ConnectionProblem(error)
        return "\(connection.title). \(connection.advice)"
    }
}
