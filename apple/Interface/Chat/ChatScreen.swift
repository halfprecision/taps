import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

enum ChatConnectivity {
    @MainActor
    static func isUnreachable(workspace: Workspace, model: ChatModel) -> Bool {
        if let problem = workspace.session.sideChatsProblem,
           ConnectionCopy.isUnreachable(problem) {
            return true
        }
        if case .failed(let problem) = model.loadState,
           ConnectionCopy.isUnreachable(problem) {
            return true
        }
        if let problem = workspace.session.tasks.problem,
           ConnectionCopy.isUnreachable(problem) {
            return true
        }
        if let problem = workspace.session.approvals.loadProblem,
           ConnectionCopy.isUnreachable(problem) {
            return true
        }
        if let notice = model.notice {
            switch notice {
            case .notSent(let problem):
                return ConnectionCopy.isUnreachable(problem)
            case .lostConnection:
                return true
            case .stillAnswering, .attachment, .attachmentNotSent:
                return false
            }
        }
        return false
    }
}

struct ChatScreen: View {
    let workspace: Workspace

    @State private var retainedDraft: ChatModel?
    @State private var knownSideChatIDs: [String] = []

    private var place: ChatPlace {
        workspace.router.chatPlace
    }

    private var sideChatIDs: [String] {
        workspace.session.sideChats.map(\.id)
    }

    private var resolvedModel: ChatModel? {
        switch place {
        case .main:
            return workspace.session.mainChat
        case .side(let id):
            return workspace.session.chatModel(forChatId: id)
        case .draft:
            return workspace.session.draftChat ?? retainedDraft
        }
    }

    var body: some View {
        Group {
            if let model = resolvedModel {
                ChatConversation(workspace: workspace, model: model)
                    .id(ObjectIdentifier(model))
            } else {
                MissingChatView(workspace: workspace, place: place)
            }
        }
        .onAppear {
            syncTracking()
        }
        .onChange(of: sideChatIDs) { oldIDs, newIDs in
            handleSideChatChange(oldIDs: oldIDs, newIDs: newIDs)
        }
        .onChange(of: workspace.session.draftChat != nil) { _, present in
            if present, let draft = workspace.session.draftChat {
                retainedDraft = draft
            }
        }
        .onChange(of: place) { _, newPlace in
            if case .draft = newPlace, let draft = workspace.session.draftChat {
                retainedDraft = draft
            }
        }
    }

    private func syncTracking() {
        knownSideChatIDs = sideChatIDs
        if let draft = workspace.session.draftChat {
            retainedDraft = draft
        }
        if case .draft = place, workspace.session.draftChat == nil, retainedDraft == nil {
            _ = workspace.session.startDraft()
            retainedDraft = workspace.session.draftChat
        }
    }

    private func handleSideChatChange(oldIDs: [String], newIDs: [String]) {
        let oldSet = Set(oldIDs)
        let added = newIDs.filter { !oldSet.contains($0) }
        knownSideChatIDs = newIDs
        guard case .draft(let draftID) = workspace.router.chatPlace,
              workspace.session.draftChat == nil,
              let target = resolvedCreatedChatID(in: added) else {
            return
        }
        workspace.router.adoptChat(draftID: draftID, chatId: target)
    }

    private func resolvedCreatedChatID(in added: [String]) -> String? {
        if let createdID = retainedDraft?.chat?.id, added.contains(createdID) {
            return createdID
        }
        return added.first
    }
}

private struct MissingChatView: View {
    let workspace: Workspace
    let place: ChatPlace

    @State private var failed = false
    @State private var attempt = 0

    private struct LoadKey: Hashable {
        let place: ChatPlace
        let attempt: Int
    }

