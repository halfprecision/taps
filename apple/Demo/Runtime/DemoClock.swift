import Foundation

actor DemoClock {
    enum Mode: Sendable {
        case live
        case manual(startingAt: Date)
    }

    private final class Waiter {
        let id: Int
        let deadline: Date
        let serial: Int
        var continuation: CheckedContinuation<Void, Error>?

        init(id: Int, deadline: Date, serial: Int, continuation: CheckedContinuation<Void, Error>) {
            self.id = id
            self.deadline = deadline
            self.serial = serial
            self.continuation = continuation
        }
    }

    nonisolated let isManualClock: Bool
    private let mode: Mode
    private let monotonic = ContinuousClock()
    private let startInstant: ContinuousClock.Instant
    private let startDate: Date
    private var manualNow: Date
    private var waiters: [Waiter] = []
    private var nextID = 1
    private var nextSerial = 1

    init(mode: Mode = .live) {
        self.mode = mode
        self.startInstant = ContinuousClock().now
        self.startDate = Date()
        switch mode {
        case .live:
            self.isManualClock = false
            self.manualNow = Date()
        case .manual(let startingAt):
            self.isManualClock = true
            self.manualNow = startingAt
        }
    }

    var isManual: Bool {
        if case .manual = mode {
            return true
        }
        return false
    }

    func now() -> Date {
        switch mode {
        case .manual:
            return manualNow
        case .live:
            let elapsed = startInstant.duration(to: ContinuousClock().now)
            let seconds = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000_000
            return startDate.addingTimeInterval(seconds)
        }
    }

    func date(after interval: TimeInterval) -> Date {
        now().addingTimeInterval(interval)
    }

    func pendingWaiterCount() -> Int {
        waiters.count
    }

    func advance(to date: Date) {
        guard case .manual = mode else {
            return
        }
        if date > manualNow {
            manualNow = date
        }
        resumeDue()
    }

    func advance(by interval: TimeInterval) {
        advance(to: now().addingTimeInterval(interval))
    }

    func sleep(for duration: Duration) async throws {
        try Task.checkCancellation()
        let seconds = Double(duration.components.seconds)
            + Double(duration.components.attoseconds) / 1_000_000_000_000_000_000
        if seconds <= 0 {
            return
        }
        switch mode {
        case .manual:
            try await sleep(until: manualNow.addingTimeInterval(seconds))
        case .live:
            let nanoseconds = UInt64(min(seconds * 1_000_000_000, Double(UInt64.max)))
            try await Task.sleep(nanoseconds: nanoseconds)
        }
    }

    func sleep(until date: Date) async throws {
        try Task.checkCancellation()
        switch mode {
        case .live:
            let delay = date.timeIntervalSince(now())
            if delay <= 0 {
                return
            }
            let nanoseconds = UInt64(min(delay * 1_000_000_000, Double(UInt64.max)))
            try await Task.sleep(nanoseconds: nanoseconds)
        case .manual:
            if date <= manualNow {
                return
            }
            let id = nextID
            nextID += 1
            let serial = nextSerial
            nextSerial += 1
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    waiters.append(
                        Waiter(
                            id: id,
                            deadline: date,
                            serial: serial,
                            continuation: continuation
                        )
                    )
                }
            } onCancel: {
                Task { [weak self] in
                    await self?.cancelWaiter(id: id)
                }
            }
        }
    }

    private func cancelWaiter(id: Int) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else {
            return
        }
        let waiter = waiters.remove(at: index)
        let continuation = waiter.continuation
        waiter.continuation = nil
        continuation?.resume(throwing: CancellationError())
    }

    private func resumeDue() {
        while true {
            var dueIndex: Int?
            for index in waiters.indices {
                guard waiters[index].deadline <= manualNow else {
                    continue
                }
                if let current = dueIndex {
                    let candidate = waiters[index]
                    let currentWaiter = waiters[current]
                    if candidate.deadline < currentWaiter.deadline
                        || (candidate.deadline == currentWaiter.deadline
                            && candidate.serial < currentWaiter.serial) {
                        dueIndex = index
                    }
                } else {
                    dueIndex = index
                }
            }
            guard let index = dueIndex else {
                return
            }
            let waiter = waiters.remove(at: index)
            let continuation = waiter.continuation
            waiter.continuation = nil
            continuation?.resume(returning: ())
        }
    }
}
