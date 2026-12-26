import Foundation
import Observation

@MainActor
@Observable
public final class ChatModel {
    public enum Activity: Equatable, Sendable {
        case idle
        case sending
        case answering
        case stopping
    }

    public enum LoadState: Equatable, Sendable {
        case notLoaded
        case loading
        case loaded
        case failed(ConnectionProblem)
    }

    public enum Notice: Equatable, Sendable {
        case notSent(ConnectionProblem)
        case lostConnection
        case stillAnswering
    }

    public private(set) var chat: Chat?
    public let isMain: Bool
    public private(set) var transcript = Transcript()
    public var draftText: String = ""
    public private(set) var activity: Activity = .idle
    public private(set) var loadState: LoadState = .notLoaded
    public private(set) var notice: Notice?
    public private(set) var isLoadingOlder = false
    public private(set) var pendingText: String?
    public private(set) var revision = 0

    @ObservationIgnored var onChatCreated: (@MainActor (Chat) -> Void)?

    public var title: String {
        chat?.displayTitle ?? "New chat"
    }

    public var canSend: Bool {
        activity == .idle
            && !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && draftText.count <= 32000
    }

    private let service: any TapsService
    private let createChat: (@MainActor (String) async throws -> Chat)?
    private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var sendTask: Task<Void, Never>?
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored private var pendingKnownIDs: Set<String> = []
    @ObservationIgnored private var pendingRestoresToField = false
    @ObservationIgnored private var stopContext: StopContext?

    private struct StopContext: Sendable {
        let text: String?
        let knownIDs: Set<String>
        let restoresToField: Bool
    }

    public init(
        chat: Chat?,
        service: any TapsService,
        isMain: Bool = false,
        createChat: (@MainActor (String) async throws -> Chat)? = nil,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.chat = chat
        self.service = service
        self.isMain = isMain
        self.createChat = createChat
        self.sleep = sleep
    }

    public func load() async {
        guard loadState == .notLoaded || isFailedState else {
            return
        }
        guard let chat else {
            transcript = Transcript()
            loadState = .loaded
            bump()
            return
        }
        let previousState = loadState
        loadState = .loading
        bump()
        do {
            let page = try await service.messages(chatId: chat.id, limit: 50, before: nil)
            guard self.chat?.id == chat.id else {
                return
            }
            transcript.merge(page)
            loadState = .loaded
            bump()
        } catch is CancellationError {
            loadState = previousState
            bump()
        } catch {
            loadState = .failed(ConnectionProblem(error))
            bump()
        }
    }

    public func loadOlder() async {
        guard !isLoadingOlder, let chat, let before = transcript.nextBefore else {
            return
        }
        isLoadingOlder = true
        bump()
        do {
            let page = try await service.messages(chatId: chat.id, limit: 50, before: before)
            guard self.chat?.id == chat.id else {
                isLoadingOlder = false
                bump()
                return
            }
            transcript.merge(page)
            isLoadingOlder = false
            bump()
        } catch is CancellationError {
            isLoadingOlder = false
            bump()
        } catch {
            isLoadingOlder = false
            bump()
        }
    }

    public func send() {
        guard canSend else {
            return
        }
        let text = draftText
        draftText = ""
        startSend(text: text, restoreOnFailure: true)
    }

    public func sendAgain(_ message: Message) {
        guard activity == .idle,
              message.role == .user,
              message.status == .failed || message.turn?.status == .failed else {
            return
        }
        let text = message.text
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.count <= 32000 else {
            return
        }
        startSend(text: text, restoreOnFailure: false)
    }

    public func stop() {
        guard activity == .sending || activity == .answering else {
            return
        }
        activity = .stopping
        stopContext = StopContext(
            text: pendingText,
            knownIDs: pendingKnownIDs,
            restoresToField: pendingRestoresToField
        )
        bump()
        settleTask?.cancel()
        sendTask?.cancel()
        sendTask = nil
        settleTask = Task { [weak self] in
            guard let self else {
                return
            }
            await self.settle()
        }
    }

    public func reload() async {
        guard activity == .idle, let chat else {
            return
        }
        do {
            let page = try await service.messages(chatId: chat.id, limit: 50, before: nil)
            guard activity == .idle, self.chat?.id == chat.id else {
                return
            }
            transcript.merge(page)
            if loadState != .loaded {
                loadState = .loaded
            }
            bump()
        } catch is CancellationError {
            return
        } catch {
            return
        }
    }

    func settle() async {
        guard activity == .stopping else {
            return
        }
        let context = stopContext
        guard let chat else {
            if let context, context.restoresToField, let text = context.text {
                restoreText(text)
            }
            finishSettling()
            return
        }
        var completed = false
        var readFailed = false
        for attempt in 0..<4 {
            do {
                let page = try await service.messages(chatId: chat.id, limit: 50, before: nil)
                transcript.merge(page)
                bump()
                let stillStreaming = transcript.messages.contains { $0.status == .streaming }
                let stillRunning = transcript.messages.contains { $0.turn?.status == .running }
                if !stillStreaming && !stillRunning {
                    completed = true
                    break
                }
                if attempt < 3 {
                    try await sleep(.milliseconds(300))
                }
            } catch is CancellationError {
                return
            } catch {
                readFailed = true
                break
            }
        }
        if !completed {
            if readFailed || activity == .stopping {
                transcript.markAborted()
                bump()
            }
        }
        if let context, let text = context.text, context.restoresToField {
            let stored = transcript.messages.contains { message in
                message.role == .user
                    && !context.knownIDs.contains(message.id)
                    && message.text == text
            }
            if !stored {
                restoreText(text)
            }
        }
        finishSettling()
    }