    var body: some View {
        ScreenFrame(title: "Taps", surface: .canvas) {
            VStack {
                if failed {
                    StateNote(
                        kind: .error(message: "This chat couldn't be opened."),
                        retry: {
                            attempt += 1
                        }
                    )
                } else {
                    DelayedWorkRing()
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 80)
        }
        .task(id: LoadKey(place: place, attempt: attempt)) {
            await load()
        }
    }

    @MainActor
    private func load() async {
        if case .side = place {
            await workspace.session.refresh(includingRoutines: false)
        }
        let found: Bool
        switch place {
        case .main:
            found = true
        case .side(let id):
            found = workspace.session.chatModel(forChatId: id) != nil
        case .draft:
            found = workspace.session.draftChat != nil
        }
        if !found {
            failed = true
        }
    }
}

private struct ChatConversation: View {
    let workspace: Workspace
    let model: ChatModel

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isFieldFocused = false
    @State private var isAttachmentPanelOpen = false
    @State private var jumpNotice: String?
    @State private var lastLoadedAt: Date?

    private var headerTitle: String {
        if model.isMain {
            return "Taps"
        }
        if let chatID = model.chat?.id,
           let chat = workspace.session.sideChats.first(where: { $0.id == chatID }) {
            return chat.displayTitle
        }
        return model.title
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: { model.draftText },
            set: { model.draftText = $0 }
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let totalWidth = max(0, proxy.size.width)
            let contentWidth = min(
                GeometryTokens.readingMaxWidth,
                max(0, totalWidth - GeometryTokens.textEdge * 2)
            )
            let bubbleWidth = dynamicTypeSize.isAccessibilitySize
                ? contentWidth
                : max(120, contentWidth * GeometryTokens.ownMessageMaxWidthFactor)
            let reserve = workspace.screenMetrics.bottomReserve(
                isInnerPage: workspace.router.isInnerPage
            )
            ScreenFrame(
                title: headerTitle,
                surface: .canvas,
                leading: AnyView(
                    DrawerButton(workspace: workspace, tab: .chat, isEnabled: !isAttachmentPanelOpen)
                ),
                trailing: AnyView(
                    moreMenu
                        .disabled(isAttachmentPanelOpen)
                )
            ) {
                VStack(spacing: 0) {
                    if case .failed(let problem) = model.loadState,
                       !model.transcript.messages.isEmpty,
                       !ConnectionCopy.isUnreachable(problem) {
                        StateNote(
                            kind: .inline(
                                message: "Can't update.",
                                lastChecked: lastLoadedAt.map(ConnectionCopy.timeText)
                            ),
                            retry: retryConnection
                        )
                    }
                    ChatTimelineView(
                        workspace: workspace,
                        model: model,
                        width: totalWidth,
                        bubbleWidth: bubbleWidth,
                        isFieldFocused: isFieldFocused,
                        showAttachmentPanel: isAttachmentPanelOpen,
                        onCloseAttachment: {
                            setAttachmentPanel(false)
                        },
                        onMissingJump: {
                            jumpNotice = MemoryCopy.sourceGone
                        },
                        onRetry: retryConnection
                    )
                    bottomControls(
                        availableHeight: max(120, proxy.size.height - 180)
                    )
                    .readingColumn()
                    .padding(.horizontal, GeometryTokens.containerEdge)
                    .padding(.bottom, reserve > 0 ? reserve : Spacing.xs)
                    .allowsHitTesting(!isAttachmentPanelOpen)
                    .accessibilityHidden(isAttachmentPanelOpen)
                }
                .background(style.canvas.color)
            }
        }
        .task(id: model.chat?.id) {
            let shouldLoad = await MainActor.run {
                model.loadState == .notLoaded || isFailed
            }
            if shouldLoad {
                await model.load()
            }
        }
        .onAppear {
            serveFocusRequest()
        }
        .onChange(of: model.focusRequest) { _, _ in
            serveFocusRequest()
        }
        .onChange(of: workspace.router.pendingMessageJump) { _, jump in
            if jump != nil {
                jumpNotice = nil
            }
        }
        .onChange(of: model.loadState) { _, state in
            if case .loaded = state {
                lastLoadedAt = Date()
            }
        }
        .onDisappear {
            if isAttachmentPanelOpen {
                workspace.chrome?.modalOverlayCount = max(
                    0,
                    (workspace.chrome?.modalOverlayCount ?? 1) - 1
                )
                workspace.chrome?.modalOverlayClose = nil
                isAttachmentPanelOpen = false
            }
        }
    }

