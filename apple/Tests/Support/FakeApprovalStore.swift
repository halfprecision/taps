import Foundation
import Synchronization
@testable import TapsCore

struct ApprovalListCall: Equatable, Sendable {
    let botId: String?
    let status: ApprovalStatus?
    let limit: Int?
}

struct ApprovalAnswerCall: Equatable, Sendable {
    let id: String
    let answer: ApprovalAnswer
}

final class FakeApprovalStore: Sendable {
    private struct State: Sendable {
        var listValue: [Approval] = []
        var listError: TapsClientError?
        var listGate: AsyncGate?
        var scriptedListResults: [Result<[Approval], TapsClientError>] = []
        var listCalls: [ApprovalListCall] = []
        var answerResult: Approval?
        var answerError: TapsClientError?
        var answerGate: AsyncGate?
        var answerHandler: (@Sendable (String, ApprovalAnswer) async throws -> Approval)?
        var answerCalls: [ApprovalAnswerCall] = []
    }

    private let state = Mutex(State())

    var listCalls: [ApprovalListCall] {
        state.withLock { $0.listCalls }
    }

    var answerCalls: [ApprovalAnswerCall] {
        state.withLock { $0.answerCalls }
    }

    func setApprovals(_ approvals: [Approval]) {
        state.withLock { $0.listValue = approvals }
    }

    func setListError(_ error: TapsClientError?) {
        state.withLock { $0.listError = error }
    }

    func setListGate(_ gate: AsyncGate?) {
        state.withLock { $0.listGate = gate }
    }

    func enqueueListResult(_ result: Result<[Approval], TapsClientError>) {
        state.withLock { $0.scriptedListResults.append(result) }
    }

    func setAnswerResult(_ approval: Approval?) {
        state.withLock { $0.answerResult = approval }
    }

    func setAnswerError(_ error: TapsClientError?) {
        state.withLock { $0.answerError = error }
    }

    func setAnswerHandler(_ handler: (@Sendable (String, ApprovalAnswer) async throws -> Approval)?) {
        state.withLock { $0.answerHandler = handler }
    }

    func setAnswerGate(_ gate: AsyncGate?) {
        state.withLock { $0.answerGate = gate }
    }

    func listApprovals(
        botId: String?,
        status: ApprovalStatus?,
        limit: Int?
    ) async throws -> [Approval] {
        let outcome = state.withLock { state -> (AsyncGate?, Result<[Approval], TapsClientError>) in
            state.listCalls.append(ApprovalListCall(botId: botId, status: status, limit: limit))
            let gate = state.listGate
            if !state.scriptedListResults.isEmpty {
                return (gate, state.scriptedListResults.removeFirst())
            }
            if let error = state.listError {
                return (gate, .failure(error))
            }
            let filtered: [Approval]
            if let status {
                filtered = state.listValue.filter { $0.status == status }
            } else {
                filtered = state.listValue
            }
            return (gate, .success(filtered))
        }
        if let gate = outcome.0 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        return try outcome.1.get()
    }

    func answerApproval(id: String, _ answer: ApprovalAnswer) async throws -> Approval {
        let outcome = state.withLock { state -> (AsyncGate?, TapsClientError?) in
            state.answerCalls.append(ApprovalAnswerCall(id: id, answer: answer))
            return (state.answerGate, state.answerError)
        }
        if let gate = outcome.0 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.1 {
            throw error
        }
        let handler = state.withLock { $0.answerHandler }
        if let handler {
            return try await handler(id, answer)
        }
        if let result = state.withLock({ $0.answerResult }) {
            return result
        }
        throw TapsClientError.invalidResponse("No approval answer scripted.")
    }
}

extension FakeTapsService {
    func listApprovals(
        botId: String?,
        status: ApprovalStatus?,
        limit: Int?
    ) async throws -> [Approval] {
        try await approvals.listApprovals(botId: botId, status: status, limit: limit)
    }

    func answerApproval(id: String, _ answer: ApprovalAnswer) async throws -> Approval {
        try await approvals.answerApproval(id: id, answer)
    }
}
