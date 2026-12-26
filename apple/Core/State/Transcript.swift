import Foundation

extension Message {
    func replacing(status: Status? = nil, blocks: [MessageBlock]? = nil, turn: MessageTurn? = nil) -> Message {
        Message(
            id: id,
            chatId: chatId,
            turnId: turnId,
            seq: seq,
            role: role,
            status: status ?? self.status,
            blocks: blocks ?? self.blocks,
            createdAt: createdAt,
            completedAt: completedAt,
            turn: turn ?? self.turn
        )
    }
}

public struct Transcript: Equatable, Sendable {
    public private(set) var messages: [Message]
    public private(set) var nextBefore: Int?

    public init(messages: [Message] = [], nextBefore: Int? = nil) {
        self.messages = Self.sortedUnique(messages)
        self.nextBefore = nextBefore
    }

    public mutating func apply(_ event: TurnEvent) {
        switch event {
        case .turnStarted(let turnId, _, let message):
            let turn = MessageTurn(id: turnId, status: .running, error: nil)
            upsert(message.replacing(turn: turn))
        case .messageStarted(_, let message):
            upsert(message)
        case .blockStarted(_, let messageId, let index, let block):
            updateMessage(messageId) { message in
                guard index >= 0 else {
                    return message
                }
                if index < message.blocks.count {
                    var blocks = message.blocks
                    blocks[index] = block
                    return message.replacing(blocks: blocks)
                }
                if index == message.blocks.count {
                    var blocks = message.blocks
                    blocks.append(block)
                    return message.replacing(blocks: blocks)
                }
                return message
            }
        case .blockDelta(_, let messageId, let index, let text):
            updateMessage(messageId) { message in
                guard index >= 0, index < message.blocks.count else {
                    return message
                }
                guard case .text(let existing) = message.blocks[index] else {
                    return message
                }
                var blocks = message.blocks
                blocks[index] = .text(existing + text)
                return message.replacing(blocks: blocks)
            }
        case .blockCompleted(_, let messageId, let index, let block):
            updateMessage(messageId) { message in
                guard index >= 0 else {
                    return message
                }
                if index < message.blocks.count {
                    var blocks = message.blocks
                    blocks[index] = block
                    return message.replacing(blocks: blocks)
                }
                if index == message.blocks.count {
                    var blocks = message.blocks
                    blocks.append(block)
                    return message.replacing(blocks: blocks)
                }
                return message
            }
        case .messageCompleted(_, let message):
            guard let existingIndex = index(of: message.id) else {
                return
            }
            messages[existingIndex] = message
            sortMessages()
        case .messageFailed(let turnId, let message, let error):
            guard let existingIndex = index(of: message.id) else {
                return
            }
            let turn = message.turn ?? MessageTurn(id: turnId, status: .failed, error: error)
            messages[existingIndex] = message.replacing(turn: turn)
            sortMessages()
        case .turnCompleted(let turnId):
            updateTurn(turnId: turnId, status: .completed, error: nil)
        case .turnFailed(let turnId, let error):
            updateTurn(turnId: turnId, status: .failed, error: error)
        case .unknown(_):
            return
        }
    }

    public mutating func merge(_ page: MessagePage) {
        let incoming = Self.sortedUnique(page.messages)
        guard !messages.isEmpty else {
            messages = incoming
            nextBefore = page.nextBefore
            return
        }
        if incoming.isEmpty {
            if page.nextBefore == nil {
                nextBefore = nil
            }
            return
        }
        let currentMinSeq = messages.first?.seq
        let incomingMaxSeq = incoming.last?.seq
        if let currentMinSeq, let incomingMaxSeq, incomingMaxSeq < currentMinSeq {
            messages = Self.sortedUnique(messages + incoming)
            nextBefore = page.nextBefore
            return
        }
        let loadedIDs = Set(messages.map(\.id))
        let loadedSeqs = Set(messages.map(\.seq))
        let overlaps = incoming.contains { message in
            loadedIDs.contains(message.id) || loadedSeqs.contains(message.seq)
        }
        if !overlaps {
            messages = incoming
            nextBefore = page.nextBefore
            return
        }
        var byID: [String: Message] = [:]
        for message in messages {
            byID[message.id] = message
        }
        for message in incoming {
            byID[message.id] = message
        }
        messages = byID.values.sorted(by: Self.sort)
    }

    mutating func markAborted() {
        for index in messages.indices {
            var message = messages[index]
            var changed = false
            if message.status == .streaming {
                message = message.replacing(status: .aborted)
                changed = true
            }
            if let turn = message.turn, turn.status == .running {
                message = message.replacing(
                    turn: MessageTurn(id: turn.id, status: .aborted, error: turn.error)
                )
                changed = true
            }
            if changed {
                messages[index] = message
            }
        }
    }

    private mutating func upsert(_ message: Message) {
        if let existingIndex = index(of: message.id) {
            messages[existingIndex] = message
        } else {
            messages.append(message)
        }
        sortMessages()
    }

    private mutating func updateMessage(_ id: String, transform: (Message) -> Message) {
        guard let existingIndex = index(of: id) else {
            return
        }
        let updated = transform(messages[existingIndex])
        messages[existingIndex] = updated
        sortMessages()
    }

    private mutating func updateTurn(turnId: String, status: TurnStatus, error: TurnFailure?) {
        guard let existingIndex = messages.lastIndex(where: { message in
            message.role == .user && message.turnId == turnId
        }) else {
            return
        }
        let message = messages[existingIndex]
        let turn = MessageTurn(id: turnId, status: status, error: error)
        messages[existingIndex] = message.replacing(turn: turn)
        sortMessages()
    }

    private func index(of id: String) -> Int? {
        messages.firstIndex { $0.id == id }
    }

    private mutating func sortMessages() {
        messages.sort(by: Self.sort)
    }

    private static func sort(_ lhs: Message, _ rhs: Message) -> Bool {
        if lhs.seq != rhs.seq {
            return lhs.seq < rhs.seq
        }
        return lhs.id < rhs.id
    }

    private static func sortedUnique(_ messages: [Message]) -> [Message] {
        var byID: [String: Message] = [:]
        for message in messages {
            byID[message.id] = message
        }
        return byID.values.sorted(by: sort)
    }
}
