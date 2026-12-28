import CoreGraphics
import Foundation
import TapsCore

enum TimeBreakKind: Equatable, Sendable {
    case day
    case pause
}

enum TimelineRowKind: Equatable, Sendable {
    case timeBreak(TimeBreakKind)
    case message(Message)
    case task(TaskListItem)
}

struct TimelineRow: Equatable, Sendable, Identifiable {
    let id: String
    let date: Date
    let kind: TimelineRowKind

    var message: Message? {
        if case .message(let message) = kind {
            return message
        }
        return nil
    }

    var task: TaskListItem? {
        if case .task(let task) = kind {
            return task
        }
        return nil
    }

    var timeBreak: TimeBreakKind? {
        if case .timeBreak(let kind) = kind {
            return kind
        }
        return nil
    }
}

enum TimelineBuilder {
    static let pauseInterval: TimeInterval = 30 * 60

    private struct Candidate {
        let id: String
        let date: Date
        let seq: Int
        let isMessage: Bool
        let message: Message?
        let task: TaskListItem?

        var rowID: String {
            if isMessage {
                return id
            }
            return "task-\(id)"
        }
    }

    static func rows(
        messages: [Message],
        tasks: [TaskListItem],
        chatId: String? = nil,
        calendar: Calendar = .current
    ) -> [TimelineRow] {
        var messagesByID: [String: Message] = [:]
        for message in messages {
            if let chatId, message.chatId != chatId {
                continue
            }
            messagesByID[message.id] = message
        }
        var tasksByID: [String: TaskListItem] = [:]
        for task in tasks {
            if let chatId, task.chatId != chatId {
                continue
            }
            if let existing = tasksByID[task.id], existing.updatedAt > task.updatedAt {
                continue
            }
            tasksByID[task.id] = task
        }
        var candidates: [Candidate] = []
        for message in messagesByID.values {
            candidates.append(
                Candidate(
                    id: message.id,
                    date: message.createdAt,
                    seq: message.seq,
                    isMessage: true,
                    message: message,
                    task: nil
                )
            )
        }
        for task in tasksByID.values {
            candidates.append(
                Candidate(
                    id: task.id,
                    date: task.createdAt,
                    seq: 0,
                    isMessage: false,
                    message: nil,
                    task: task
                )
            )
        }
        candidates.sort { first, second in
            if first.date != second.date {
                return first.date < second.date
            }
            if first.isMessage != second.isMessage {
                return first.isMessage
            }
            if first.isMessage && second.isMessage && first.seq != second.seq {
                return first.seq < second.seq
            }
            return first.id < second.id
        }
        var result: [TimelineRow] = []
        result.reserveCapacity(candidates.count + 8)
        var previous: Candidate?
        for candidate in candidates {
            if let previous {
                let dayChanged = !calendar.isDate(
                    previous.date,
                    inSameDayAs: candidate.date
                )
                let paused = candidate.date.timeIntervalSince(previous.date) >= pauseInterval
                if dayChanged || paused {
                    result.append(
                        TimelineRow(
                            id: "time-\(candidate.rowID)",
                            date: candidate.date,
                            kind: .timeBreak(dayChanged ? .day : .pause)
                        )
                    )
                }
            }
            if let message = candidate.message {
                result.append(
                    TimelineRow(
                        id: candidate.rowID,
                        date: message.createdAt,
                        kind: .message(message)
                    )
                )
            } else if let task = candidate.task {
                result.append(
                    TimelineRow(
                        id: candidate.rowID,
                        date: task.createdAt,
                        kind: .task(task)
                    )
                )
            }
            previous = candidate
        }
        return result
    }
}

enum FollowRule {
    static let threshold: CGFloat = GeometryTokens.followThreshold

    static func isNearBottom(distanceFromBottom: CGFloat) -> Bool {
        // Below zero is the bounce past the newest line.
        distanceFromBottom < threshold
    }

    static func shouldFollow(
        distanceFromBottom: CGFloat,
        contentFits: Bool
    ) -> Bool {
        contentFits || isNearBottom(distanceFromBottom: distanceFromBottom)
    }
}

struct FollowTracker: Equatable, Sendable {
    private(set) var isFollowing = true
    private(set) var isPausedByDrag = false

    var showsNewestButton: Bool {
        !isFollowing
    }

    mutating func dragUp() {
        isPausedByDrag = true
        isFollowing = false
    }

    /// The finger is up. The next scroll position decides again.
    mutating func dragEnded() {
        isPausedByDrag = false
    }

    mutating func scrollChanged(
        distanceFromBottom: CGFloat,
        contentFits: Bool
    ) {
        if contentFits {
            isPausedByDrag = false
            isFollowing = true
            return
        }
        if isPausedByDrag {
            isFollowing = false
            return
        }
        isFollowing = FollowRule.isNearBottom(distanceFromBottom: distanceFromBottom)
    }

    mutating func restore() {
        isPausedByDrag = false
        isFollowing = true
    }
}
