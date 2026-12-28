import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

struct TaskDetailScreen: View {
    let taskId: String
    let workspace: Workspace

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showEarlierSteps = false
    @State private var showPrompt = false
    @State private var confirmDelete = false
    @State private var isWorking = false
    @State private var localProblem: String?
    @State private var isReviewLoading = false
    @State private var hasShownTask = false
    @State private var lastLoadedAt: Date?
    @State private var watchAttempt = 0

    private struct WatchKey: Hashable {
        let taskId: String
        let attempt: Int
    }

    private var liveTask: TaskListItem? {
        workspace.session.tasks.task(id: taskId) ?? workspace.activity.task(id: taskId)
    }

    private var detail: TaskDetail? {
        guard let detail = workspace.session.tasks.detail,
              detail.task.id == taskId else {
            return nil
        }
        return detail
    }

    private var task: TaskListItem? {
        liveTask ?? detail?.task.item
    }

    private var headerMoreActions: Bool {
        linkedChatPlace != nil || (task?.status.isFinished == true)
    }

    private var linkedChatPlace: ChatPlace? {
        guard let chatID = task?.chatId else {
            return nil
        }
        if workspace.session.mainChat.chat?.id == chatID {
            return .main
        }
        if workspace.session.sideChats.contains(where: { $0.id == chatID }) {
            return .side(id: chatID)
        }
        if workspace.session.chatModel(forChatId: chatID) != nil {
            return .side(id: chatID)
        }
        return nil
    }

    private var linkedChatTitle: String? {
        guard let chatID = task?.chatId else {
            return nil
        }
        if workspace.session.mainChat.chat?.id == chatID {
            return "Taps"
        }
        return workspace.session.sideChats.first(where: { $0.id == chatID })?.displayTitle
    }

    private var actionProblem: String? {
        localProblem ?? workspace.session.tasks.actionProblem
    }

    private var hidesBack: Bool {
        workspace.isSplitFirstDetail(tab: .tasks, route: .task(id: taskId))
    }

    var body: some View {
        ScreenFrame(
            title: "Task",
            surface: .canvas,
            leading: hidesBack
                ? nil
                : AnyView(
                    RoundAction(
                        symbol: .back,
                        label: "Back",
                        surface: .canvas
                    ) {
                        _ = workspace.router.pop()
                    }
                ),
            trailing: AnyView(headerTrailing)
        ) {
            content
        }
        .task(id: WatchKey(taskId: taskId, attempt: watchAttempt)) {
            await workspace.session.tasks.watchDetail(id: taskId)
        }
        .onAppear {
            if task != nil {
                hasShownTask = true
            }
        }
        .onChange(of: task?.id) { _, newID in
            if newID != nil {
                hasShownTask = true
            }
        }
        .onChange(of: detail) { _, newDetail in
            if newDetail?.task.id == taskId {
                lastLoadedAt = Date()
            }
        }
        .deleteConfirmation(
            isPresented: $confirmDelete,
            name: task?.title ?? "task",
            whatIsLost: "This removes the task and its history."
        ) {
            deleteTask()
        }
    }

    @ViewBuilder
    private var headerTrailing: some View {
        if headerMoreActions {
            Menu {
                if linkedChatPlace != nil {
                    Button("Open chat") {
                        openLinkedChat()
                    }
                }
                if task?.status.isFinished == true {
                    Button("Delete", role: .destructive) {
                        confirmDelete = true
                    }
                }
            } label: {
                RoundMenuLabel(symbol: .more, label: "More", surface: .canvas)
            }
        } else {
            EmptyView()
        }
    }