    private var isFailed: Bool {
        if case .failed = model.loadState {
            return true
        }
        return false
    }

    private var moreMenu: some View {
        Menu {
            Button("New chat") {
                _ = workspace.router.startDraft()
                _ = workspace.session.startDraft()
            }
            if !model.isMain, let chatID = model.chat?.id {
                Button("Rename") {
                    workspace.router.presentSheet(.chatRename(chatId: chatID))
                }
            }
            if let chatID = model.chat?.id {
                Button("Export") {
                    workspace.router.presentSheet(
                        .localPreview(.chatExport(chatId: chatID))
                    )
                }
            }
        } label: {
            RoundMenuLabel(symbol: .more, label: "More", surface: .canvas)
        }
    }

    private func bottomControls(availableHeight: CGFloat) -> some View {
        let unreachable = ChatConnectivity.isUnreachable(
            workspace: workspace,
            model: model
        )
        let showsEmptyError = isFailed && model.transcript.messages.isEmpty
        return VStack(alignment: .leading, spacing: Spacing.xs) {
            if unreachable && !showsEmptyError {
                StateNote(kind: .offline, retry: retryConnection)
            }
            if let notice = noticeLine {
                noticeView(notice)
            }
            if let jumpNotice {
                Text(jumpNotice)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Notice: \(jumpNotice)")
            }
            if workspace.router.canReturnToMemory,
               let token = workspace.router.memoryReturnToken {
                HStack {
                    TextAction(title: "Back to Memory") {
                        workspace.memory.updateSearchQuery(token.query)
                        if token.returnToWidePlace {
                            workspace.chrome?.wideDestination = .memory
                        }
                        _ = workspace.router.backToMemory()
                    }
                    Spacer(minLength: 0)
                }
            }
            if model.draftText.count > 32_000 {
                Text("A message can hold 32,000 characters or fewer.")
                    .font(TypeStyle.second)
                    .foregroundStyle(style.danger.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Error: A message can hold 32,000 characters or fewer.")
            }
            QuestionLine(workspace: workspace, chatId: model.chat?.id)
            if !model.waitingAttachments.isEmpty {
                StagedAttachmentStrip(model: model)
            }
            BottomField(
                text: draftBinding,
                variant: .message,
                isFocused: $isFieldFocused,
                surface: .canvas,
                canSend: model.canSend && model.draftText.count <= 32_000,
                isBusy: model.activity == .sending || model.activity == .answering,
                isStopping: model.activity == .stopping,
                hasAttachments: !model.stagedAttachments.isEmpty,
                availableHeight: availableHeight,
                onSend: {
                    model.send()
                },
                onStop: {
                    model.stop()
                },
                onAdd: {
                    setAttachmentPanel(!isAttachmentPanelOpen)
                }
            )
        }
        .padding(.top, Spacing.xs)
    }

    private struct NoticeLine {
        let message: String
        let detail: String?
    }

    private var noticeLine: NoticeLine? {
        guard let notice = model.notice else {
            return nil
        }
        switch notice {
        case .notSent:
            return NoticeLine(
                message: "Not sent. The server didn't answer.",
                detail: nil
            )
        case .lostConnection:
            return NoticeLine(
                message: "The connection was lost. This is what the server saved.",
                detail: nil
            )
        case .stillAnswering:
            return NoticeLine(
                message: "Taps is still answering here. Try again in a moment.",
                detail: nil
            )
        case .attachment(let problem):
            return NoticeLine(message: problem.text, detail: nil)
        case .attachmentNotSent(let problem):
            let failedName = model.stagedAttachments.first { item in
                if case .failed = item.state {
                    return true
                }
                return false
            }?.draft.filename
            let message = failedName.map { "\($0): \(problem.text)" } ?? problem.text
            let hasDraft = !model.draftText.isEmpty || !model.waitingAttachments.isEmpty
            return NoticeLine(
                message: message,
                detail: hasDraft ? "Your message and attachments are still here." : nil
            )
        }
    }

    private func noticeView(_ notice: NoticeLine) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            Text(notice.message)
                .font(TypeStyle.second)
                .foregroundStyle(style.danger.color)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if let detail = notice.detail {
                Text(detail)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(noticeAccessibilityLabel(notice))
    }

    private func noticeAccessibilityLabel(_ notice: NoticeLine) -> String {
        if let detail = notice.detail {
            return "Error: \(notice.message). \(detail)"
        }
        return "Error: \(notice.message)"
    }

    private func setAttachmentPanel(_ open: Bool) {
        guard open != isAttachmentPanelOpen else {
            return
        }
        isAttachmentPanelOpen = open
        if let chrome = workspace.chrome {
            chrome.modalOverlayCount = max(
                0,
                chrome.modalOverlayCount + (open ? 1 : -1)
            )
            if open {
                chrome.modalOverlayClose = {
                    setAttachmentPanel(false)
                }
            } else {
                chrome.modalOverlayClose = nil
            }
        }
    }

    private func serveFocusRequest() {
        guard model.takeFocusRequest() else {
            return
        }
        isFieldFocused = true
    }

    private func retryConnection() {
        Task {
            await workspace.session.refresh(includingRoutines: false)
            await workspace.session.tasks.load()
            await workspace.session.approvals.load()
            if model.loadState == .notLoaded || isFailed {
                await model.load()
            } else {
                await model.reload()
            }
        }
    }
}

private struct ChatTimelineView: View {
    let workspace: Workspace
    let model: ChatModel
    let width: CGFloat
    let bubbleWidth: CGFloat
    let isFieldFocused: Bool
    let showAttachmentPanel: Bool
    let onCloseAttachment: () -> Void
    let onMissingJump: () -> Void
    let onRetry: () -> Void