    static func draftTitle(for text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let line: String
        if let firstLine = trimmed.split(whereSeparator: { $0.isNewline }).first {
            line = String(firstLine).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            line = trimmed
        }
        let title = line.isEmpty ? "New chat" : line
        let maxLength = 60
        guard title.count > maxLength else {
            return title
        }
        let limit = maxLength - 1
        var cut = String(title.prefix(limit))
        let next = title.dropFirst(limit).first
        if let next, !next.isWhitespace {
            if let space = cut.lastIndex(where: { $0.isWhitespace }) {
                let before = String(cut[..<space])
                if !before.isEmpty {
                    cut = before
                }
            }
        }
        cut = cut.trimmingCharacters(in: .whitespacesAndNewlines)
        return cut + "…"
    }

    private var isFailedState: Bool {
        if case .failed = loadState {
            return true
        }
        return false
    }

    private func startSend(text: String, restoreOnFailure: Bool) {
        notice = nil
        pendingText = text
        pendingKnownIDs = Set(transcript.messages.map(\.id))
        pendingRestoresToField = restoreOnFailure
        activity = .sending
        bump()
        sendTask = Task { [weak self] in
            guard let self else {
                return
            }
            await self.performSend(text: text, restoreOnFailure: restoreOnFailure)
        }
    }

    private func performSend(text: String, restoreOnFailure: Bool) async {
        var targetChat: Chat? = nil
        do {
            let chatForSend: Chat
            if let existing = chat {
                chatForSend = existing
            } else {
                guard let createChat else {
                    throw TapsClientError.invalidResponse("No chat to send to.")
                }
                let created = try await createChat(Self.draftTitle(for: text))
                chat = created
                onChatCreated?(created)
                bump()
                if Task.isCancelled {
                    throw CancellationError()
                }
                chatForSend = created
            }
            targetChat = chatForSend
            let stream = try await service.sendMessage(chatId: chatForSend.id, text: text)
            if Task.isCancelled {
                stream.stop()
                throw CancellationError()
            }
            activity = .answering
            bump()
            do {
                for try await event in stream {
                    if Task.isCancelled {
                        throw CancellationError()
                    }
                    apply(event)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                await handleMidStreamDrop()
                return
            }
            completeSend()
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled {
                return
            }
            await handlePreStreamFailure(
                error,
                text: text,
                chat: targetChat,
                restoreOnFailure: restoreOnFailure
            )
        }
    }

    private func apply(_ event: TurnEvent) {
        let previous = transcript
        var pendingChanged = false
        if case .turnStarted(_, _, _) = event {
            if pendingText != nil {
                pendingText = nil
                pendingChanged = true
            }
            pendingKnownIDs = []
            pendingRestoresToField = false
        }
        transcript.apply(event)
        if transcript != previous || pendingChanged {
            bump()
        }
    }

    private func handlePreStreamFailure(
        _ error: any Error,
        text: String,
        chat: Chat?,
        restoreOnFailure: Bool
    ) async {
        if activity == .stopping || Task.isCancelled {
            return
        }
        if let tapsError = error as? TapsClientError {
            if case .turnInProgress = tapsError {
                if restoreOnFailure {
                    restoreText(text)
                }
                finishFailedSend()
                notice = .stillAnswering
                bump()
                return
            }
            if case .unreachable(_) = tapsError, let chat {
                do {
                    let page = try await service.messages(chatId: chat.id, limit: 50, before: nil)
                    if Task.isCancelled || activity == .stopping {
                        return
                    }
                    let stored = page.messages.contains { message in
                        message.role == .user
                            && !pendingKnownIDs.contains(message.id)
                            && message.text == text
                    }
                    if stored {
                        transcript.merge(page)
                        finishFailedSend()
                        notice = .lostConnection
                        bump()
                        return
                    }
                } catch is CancellationError {
                    return
                } catch {
                    // Fall through and put the text back.
                }
            }
        }
        if restoreOnFailure {
            restoreText(text)
        }
        finishFailedSend()
        notice = .notSent(ConnectionProblem(error))
        bump()
    }

    private func handleMidStreamDrop() async {
        if Task.isCancelled || activity == .stopping {
            return
        }
        if let chat {
            do {
                let page = try await service.messages(chatId: chat.id, limit: 50, before: nil)
                if Task.isCancelled || activity == .stopping {
                    return
                }
                transcript.merge(page)
                bump()
            } catch is CancellationError {
                return
            } catch {
                // Keep what was streamed and still report the lost connection.
            }
        }
        if Task.isCancelled || activity == .stopping {
            return
        }
        notice = .lostConnection
        completeSend()
    }

    private func completeSend() {
        guard activity != .stopping else {
            return
        }
        finishFailedSend()
        bump()
    }

    private func finishFailedSend() {
        pendingText = nil
        pendingKnownIDs = []
        pendingRestoresToField = false
        activity = .idle
    }

    private func finishSettling() {
        stopContext = nil
        pendingText = nil
        pendingKnownIDs = []
        pendingRestoresToField = false
        activity = .idle
        bump()
    }

    private func restoreText(_ text: String) {
        if draftText.isEmpty {
            draftText = text
        } else {
            draftText = text + "\n" + draftText
        }
    }

    private func bump() {
        revision += 1
    }
}