    @ViewBuilder
    private var content: some View {
        if let task {
            VStack(spacing: 0) {
                if let problem = workspace.session.tasks.detailProblem {
                    if ConnectionCopy.isUnreachable(text: problem) {
                        StateNote(kind: .offline, retry: retryDetail)
                    } else {
                        StateNote(
                            kind: .inline(
                                message: "Can't update.",
                                lastChecked: lastLoadedAt.map(ConnectionCopy.timeText)
                            ),
                            retry: retryDetail
                        )
                    }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: Spacing.md) {
                        taskBody(task: task)
                    }
                    .padding(.horizontal, GeometryTokens.textEdge)
                    .padding(.top, Spacing.lg)
                    .padding(.bottom, Spacing.xl)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .readingColumn()
                }
                footer(task: task)
            }
        } else if let problem = workspace.session.tasks.detailProblem {
            if ConnectionCopy.isUnreachable(text: problem) {
                StateNote(kind: .offline, retry: retryDetail)
                    .fillsPage()
            } else {
                StateNote(
                    kind: .error(message: ConnectionCopy.message(text: problem)),
                    retry: retryDetail
                )
            }
        } else if hasShownTask {
            StateNote(
                kind: .error(message: "That task no longer exists."),
                retry: nil
            )
        } else {
            VStack {
                DelayedWorkRing()
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 80)
        }
    }

    @ViewBuilder
    private func taskBody(task: TaskListItem) -> some View {
        let presentation = workspace.activity.workPresentation(
            for: task,
            now: Date()
        )
        Text(task.title)
            .font(TypeStyle.docTitle)
            .foregroundStyle(style.ink.color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        HStack(alignment: .top, spacing: Spacing.xs) {
            WorkStatusGlyph(sign: presentation.sign, tone: presentation.tone)
                .frame(width: 24, height: 24, alignment: .center)
            Text(presentation.text)
                .font(TypeStyle.title)
                .foregroundStyle(statusColor(for: presentation.tone).color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Status: \(presentation.text)")

        if let linkedTitle = linkedChatTitle {
            HStack(spacing: Spacing.sm) {
                Text("From chat")
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                Spacer(minLength: Spacing.xs)
                TextAction(title: linkedTitle) {
                    openLinkedChat()
                }
            }
        }

        if let connector = failedConnector(for: task) {
            TextAction(title: "Check connection") {
                workspace.router.presentSheet(.connector(id: connector.id))
            }
        }

        if let result = resultText(task: task), !result.isEmpty {
            ReadingText(text: result)
        }

        let events = detail?.events ?? []
        if !events.isEmpty {
            TaskDisclosureRow(
                title: eventsTitle(count: events.count),
                isExpanded: showEarlierSteps
            ) {
                showEarlierSteps.toggle()
            }
            if showEarlierSteps {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    ForEach(events) { event in
                        TaskEventRow(event: event)
                    }
                }
                .padding(.leading, Spacing.sm)
            }
        }

        if let prompt = detail?.task.prompt, !prompt.isEmpty {
            TaskDisclosureRow(
                title: "What you asked",
                isExpanded: showPrompt
            ) {
                showPrompt.toggle()
            }
            if showPrompt {
                Text(verbatim: prompt)
                    .font(TypeStyle.body)
                    .foregroundStyle(style.ink.color)
                    .readingLeading()
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, Spacing.sm)
            }
        }

        if let problem = actionProblem, !problem.isEmpty {
            Text(problem)
                .font(TypeStyle.second)
                .foregroundStyle(style.danger.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Error: \(problem)")
        }
    }

    private func statusColor(for tone: ActivityTone) -> StyleChannels {
        switch tone {
        case .waiting:
            return style.waiting
        case .quiet:
            return style.quiet
        case .danger:
            return style.danger
        }
    }

    private func retryDetail() {
        watchAttempt += 1
    }

    private func resultText(task: TaskListItem) -> String? {
        if let result = detail?.task.result, !result.isEmpty {
            return result
        }
        if task.status == .completed, let summary = task.summary, !summary.isEmpty {
            return summary
        }
        return nil
    }

    private func eventsTitle(count: Int) -> String {
        let unit = count == 1 ? "earlier step" : "earlier steps"
        return "\(count) \(unit)"
    }

    private func failedConnector(for task: TaskListItem) -> Connector? {
        guard task.status == .failed,
              let message = task.error?.message,
              !message.isEmpty else {
            return nil
        }
        return workspace.connectors.connectors.first { connector in
            !connector.name.isEmpty
                && message.localizedCaseInsensitiveContains(connector.name)
        }
    }

    @ViewBuilder
    private func footer(task: TaskListItem) -> some View {
        let actions = footerActions(for: task)
        VStack(spacing: 0) {
            Rectangle()
                .fill(style.line.color)
                .frame(height: style.hairlineWidth)
            if actions.second != nil {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: Spacing.xs) {
                        actionButton(actions.main)
                        actionButton(actions.second)
                    }
                } else {
                    HStack(spacing: Spacing.xs) {
                        actionButton(actions.second)
                        actionButton(actions.main)
                    }
                }
            } else {
                actionButton(actions.main)
            }
        }
        .padding(.horizontal, GeometryTokens.textEdge)
        .padding(.top, Spacing.sm)
        .padding(.bottom, Spacing.md)
        .background(style.canvas.color)
    }

    private struct FooterAction {
        let title: String
        let role: CommitRole
        let isEnabled: Bool
        let isBusy: Bool
        let action: () -> Void
    }

    private struct FooterActions {
        let main: FooterAction
        let second: FooterAction?
    }

    private func footerActions(for task: TaskListItem) -> FooterActions {
        switch task.status {
        case .waitingApproval:
            let main = FooterAction(
                title: "Review",
                role: .primary,
                isEnabled: !isWorking && !isReviewLoading,
                isBusy: isReviewLoading,
                action: { reviewTask() }
            )
            let second = FooterAction(
                title: "Stop task",
                role: .secondary,
                isEnabled: !isWorking && !isReviewLoading,
                isBusy: isWorking,
                action: { stopTask() }
            )
            return FooterActions(main: main, second: second)
        case .queued, .running:
            let main = FooterAction(
                title: "Stop task",
                role: .secondary,
                isEnabled: !isWorking,
                isBusy: isWorking,
                action: { stopTask() }
            )
            return FooterActions(main: main, second: nil)
        case .completed:
            let main = FooterAction(
                title: "Ask about this",
                role: .primary,
                isEnabled: true,
                isBusy: false,
                action: { askAboutTask(task) }
            )
            let second = FooterAction(
                title: "Run again",
                role: .secondary,
                isEnabled: true,
                isBusy: false,
                action: { runAgain(task) }
            )
            return FooterActions(main: main, second: second)
        case .failed, .canceled, .unknown:
            let main = FooterAction(
                title: "Run again",
                role: .primary,
                isEnabled: true,
                isBusy: false,
                action: { runAgain(task) }
            )
            let second = FooterAction(
                title: "Ask about this",
                role: .secondary,
                isEnabled: true,
                isBusy: false,
                action: { askAboutTask(task) }
            )
            return FooterActions(main: main, second: second)
        }
    }

    private func actionButton(_ action: FooterAction?) -> some View {
        Group {
            if let action {
                CommitAction(
                    title: action.title,
                    role: action.role,
                    isEnabled: action.isEnabled,
                    isBusy: action.isBusy,
                    expands: true,
                    action: action.action
                )
            }
        }
    }

    private func reviewTask() {
        localProblem = nil
        if let pending = workspace.activity.pendingApprovals.first(where: { $0.taskId == taskId })
            ?? workspace.session.approvals.pending(taskId: taskId).first {
            workspace.router.presentSheet(.question(approvalId: pending.id))
            return
        }
        isReviewLoading = true
        Task {
            await workspace.session.approvals.load()
            await workspace.session.tasks.load()
            await MainActor.run {
                isReviewLoading = false
                if let pending = workspace.activity.pendingApprovals.first(where: { $0.taskId == taskId })
                    ?? workspace.session.approvals.pending(taskId: taskId).first {
                    workspace.router.presentSheet(.question(approvalId: pending.id))
                } else {
                    localProblem = "The question couldn't be loaded. Try again."
                }
            }
        }
    }

    private func stopTask() {
        guard !isWorking else {
            return
        }
        localProblem = nil
        workspace.session.tasks.clearActionProblem()
        isWorking = true
        Task {
            let success = await workspace.session.tasks.cancel(id: taskId)
            await MainActor.run {
                isWorking = false
                if !success {
                    localProblem = workspace.session.tasks.actionProblem
                        ?? "The task couldn't be stopped. Try again."
                }
            }
        }
    }

    private func deleteTask() {
        guard !isWorking else {
            return
        }
        localProblem = nil
        workspace.session.tasks.clearActionProblem()
        isWorking = true
        Task {
            let success = await workspace.session.tasks.delete(id: taskId)
            await MainActor.run {
                isWorking = false
                if success {
                    _ = workspace.router.pop()
                } else {
                    localProblem = workspace.session.tasks.actionProblem
                        ?? "The task couldn't be deleted. Try again."
                }
            }
        }
    }

    private func runAgain(_ task: TaskListItem) {
        let prompt = detail?.task.prompt ?? task.title
        workspace.newTaskSeed = TaskFormSeed(title: task.title, prompt: prompt)
        workspace.router.presentSheet(.newTask)
    }

    private func askAboutTask(_ task: TaskListItem) {
        let place = linkedChatPlace ?? .main
        let chatModel: ChatModel
        switch place {
        case .main:
            chatModel = workspace.session.mainChat
        case .side(let id):
            guard let model = workspace.session.chatModel(forChatId: id) else {
                return
            }
            chatModel = model
        case .draft(let id):
            _ = id
            chatModel = workspace.session.startDraft()
        }
        chatModel.prepareDraft("About this task: \(task.title)")
        workspace.router.openChat(place)
    }

    private func openLinkedChat() {
        guard let place = linkedChatPlace else {
            return
        }
        workspace.router.openChat(place)
    }
}