    @Environment(\.style) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var follow = FollowTracker()
    @State private var scrollViewportHeight: CGFloat = 0
    @State private var lastContentHeight: CGFloat = 0
    @State private var pendingAnchor: String?
    @State private var highlightID: String?
    @State private var finishedLineTurnID: String?
    @State private var answerBlinkToken = 0
    @State private var resolvingJumpID: String?
    @State private var stalledJumpID: String?
    @State private var jumpResolutionTick = 0

    private var rows: [TimelineRow] {
        let chatID = model.chat?.id
        return TimelineBuilder.rows(
            messages: model.transcript.messages,
            tasks: chatID == nil ? [] : Array(workspace.activity.tasks.values),
            chatId: chatID
        )
    }

    private var streamingAssistant: Message? {
        model.transcript.messages.last { message in
            message.role == .assistant && message.status == .streaming
        }
    }

    private var hasStreamingText: Bool {
        guard let streamingAssistant else {
            return false
        }
        return !streamingAssistant.text.isEmpty
    }

    private var activeTurnID: String? {
        if let streamingAssistant {
            return streamingAssistant.turnId
        }
        return model.transcript.messages.last?.turnId
    }

    private var showsBaseAnsweringLine: Bool {
        model.activity == .sending || model.activity == .answering
    }

    private var showsAnsweringLine: Bool {
        guard showsBaseAnsweringLine else {
            return false
        }
        if !hasStreamingText {
            return true
        }
        return !reduceMotion && finishedLineTurnID != activeTurnID
    }

