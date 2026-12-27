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
        case attachment(AttachmentProblem)
        case attachmentNotSent(AttachmentProblem)
    }

    public static let maxAttachments = 10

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
    public private(set) var focusRequest = 0
    public private(set) var stagedAttachments: [StagedAttachment] = []
    @ObservationIgnored private var handledFocusRequest = 0

    @ObservationIgnored var onChatCreated: (@MainActor (Chat) -> Void)?

    public var title: String {
        chat?.displayTitle ?? "New chat"
    }

    public var waitingAttachments: [StagedAttachment] {
        let activeIDs = Set(runningSend?.stagedIDs ?? [])
        return stagedAttachments.filter { !activeIDs.contains($0.id) }
    }

    public var canSend: Bool {
        activity == .idle
            && draftText.count <= 32000
            && (!draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !stagedAttachments.isEmpty)
    }

    private let service: any TapsService
    private let createChat: (@MainActor (String) async throws -> Chat)?
    private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var sendTask: Task<Void, Never>?
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    private var runningSend: RunningSend?
    @ObservationIgnored private var stopContext: StopContext?

    private struct RunningSend: Sendable {
        let text: String
        var restoresToField: Bool
        let stagedIDs: [UUID]
        let blocks: [AttachmentReference]
        var knownIDs: Set<String>
        var attachmentIDs: [String]
        var turnId: String? = nil

        var hasAttachments: Bool {
            !stagedIDs.isEmpty || !blocks.isEmpty
        }

        func isStored(_ message: Message) -> Bool {
            guard message.role == .user, !knownIDs.contains(message.id) else {
                return false
            }
            if hasAttachments {
                guard !attachmentIDs.isEmpty else {
                    return false
                }
                return message.attachments.map(\.attachmentId) == attachmentIDs
            }
            return message.text == text
        }
    }

    private struct StopContext: Sendable {
        let send: RunningSend?
        var canceledTurnId: String? = nil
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

    public func prepareDraft(_ text: String) {
        if draftText.isEmpty {
            draftText = text
        } else {
            draftText += "\n" + text
        }
        focusRequest += 1
    }

    public func takeFocusRequest() -> Bool {
        guard focusRequest > handledFocusRequest else {
            return false
        }
        handledFocusRequest = focusRequest
        return true
    }

    public func stage(_ result: Result<AttachmentDraft, AttachmentProblem>) {
        switch result {
        case .failure(let problem):
            notice = .attachment(problem)
            bump()
        case .success(let draft):
            if stagedAttachments.count >= Self.maxAttachments {
                notice = .attachment(.tooMany)
                bump()
                return
            }
            if draft.data.isEmpty {
                notice = .attachment(.empty)
                bump()
                return
            }
            if draft.data.count > AttachmentDraft.maxBytes {
                notice = .attachment(.tooLarge)
                bump()
                return
            }
            stagedAttachments.append(StagedAttachment(draft: draft))
            if case .some(.attachment(_)) = notice {
                notice = nil
            }
            bump()
        }
    }

    public func removeAttachment(id: UUID) {
        if runningSend?.stagedIDs.contains(id) == true {
            return
        }
        guard let index = stagedAttachments.firstIndex(where: { $0.id == id }) else {
            return
        }
        let removed = stagedAttachments.remove(at: index)
        deleteUploaded(removed)
        bump()
    }

    public func removeWaitingAttachments() {
        let activeIDs = Set(runningSend?.stagedIDs ?? [])
        let removed = stagedAttachments.filter { !activeIDs.contains($0.id) }
        stagedAttachments.removeAll { !activeIDs.contains($0.id) }
        for item in removed {
            deleteUploaded(item)
        }
        if !removed.isEmpty {
            bump()
        }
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

    /// Loads any remaining older message pages so exports include the full
    /// conversation rather than only the currently scrolled window.
    public func loadAllMessagesForExport() async throws -> [Message] {
        guard let chat else {
            return transcript.messages
        }
        var exportTranscript = transcript
        if loadState != .loaded
            || (exportTranscript.messages.isEmpty && exportTranscript.nextBefore == nil) {
            let newest = try await service.messages(chatId: chat.id, limit: 50, before: nil)
            exportTranscript.merge(newest)
        }
        var seenCursors: Set<Int> = []
        let maxPages = 500
        while let before = exportTranscript.nextBefore,
              seenCursors.insert(before).inserted,
              seenCursors.count <= maxPages {
            try Task.checkCancellation()
            let page = try await service.messages(chatId: chat.id, limit: 50, before: before)
            let previousCount = exportTranscript.messages.count
            exportTranscript.merge(page)
            if page.messages.isEmpty
                || (exportTranscript.messages.count == previousCount
                    && exportTranscript.nextBefore == before) {
                break
            }
        }
        return exportTranscript.messages
    }

    public func send() {
        guard canSend else {
            return
        }
        let text = draftText
        let stagedIDs = stagedAttachments.map(\.id)
        draftText = ""
        startSend(
            text: text,
            restoreOnFailure: true,
            stagedIDs: stagedIDs,
            blocks: []
        )
    }

    public func sendAgain(_ message: Message) {
        guard activity == .idle,
              message.role == .user,
              message.status == .failed || message.turn?.status == .failed else {
            return
        }
        let text = message.text
        let blocks = message.attachments
        guard text.count <= 32000,
              (!blocks.isEmpty
                || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) else {
            return
        }
        startSend(
            text: text,
            restoreOnFailure: false,
            stagedIDs: [],
            blocks: blocks
        )
    }

    public func stop() {
        guard activity == .sending || activity == .answering else {
            return
        }
        let turnId = runningSend?.turnId
        activity = .stopping
        stopContext = StopContext(send: runningSend, canceledTurnId: turnId)
        bump()
        settleTask?.cancel()
        if let turnId {
            let service = self.service
            Task {
                try? await service.cancelTurn(id: turnId)
            }
        }
        sendTask?.cancel()
        sendTask = nil
        settleTask = Task { [weak self] in
            guard let self else {
                return
            }
            await self.settle()
        }
    }

    /// Reloads the newest page once the chat is idle, waiting if a turn is still running.
    public func reloadWhenIdle() async {
        repeat {
            while activity != .idle {
                await Task.yield()
                do {
                    try await sleep(.milliseconds(100))
                } catch {
                    return
                }
            }
            if Task.isCancelled {
                return
            }
            await reload()
            // A turn that started meanwhile made the reload drop its page: wait again.
        } while activity != .idle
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
        var canceledTurnId = context?.canceledTurnId
        guard let chat else {
            if let send = context?.send, send.restoresToField {
                restoreText(send.text)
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
                if canceledTurnId == nil, let send = context?.send {
                    let matched = transcript.messages.last { send.isStored($0) }
                    if let matched,
                       matched.turn?.status == .running
                        || transcript.messages.contains(where: {
                            $0.turnId == matched.turnId && $0.status == .streaming
                        }) {
                        canceledTurnId = matched.turnId
                        try? await service.cancelTurn(id: matched.turnId)
                    }
                }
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
        if let send = context?.send {
            let stored = transcript.messages.contains { send.isStored($0) }
            if stored {
                consumeStaged(send.stagedIDs)
            } else {
                if !send.blocks.isEmpty {
                    deleteUploads(send.attachmentIDs)
                }
                if send.restoresToField {
                    restoreText(send.text)
                }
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

    private func startSend(
        text: String,
        restoreOnFailure: Bool,
        stagedIDs: [UUID],
        blocks: [AttachmentReference]
    ) {
        notice = nil
        pendingText = text
        runningSend = RunningSend(
            text: text,
            restoresToField: restoreOnFailure,
            stagedIDs: stagedIDs,
            blocks: blocks,
            knownIDs: Set(transcript.messages.map(\.id)),
            attachmentIDs: []
        )
        activity = .sending
        bump()
        sendTask = Task { [weak self] in
            guard let self else {
                return
            }
            await self.performSend()
        }
    }

    private func performSend() async {
        guard let send = runningSend else {
            return
        }
        var targetChat: Chat? = nil
        do {
            let chatForSend: Chat
            if let existing = chat {
                chatForSend = existing
            } else {
                guard let createChat else {
                    throw TapsClientError.invalidResponse("No chat to send to.")
                }
                let created = try await createChat(Self.draftTitle(for: send.text))
                chat = created
                onChatCreated?(created)
                bump()
                if Task.isCancelled {
                    throw CancellationError()
                }
                chatForSend = created
            }
            targetChat = chatForSend
            if send.hasAttachments {
                do {
                    try await uploadAttachments(chatId: chatForSend.id)
                } catch is CancellationError {
                    return
                } catch {
                    if Task.isCancelled {
                        return
                    }
                    await handleUploadFailure(error)
                    return
                }
            }
            if Task.isCancelled {
                throw CancellationError()
            }
            let attachmentIDs = runningSend?.attachmentIDs ?? []
            let stream = try await service.sendMessage(
                chatId: chatForSend.id,
                text: send.text,
                attachmentIds: attachmentIDs
            )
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
            await handlePreStreamFailure(error, chat: targetChat)
        }
    }

    private func uploadAttachments(chatId: String) async throws {
        guard let send = runningSend else {
            return
        }
        if !send.stagedIDs.isEmpty {
            try await uploadStaged(send, chatId: chatId)
        } else if !send.blocks.isEmpty {
            try await uploadBlocks(send, chatId: chatId)
        }
    }

    private func uploadStaged(_ send: RunningSend, chatId: String) async throws {
        var ids: [String] = []
        for id in send.stagedIDs {
            if Task.isCancelled {
                throw CancellationError()
            }
            guard let index = stagedAttachments.firstIndex(where: { $0.id == id }) else {
                continue
            }
            switch stagedAttachments[index].state {
            case .uploaded(let attachment):
                ids.append(attachment.id)
                continue
            case .idle, .uploading, .failed:
                break
            }
            stagedAttachments[index].state = .uploading
            bump()
            let draft = stagedAttachments[index].draft
            do {
                let uploaded = try await service.uploadAttachment(
                    filename: draft.filename,
                    mimeType: draft.mimeType,
                    data: draft.data,
                    chatId: chatId
                )
                if Task.isCancelled {
                    throw CancellationError()
                }
                if let currentIndex = stagedAttachments.firstIndex(where: { $0.id == id }) {
                    stagedAttachments[currentIndex].state = .uploaded(uploaded)
                }
                ids.append(uploaded.id)
                bump()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled {
                    throw CancellationError()
                }
                if let currentIndex = stagedAttachments.firstIndex(where: { $0.id == id }) {
                    stagedAttachments[currentIndex].state = .failed(AttachmentProblem(error))
                }
                bump()
                throw error
            }
        }
        runningSend?.attachmentIDs = ids
    }

    private func uploadBlocks(_ send: RunningSend, chatId: String) async throws {
        var ids: [String] = []
        do {
            for block in send.blocks {
                if Task.isCancelled {
                    throw CancellationError()
                }
                let data = try await service.downloadAttachment(id: block.attachmentId)
                if Task.isCancelled {
                    throw CancellationError()
                }
                let uploaded = try await service.uploadAttachment(
                    filename: block.filename,
                    mimeType: block.mimeType,
                    data: data,
                    chatId: chatId
                )
                if Task.isCancelled {
                    deleteUploads([uploaded.id])
                    throw CancellationError()
                }
                ids.append(uploaded.id)
            }
            runningSend?.attachmentIDs = ids
        } catch {
            deleteUploads(ids)
            throw error
        }
    }

    private func apply(_ event: TurnEvent) {
        let previous = transcript
        var pendingChanged = false
        if case .turnStarted(let turnId, _, _) = event {
            runningSend?.turnId = turnId
            if pendingText != nil {
                pendingText = nil
                pendingChanged = true
            }
            runningSend?.knownIDs = []
            runningSend?.restoresToField = false
            if consumeRunningStaged() {
                pendingChanged = true
            }
        }
        transcript.apply(event)
        if transcript != previous || pendingChanged {
            bump()
        }
    }

    private func handleUploadFailure(_ error: any Error) async {
        if activity == .stopping || Task.isCancelled {
            return
        }
        let problem = AttachmentProblem(error)
        if let send = runningSend {
            if !send.blocks.isEmpty {
                deleteUploads(send.attachmentIDs)
            }
            if send.restoresToField {
                restoreText(send.text)
            }
        }
        finishFailedSend()
        notice = .attachmentNotSent(problem)
        bump()
    }

    private func handlePreStreamFailure(_ error: any Error, chat: Chat?) async {
        if activity == .stopping || Task.isCancelled {
            return
        }
        guard let send = runningSend else {
            return
        }
        if let tapsError = error as? TapsClientError {
            if case .turnInProgress = tapsError {
                if send.restoresToField {
                    restoreText(send.text)
                }
                if !send.blocks.isEmpty {
                    deleteUploads(send.attachmentIDs)
                }
                finishFailedSend()
                notice = .stillAnswering
                bump()
                return
            }
            if case .server(status: let status, code: _, message: let message) = tapsError,
               status == 400 || status == 404,
               send.hasAttachments,
               !send.attachmentIDs.isEmpty {
                resetSnapshotToIdle(send.stagedIDs)
                if !send.blocks.isEmpty {
                    deleteUploads(send.attachmentIDs)
                }
                if send.restoresToField {
                    restoreText(send.text)
                }
                finishFailedSend()
                notice = .attachmentNotSent(.rejected(message))
                bump()
                return
            }
            if case .unreachable(_) = tapsError, let chat {
                if !send.hasAttachments || !send.attachmentIDs.isEmpty {
                    do {
                        let page = try await service.messages(
                            chatId: chat.id,
                            limit: 50,
                            before: nil
                        )
                        if Task.isCancelled || activity == .stopping {
                            return
                        }
                        let stored = page.messages.last(where: { send.isStored($0) })
                        if let stored {
                            runningSend?.turnId = stored.turnId
                            transcript.merge(page)
                            bump()
                            let hasStreaming = page.messages.contains {
                                $0.turnId == stored.turnId && $0.status == .streaming
                            }
                            if stored.turn?.status == .running || hasStreaming {
                                await recoverStoredTurn(chat: chat, initialPage: page)
                                return
                            }
                            consumeStaged(send.stagedIDs)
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
        }
        if send.restoresToField {
            restoreText(send.text)
        }
        if !send.blocks.isEmpty {
            deleteUploads(send.attachmentIDs)
        }
        finishFailedSend()
        notice = .notSent(ConnectionProblem(error))
        bump()
    }

    private func handleMidStreamDrop() async {
        if Task.isCancelled || activity == .stopping {
            return
        }
        guard let chat else {
            if Task.isCancelled || activity == .stopping {
                return
            }
            consumeRunningStaged()
            notice = .lostConnection
            completeSend()
            return
        }
        await recoverStoredTurn(chat: chat, initialPage: nil)
    }

    private func recoverStoredTurn(chat: Chat, initialPage: MessagePage?) async {
        var attempts = 0
        while attempts < 60 {
            if Task.isCancelled || activity == .stopping {
                return
            }
            if attempts > 0 || initialPage == nil {
                let page: MessagePage
                do {
                    page = try await service.messages(chatId: chat.id, limit: 50, before: nil)
                } catch is CancellationError {
                    return
                } catch {
                    break
                }
                if Task.isCancelled || activity == .stopping {
                    return
                }
                transcript.merge(page)
                bump()
            }

            let target: Message?
            if let activeTurnId = runningSend?.turnId {
                target = transcript.messages.last { $0.role == .user && $0.turnId == activeTurnId }
            } else if let send = runningSend {
                target = transcript.messages.last { send.isStored($0) }
            } else {
                target = nil
            }
            if let target {
                runningSend?.turnId = target.turnId
            }
            let turnId = runningSend?.turnId ?? target?.turnId
            let hasStreaming = turnId.map { id in
                transcript.messages.contains { $0.turnId == id && $0.status == .streaming }
            } ?? false
            let stillRunning = target?.turn?.status == .running || hasStreaming
            if !stillRunning {
                if target?.turn?.status == .completed {
                    consumeRunningStaged()
                    notice = nil
                    completeSend()
                    return
                }
                break
            }
            attempts += 1
            if attempts >= 60 {
                break
            }
            do {
                try await sleep(.milliseconds(500))
            } catch is CancellationError {
                return
            } catch {
                break
            }
            if Task.isCancelled || activity == .stopping {
                return
            }
        }
        if Task.isCancelled || activity == .stopping {
            return
        }
        consumeRunningStaged()
        notice = .lostConnection
        completeSend()
    }

    private func completeSend() {
        guard activity != .stopping else {
            return
        }
        consumeRunningStaged()
        finishFailedSend()
        bump()
    }

    private func finishFailedSend() {
        pendingText = nil
        runningSend = nil
        resetUploadingToIdle()
        activity = .idle
    }

    private func finishSettling() {
        stopContext = nil
        pendingText = nil
        runningSend = nil
        resetUploadingToIdle()
        activity = .idle
        bump()
    }

    @discardableResult
    private func consumeRunningStaged() -> Bool {
        guard let send = runningSend else {
            return false
        }
        return consumeStaged(send.stagedIDs)
    }

    @discardableResult
    private func consumeStaged(_ ids: [UUID]) -> Bool {
        let target = Set(ids)
        guard !target.isEmpty else {
            return false
        }
        let before = stagedAttachments.count
        stagedAttachments.removeAll { target.contains($0.id) }
        return stagedAttachments.count != before
    }

    private func resetSnapshotToIdle(_ ids: [UUID]) {
        let target = Set(ids)
        for index in stagedAttachments.indices where target.contains(stagedAttachments[index].id) {
            stagedAttachments[index].state = .idle
        }
    }

    private func resetUploadingToIdle() {
        for index in stagedAttachments.indices {
            if case .uploading = stagedAttachments[index].state {
                stagedAttachments[index].state = .idle
            }
        }
    }

    private func restoreText(_ text: String) {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return
        }
        if draftText.isEmpty {
            draftText = text
        } else {
            draftText = text + "\n" + draftText
        }
    }

    private func deleteUploaded(_ item: StagedAttachment) {
        guard case .uploaded(let attachment) = item.state else {
            return
        }
        deleteUploads([attachment.id])
    }

    private func deleteUploads(_ ids: [String]) {
        guard !ids.isEmpty else {
            return
        }
        let service = service
        Task.detached {
            for id in ids {
                try? await service.deleteAttachment(id: id)
            }
        }
    }

    private func bump() {
        revision += 1
    }
}