private struct TaskDisclosureRow: View {
    let title: String
    let isExpanded: Bool
    let action: () -> Void

    @Environment(\.style) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.xs) {
                Text(title)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.link.color)
                Spacer(minLength: Spacing.xs)
                DisclosureChevron(isExpanded: isExpanded)
            }
            .frame(maxWidth: .infinity, minHeight: GeometryTokens.minimumTouch)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainFocusButtonStyle(shape: .row))
        .accessibilityLabel(title)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
}

private struct TaskEventRow: View {
    let event: TaskEventRecord

    @Environment(\.style) private var style

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.sm) {
            Text(WorkDateFormat.time(event.createdAt))
                .font(TypeStyle.fixedDigits(TypeStyle.meta))
                .foregroundStyle(style.quiet.color)
                .frame(minWidth: 54, alignment: .leading)
            Text(text)
                .font(TypeStyle.second)
                .foregroundStyle(event.kind == .failed ? style.danger.color : style.ink.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var text: String {
        let trimmed = event.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        switch event.kind {
        case .created:
            return "Created"
        case .started:
            return "Started"
        case .progress:
            return "Working"
        case .completed:
            return "Done"
        case .failed:
            return "Failed"
        case .canceled:
            return "Stopped"
        case .unknown:
            return "Update"
        }
    }
}