    var body: some View {
        let _ = model.revision
        let _ = workspace.activity.revision
        let currentRows = rows
        ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                if currentRows.isEmpty {
                    if model.loadState == .notLoaded || model.loadState == .loading {
                        loadingView
                    } else if case .failed(let problem) = model.loadState {
                        errorView(problem)
                    } else {
                        emptyView
                    }
                } else {
                    timelineScroll(currentRows: currentRows, proxy: proxy)
                }
                if showAttachmentPanel {
                    AttachmentPanel(
                        workspace: workspace,
                        model: model,
                        onClose: onCloseAttachment
                    )
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if follow.showsNewestButton && !currentRows.isEmpty {
                    RoundAction(
                        symbol: .newest,
                        label: "Go to newest message",
                        surface: .canvas
                    ) {
                        follow.restore()
                        proxy.scrollTo("chat-bottom", anchor: .bottom)
                    }
                    .padding(.trailing, GeometryTokens.newestButtonEdge)
                    .padding(.bottom, Spacing.xs)
                }
            }
            .onChange(of: model.revision) { _, _ in
                if let anchor = pendingAnchor, !model.isLoadingOlder {
                    pendingAnchor = nil
                    proxy.scrollTo(anchor, anchor: .top)
                }
                if workspace.router.pendingMessageJump != nil {
                    requestPendingJumpResolution(proxy)
                }
                if follow.isFollowing, pendingAnchor == nil, !model.isLoadingOlder {
                    proxy.scrollTo("chat-bottom", anchor: .bottom)
                }
            }
            .onChange(of: model.isLoadingOlder) { wasLoading, isLoading in
                if wasLoading && !isLoading, let anchor = pendingAnchor {
                    pendingAnchor = nil
                    proxy.scrollTo(anchor, anchor: .top)
                }
            }
            .onChange(of: model.loadState) { _, newState in
                if case .loaded = newState {
                    if workspace.router.pendingMessageJump != nil {
                        requestPendingJumpResolution(proxy)
                    } else {
                        proxy.scrollTo("chat-bottom", anchor: .bottom)
                    }
                }
            }
            .onChange(of: hasStreamingText) { _, hasText in
                if hasText {
                    answerBlinkToken += 1
                }
            }
            .onAppear {
                if hasStreamingText {
                    finishedLineTurnID = activeTurnID
                }
            }
            .onChange(of: workspace.router.pendingMessageJump) { _, newJump in
                if let newJump {
                    if stalledJumpID != newJump.messageId {
                        stalledJumpID = nil
                    }
                    requestPendingJumpResolution(proxy)
                } else {
                    stalledJumpID = nil
                    resolvingJumpID = nil
                }
            }
            .onChange(of: jumpResolutionTick) { _, _ in
                if workspace.router.pendingMessageJump != nil {
                    requestPendingJumpResolution(proxy)
                }
            }
            .onChange(of: workspace.chrome?.scrollRequest) { _, request in
                guard let request else {
                    return
                }
                switch request {
                case .chatNewest:
                    follow.restore()
                    proxy.scrollTo("chat-bottom", anchor: .bottom)
                    workspace.chrome?.scrollRequest = nil
                case .top(.chat):
                    workspace.chrome?.scrollRequest = nil
                case .top:
                    break
                }
            }
            .task(id: model.chat?.id) {
                await Task.yield()
                await MainActor.run {
                    if workspace.router.pendingMessageJump != nil {
                        requestPendingJumpResolution(proxy)
                    } else if follow.isFollowing {
                        proxy.scrollTo("chat-bottom", anchor: .bottom)
                    }
                }
            }
            .task(id: answerBlinkToken) {
                let shouldWait = await MainActor.run {
                    answerBlinkToken > 0
                }
                guard shouldWait else {
                    return
                }
                do {
                    try await Task.sleep(nanoseconds: 300_000_000)
                } catch {
                    return
                }
                await MainActor.run {
                    finishedLineTurnID = activeTurnID
                }
            }
            .task(id: highlightID) {
                let activeID = await MainActor.run {
                    highlightID
                }
                guard let activeID else {
                    return
                }
                do {
                    try await Task.sleep(nanoseconds: 1_500_000_000)
                } catch {
                    return
                }
                await MainActor.run {
                    if highlightID == activeID {
                        highlightID = nil
                    }
                }
            }
        }
    }

    private var loadingView: some View {
        VStack {
            DelayedWorkRing()
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 80)
    }

    private func errorView(_ problem: ConnectionProblem) -> some View {
        StateNote(
            kind: .error(message: ConnectionCopy.message(problem)),
            retry: onRetry
        )
    }

    private var emptyView: some View {
        let unreachable = ChatConnectivity.isUnreachable(
            workspace: workspace,
            model: model
        )
        let flickState: FlickState = unreachable
            ? .offline
            : (isFieldFocused ? .listening : .idle)
        return VStack(spacing: Spacing.sm) {
            FlickView(
                look: workspace.flick.look,
                state: flickState,
                width: 72
            )
            Text("What's on your mind?")
                .font(TypeStyle.heading)
                .foregroundStyle(style.ink.color)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
        }
        .padding(.horizontal, GeometryTokens.textEdge)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }

    private func timelineScroll(
        currentRows: [TimelineRow],
        proxy: ScrollViewProxy
    ) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: Spacing.md) {
                    if model.transcript.nextBefore != nil || model.isLoadingOlder {
                        earlierRow(proxy: proxy)
                    }
                    ForEach(currentRows) { row in
                        rowView(row, proxy: proxy)
                            .id(row.id)
                    }
                    if showsAnsweringLine {
                        let step = workspace.activity.answerStep(forTurnId: activeTurnID)
                        AnsweringLine(
                            workspace: workspace,
                            step: step,
                            state: step == nil ? .thinking : .working,
                            blinkToken: answerBlinkToken
                        )
                        .id("answer-line")
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("chat-bottom")
                }
                .padding(.top, Spacing.sm)
                .padding(.bottom, Spacing.lg)
                .readingColumn()
                .background {
                    GeometryReader { inner in
                        Color.clear.preference(
                            key: ChatContentFrameKey.self,
                            value: inner.frame(in: .named("chatScroll"))
                        )
                    }
                }
            }
            .coordinateSpace(name: "chatScroll")
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                scrollViewportHeight = height
            }
            .onPreferenceChange(ChatContentFrameKey.self) { rect in
                handleContentFrame(rect)
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 8, coordinateSpace: .local)
                    .onChanged { value in
                        if value.translation.height > 4, !follow.isPausedByDrag {
                            follow.dragUp()
                        }
                    }
                    .onEnded { _ in
                        follow.dragEnded()
                    }
            )
        .scrollDismissesKeyboard(.interactively)
    }

    private func earlierRow(proxy: ScrollViewProxy) -> some View {
        Button {
            guard !model.isLoadingOlder else {
                return
            }
            pendingAnchor = model.transcript.messages.first?.id
            Task {
                await model.loadOlder()
            }
        } label: {
            HStack(spacing: Spacing.xs) {
                if model.isLoadingOlder {
                    WorkRing()
                }
                Text(model.isLoadingOlder ? "Loading earlier messages" : "Show earlier messages")
                    .font(TypeStyle.second)
                    .foregroundStyle(style.link.color)
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .frame(maxWidth: .infinity, minHeight: GeometryTokens.minimumTouch)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainFocusButtonStyle(shape: .row))
    }

    @ViewBuilder
    private func rowView(_ row: TimelineRow, proxy: ScrollViewProxy) -> some View {
        switch row.kind {
        case .timeBreak(let kind):
            TimeBreakRow(kind: kind, date: row.date)
        case .message(let message):
            EquatableView(
                content: ConversationMessageRow(
                    message: message,
                    model: model,
                    workspace: workspace,
                    bubbleWidth: bubbleWidth,
                    isHighlighted: highlightID == message.id,
                    outcomes: outcomeTexts(for: message),
                    canRetry: model.activity == .idle
                        && (message.status == .failed || message.turn?.status == .failed)
                )
            )
        case .task(let task):
            let presentation = workspace.activity.workPresentation(
                for: task,
                now: Date()
            )
            EquatableView(
                content: ConversationTaskRow(
                    task: task,
                    presentation: presentation,
                    workspace: workspace
                )
            )
        }
    }

    private func outcomeTexts(for message: Message) -> [String: String] {
        var result: [String: String] = [:]
        for block in message.blocks {
            guard case .approval(let approvalID, _, _, _, _, _) = block else {
                continue
            }
            if let approval = workspace.activity.approvals[approvalID],
               let text = workspace.activity.outcomeText(for: approval) {
                result[approvalID] = text
            }
        }
        return result
    }

    private func handleContentFrame(_ rect: CGRect) {
        let height = max(0, rect.height)
        let viewport = max(0, scrollViewportHeight)
        let fits = height <= viewport + 1
        let contentGrew = height > lastContentHeight + 0.5
        lastContentHeight = height
        if follow.isFollowing && contentGrew && !fits {
            return
        }
        var next = follow
        next.scrollChanged(
            distanceFromBottom: rect.maxY - viewport,
            contentFits: fits
        )
        if next != follow {
            follow = next
        }
    }

    private func requestPendingJumpResolution(_ proxy: ScrollViewProxy) {
        guard let jump = workspace.router.pendingMessageJump,
              jump.chatId == model.chat?.id else {
            return
        }
        if model.transcript.messages.contains(where: { $0.id == jump.messageId }) {
            consumePendingJump(proxy)
            return
        }
        guard model.loadState == .loaded else {
            return
        }
        if resolvingJumpID == jump.messageId || stalledJumpID == jump.messageId {
            return
        }
        if model.transcript.nextBefore == nil {
            workspace.router.clearPendingMessageJump()
            onMissingJump()
            return
        }
        resolvingJumpID = jump.messageId
        Task { @MainActor in
            var attempts = 0
            while !Task.isCancelled,
                  attempts < 20,
                  let current = workspace.router.pendingMessageJump,
                  current.chatId == jump.chatId,
                  current.messageId == jump.messageId,
                  !model.transcript.messages.contains(where: { $0.id == jump.messageId }),
                  model.transcript.nextBefore != nil {
                let beforeCount = model.transcript.messages.count
                let beforeCursor = model.transcript.nextBefore
                await model.loadOlder()
                attempts += 1
                if model.transcript.messages.count == beforeCount,
                   model.transcript.nextBefore == beforeCursor {
                    stalledJumpID = jump.messageId
                    break
                }
            }
            resolvingJumpID = nil
            jumpResolutionTick += 1
        }
    }

    private func consumePendingJump(_ proxy: ScrollViewProxy) {
        guard let jump = workspace.router.pendingMessageJump,
              jump.chatId == model.chat?.id,
              model.transcript.messages.contains(where: { $0.id == jump.messageId }) else {
            return
        }
        workspace.router.clearPendingMessageJump()
        highlightID = jump.messageId
        proxy.scrollTo(jump.messageId, anchor: .center)
    }
}

private struct ChatContentFrameKey: PreferenceKey {
    static let defaultValue = CGRect.zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

private struct TimeBreakRow: View {
    let kind: TimeBreakKind
    let date: Date

    @Environment(\.style) private var style

    var body: some View {
        Text(text)
            .font(TypeStyle.fixedDigits(TypeStyle.meta))
            .foregroundStyle(style.quiet.color)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, Spacing.xs)
            .accessibilityAddTraits(.isHeader)
    }

    private var text: String {
        let formatter = DateFormatter()
        switch kind {
        case .day:
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            return formatter.string(from: date)
        case .pause:
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            return formatter.string(from: date)
        }
    }
}

private struct AnsweringLine: View {
    let workspace: Workspace
    let step: String?
    let state: FlickState
    let blinkToken: Int

    @Environment(\.style) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt = Date()
    @State private var eventKind: FlickEventKind?
    @State private var eventToken = 0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1, paused: false)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(startedAt))
            HStack(spacing: Spacing.sm) {
                FlickView(
                    look: workspace.flick.look,
                    state: state,
                    width: 28,
                    externalEvent: eventKind,
                    externalEventToken: eventToken
                )
                Text(ThinkingPresentation.text(step: step, elapsed: elapsed))
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.vertical, Spacing.xs)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(ThinkingPresentation.text(step: step, elapsed: elapsed))
        }
        .onAppear {
            startedAt = Date()
            if !reduceMotion {
                eventKind = .glance
                eventToken += 1
            }
        }
        .onChange(of: step) { oldStep, newStep in
            guard oldStep != newStep, !reduceMotion else {
                return
            }
            eventKind = .glance
            eventToken += 1
        }
        .onChange(of: blinkToken) { _, newValue in
            guard newValue > 0, !reduceMotion else {
                return
            }
            eventKind = .blink
            eventToken += 1
        }
    }
}

private struct StagedAttachmentStrip: View {
    let model: ChatModel

    @Environment(\.style) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.xs) {
                ForEach(model.waitingAttachments) { attachment in
                    attachmentTile(attachment)
                }
            }
            .padding(.top, Spacing.xs)
            .padding(.trailing, Spacing.md)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func attachmentTile(_ attachment: StagedAttachment) -> some View {
        let isImage = attachment.draft.mimeType.lowercased().hasPrefix("image/")
        return ZStack(alignment: .topTrailing) {
            Group {
                if isImage {
                    LocalImageThumbnail(
                        data: attachment.draft.data,
                        side: GeometryTokens.attachmentTile,
                        cornerRadius: Radius.row
                    )
                } else {
                    VStack(spacing: Spacing.xxs) {
                        Icon(
                            symbol: .file,
                            size: GeometryTokens.rowIconSize,
                            scalesWithText: false
                        )
                        .foregroundStyle(style.quiet.color)
                        Text(attachment.draft.filename)
                            .font(TypeStyle.meta)
                            .foregroundStyle(style.ink.color)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(Spacing.xxs)
                    .frame(
                        width: GeometryTokens.attachmentTile,
                        height: GeometryTokens.attachmentTile
                    )
                    .background(
                        style.field.color,
                        in: TokenShape(spec: ContinuousShapeSpec(radius: Radius.row))
                    )
                }
            }
            .frame(
                width: GeometryTokens.attachmentTile,
                height: GeometryTokens.attachmentTile
            )
            .overlay(alignment: .bottomLeading) {
                if case .failed = attachment.state {
                    Icon(
                        symbol: .failed,
                        size: GeometryTokens.arrowIcon,
                        scalesWithText: false
                    )
                    .foregroundStyle(style.danger.color)
                    .padding(Spacing.xxs)
                }
            }
            Button {
                model.removeAttachment(id: attachment.id)
            } label: {
                ZStack {
                    Circle()
                        .fill(style.canvas.color)
                    Icon(
                        symbol: .close,
                        size: 11,
                        weight: .semibold,
                        scalesWithText: false
                    )
                    .foregroundStyle(style.ink.color)
                }
                .frame(width: 24, height: 24)
                .frame(
                    width: GeometryTokens.attachmentRemoveArea,
                    height: GeometryTokens.attachmentRemoveArea
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainFocusButtonStyle(shape: .row))
            .accessibilityLabel("Remove \(attachment.draft.filename)")
        }
        .frame(
            width: GeometryTokens.attachmentTile,
            height: GeometryTokens.attachmentTile
        )
    }
}
