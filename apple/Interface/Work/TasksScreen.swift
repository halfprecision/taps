import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

struct TasksScreen: View {
    let workspace: Workspace

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var quickDraft = ""
    @State private var isFieldFocused = false
    @State private var isCreating = false
    @State private var quickProblem: String?
    @State private var listProblem: String?
    @State private var bulkProblem: String?
    @State private var finishedLimit = 20
    @State private var pendingDelete: TaskListItem?
    @State private var confirmBulkDelete = false
    @State private var isBulkDeleting = false
    @State private var stoppingTaskID: String?

    private var session: SessionModel {
        workspace.session
    }

    private var allTasks: [TaskListItem] {
        if workspace.activity.tasks.isEmpty {
            return workspace.session.tasks.tasks
        }
        return Array(workspace.activity.tasks.values)
    }

    private var allApprovals: [Approval] {
        var byID: [String: Approval] = [:]
        for approval in workspace.activity.approvals.values {
            byID[approval.id] = approval
        }
        for approval in workspace.session.approvals.pending {
            byID[approval.id] = approval
        }
        return Array(byID.values)
    }

    private var needsYou: [NeedsYouItem] {
        QuestionAttention.needsYou(
            approvals: allApprovals,
            tasks: allTasks
        )
    }

    private var inProgress: [TaskListItem] {
        TaskListSections.inProgress(allTasks)
    }

    private var finishedAll: [TaskListItem] {
        TaskListSections.finished(allTasks)
    }

    private var visibleFinished: [TaskListItem] {
        Array(finishedAll.prefix(finishedLimit))
    }

    private var routines: [Routine] {
        workspace.session.routines.routines
    }

    private var activeRoutines: [Routine] {
        routines.filter(\.enabled)
    }

    private var routinesTitle: String {
        let count = activeRoutines.count
        return count == 1 ? "1 active" : "\(count) active"
    }

    private var routinesSecond: String? {
        guard let nextRoutine = activeRoutines
            .filter({ $0.nextRunAt != nil })
            .sorted(by: { ($0.nextRunAt ?? .distantFuture) < ($1.nextRunAt ?? .distantFuture) })
            .first,
            let nextDate = nextRoutine.nextRunAt else {
            return nil
        }
        let zone = TimeZone(identifier: nextRoutine.timeZone)
        return "Next: \(WorkDateFormat.nextRun(nextDate, now: Date(), timeZone: zone))"
    }

    private var unreachable: Bool {
        workspace.session.tasks.problem != nil
            || workspace.session.approvals.loadProblem != nil
            || workspace.session.routines.problem != nil
            || workspace.session.sideChatsProblem != nil
    }

    private var isInitialLoading: Bool {
        !workspace.session.tasks.hasLoaded
            && workspace.session.tasks.problem == nil
            && allTasks.isEmpty
            && workspace.activity.tasks.isEmpty
    }

    private var hasTaskRows: Bool {
        !needsYou.isEmpty || !inProgress.isEmpty || !finishedAll.isEmpty
    }

    private var bottomProblem: String? {
        quickProblem ?? bulkProblem ?? listProblem
    }

    var body: some View {
        GeometryReader { proxy in
            let reserve = workspace.screenMetrics.bottomReserve(
                isInnerPage: workspace.router.isInnerPage
            )
            ScreenFrame(
                title: "Tasks",
                surface: .canvas,
                leading: AnyView(
                    DrawerButton(workspace: workspace, tab: .tasks)
                ),
                trailing: AnyView(plusMenu)
            ) {
                VStack(spacing: 0) {
                    content
                    bottomControls(
                        availableHeight: max(120, proxy.size.height - 160)
                    )
                    .padding(.horizontal, GeometryTokens.containerEdge)
                    .padding(.bottom, reserve > 0 ? reserve : Spacing.xs)
                }
                .background(style.canvas.color)
            }
        }
        .task {
            await initialLoad()
        }
        .onChange(of: quickDraft) { _, _ in
            if quickProblem != nil {
                quickProblem = nil
            }
        }
        .deleteConfirmation(
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { newValue in
                    if !newValue {
                        pendingDelete = nil
                    }
                }
            ),
            name: pendingDelete?.title ?? "task",
            whatIsLost: "This removes the task and its history."
        ) {
            deletePendingTask()
        }
        .alert("Delete finished tasks?", isPresented: $confirmBulkDelete) {
            Button("Delete", role: .destructive) {
                deleteFinishedTasks()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(LeavePolicy.deleteMessage(whatIsLost: "This removes all finished tasks."))
        }
    }

    private var plusMenu: some View {
        Menu {
            Button("New task…") {
                workspace.newTaskSeed = nil
                workspace.router.presentSheet(.newTask)
            }
            Button("New routine…") {
                workspace.router.presentSheet(.newRoutine)
            }
        } label: {
            RoundMenuLabel(symbol: .create, label: "New task or routine", surface: .canvas)
        }
    }

    @ViewBuilder
    private var content: some View {
        if isInitialLoading {
            VStack {
                DelayedWorkRing()
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 80)
        } else if allTasks.isEmpty && needsYou.isEmpty && routines.isEmpty && unreachable {
            StateNote(
                kind: .error(message: "Can't reach your server."),
                retry: retryLoad
            )
        } else {
            VStack(spacing: 0) {
                if unreachable {
                    StateNote(kind: .offline, retry: retryLoad)
                }
                taskList
            }
        }
    }

    private var taskList: some View {
        List {
            if !hasTaskRows {
                TasksEmptyRow()
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(style.canvas.color)
            }
            if !needsYou.isEmpty {
                groupHeader("Needs you")
                ForEach(needsYou) { item in
                    needsYouRow(item)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(style.canvas.color)
                }
            }
            if !inProgress.isEmpty {
                groupHeader("In progress")
                ForEach(inProgress) { task in
                    inProgressRow(task)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(style.canvas.color)
                }
            }
            groupHeader("Routines")
            routinesRow
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(style.canvas.color)
            if !visibleFinished.isEmpty {
                groupHeader("Finished")
                ForEach(visibleFinished) { task in
                    finishedRow(task)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(style.canvas.color)
                }
                if finishedAll.count > finishedLimit {
                    showOlderRow
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(style.canvas.color)
                }
                deleteFinishedRow
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(style.canvas.color)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(style.canvas.color)
    }

    private func groupHeader(_ title: String) -> some View {
        GroupLabel(title: title)
            .padding(.horizontal, GeometryTokens.textEdge)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(style.canvas.color)
    }

    private func needsYouRow(_ item: NeedsYouItem) -> some View {
        BrowseRow(
            twoLines: true,
            action: {
                openNeedsYou(item)
            }
        ) {
            HStack(alignment: .center, spacing: GeometryTokens.iconToText) {
                Icon(
                    symbol: .needsYou,
                    size: GeometryTokens.rowIconSize,
                    scalesWithText: false
                )
                .foregroundStyle(style.waiting.color)
                .frame(minWidth: GeometryTokens.rowIconSlot, alignment: .leading)
                VStack(alignment: .leading, spacing: GeometryTokens.titleToSecond) {
                    Text(item.title)
                        .font(TypeStyle.body)
                        .foregroundStyle(style.ink.color)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .multilineTextAlignment(.leading)
                    if let subtitle = item.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(TypeStyle.second)
                            .foregroundStyle(style.quiet.color)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: Spacing.xs)
                Text(WorkDateFormat.compact(item.createdAt))
                    .font(TypeStyle.fixedDigits(TypeStyle.meta))
                    .foregroundStyle(style.quiet.color)
                    .lineLimit(1)
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.vertical, Spacing.sm)
            .frame(maxWidth: .infinity, minHeight: GeometryTokens.rowTwoLines, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func inProgressRow(_ task: TaskListItem) -> some View {
        let presentation = workspace.activity.workPresentation(for: task, now: Date())
        let selected = workspace.router.currentRoute(for: .tasks) == .task(id: task.id)
        return BrowseRow(
            twoLines: true,
            action: {
                workspace.openDetailRoute(.task(id: task.id), in: .tasks)
            }
        ) {
            taskRowContent(
                task: task,
                sign: presentation.sign,
                tone: presentation.tone,
                second: presentation.text,
                time: nil
            )
        }
        .background {
            rowSelectionBackground(selected)
        }
        .rowContextActions(inProgressActions(task))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func finishedRow(_ task: TaskListItem) -> some View {
        let presentation = workspace.activity.workPresentation(for: task, now: Date())
        let second: String
        if task.status == .completed {
            let summary = task.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            second = summary.isEmpty ? "Done" : summary
        } else {
            second = presentation.text
        }
        let timeDate = task.completedAt ?? task.updatedAt
        let selected = workspace.router.currentRoute(for: .tasks) == .task(id: task.id)
        return BrowseRow(
            twoLines: true,
            action: {
                workspace.openDetailRoute(.task(id: task.id), in: .tasks)
            }
        ) {
            taskRowContent(
                task: task,
                sign: presentation.sign,
                tone: task.status == .completed ? .quiet : presentation.tone,
                second: second,
                time: WorkDateFormat.compact(timeDate)
            )
        }
        .background {
            rowSelectionBackground(selected)
        }
        .trailingRowActions([
            RowAction(title: "Delete") {
                requestDelete(task)
            }
        ])
        .rowContextActions(finishedActions(task))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: Text("Delete")) {
            requestDelete(task)
        }
    }

    private func taskRowContent(
        task: TaskListItem,
        sign: ActivitySign,
        tone: ActivityTone,
        second: String,
        time: String?
    ) -> some View {
        HStack(alignment: .top, spacing: GeometryTokens.iconToText) {
            WorkStatusGlyph(sign: sign, tone: tone)
                .frame(width: 24, height: 24, alignment: .center)
            VStack(alignment: .leading, spacing: GeometryTokens.titleToSecond) {
                Text(task.title)
                    .font(TypeStyle.body)
                    .foregroundStyle(style.ink.color)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.leading)
                Text(second)
                    .font(TypeStyle.second)
                    .foregroundStyle(tone == .danger ? style.danger.color : style.quiet.color)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: Spacing.xs)
            if let time {
                Text(time)
                    .font(TypeStyle.fixedDigits(TypeStyle.meta))
                    .foregroundStyle(style.quiet.color)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, GeometryTokens.textEdge)
        .padding(.vertical, Spacing.sm)
        .frame(maxWidth: .infinity, minHeight: GeometryTokens.rowTwoLines, alignment: .leading)
    }

    private var routinesRow: some View {
        let selected = workspace.router.currentRoute(for: .tasks) == .routines
        return BrowseRow(
            twoLines: true,
            action: {
                workspace.openDetailRoute(.routines, in: .tasks)
            }
        ) {
            HStack(alignment: .center, spacing: GeometryTokens.iconToText) {
                Icon(
                    symbol: .routines,
                    size: GeometryTokens.rowIconSize,
                    scalesWithText: false
                )
                .foregroundStyle(style.quiet.color)
                .frame(minWidth: GeometryTokens.rowIconSlot, alignment: .leading)
                VStack(alignment: .leading, spacing: GeometryTokens.titleToSecond) {
                    Text(routinesTitle)
                        .font(TypeStyle.body)
                        .foregroundStyle(style.ink.color)
                    if let second = routinesSecond {
                        Text(second)
                            .font(TypeStyle.second)
                            .foregroundStyle(style.quiet.color)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: Spacing.xs)
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.vertical, Spacing.sm)
            .frame(maxWidth: .infinity, minHeight: GeometryTokens.rowTwoLines, alignment: .leading)
        }
        .background {
            rowSelectionBackground(selected)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private func rowSelectionBackground(_ selected: Bool) -> some View {
        if selected {
            TokenShape(spec: ContinuousShapeSpec(radius: Radius.row))
                .fill(style.selected.color)
                .padding(.horizontal, Spacing.xs)
        }
    }

    private var showOlderRow: some View {
        Button {
            finishedLimit += 20
        } label: {
            Text("Show older")
                .font(TypeStyle.title)
                .foregroundStyle(style.link.color)
                .frame(maxWidth: .infinity, minHeight: GeometryTokens.minimumTouch)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainFocusButtonStyle(shape: .row))
        .padding(.horizontal, GeometryTokens.textEdge)
    }

    private var deleteFinishedRow: some View {
        Button {
            bulkProblem = nil
            confirmBulkDelete = true
        } label: {
            Text("Delete finished tasks")
                .font(TypeStyle.title)
                .foregroundStyle(style.danger.color)
                .frame(maxWidth: .infinity, minHeight: GeometryTokens.minimumTouch, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainFocusButtonStyle(shape: .row))
        .disabled(isBulkDeleting)
        .padding(.horizontal, GeometryTokens.textEdge)
        .padding(.top, Spacing.sm)
    }

    private func bottomControls(availableHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            if let problem = bottomProblem {
                Text(problem)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.danger.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Error: \(problem)")
            }
            if isFieldFocused {
                HStack(spacing: Spacing.xs) {
                    Text("A task doesn't see your chats. Say everything it needs.")
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                        .fixedSize(horizontal: false, vertical: true)
                    if isCreating {
                        WorkRing()
                    }
                }
            }
            BottomField(
                text: $quickDraft,
                variant: .task,
                isFocused: $isFieldFocused,
                surface: .canvas,
                availableHeight: availableHeight,
                onCreate: {
                    createQuickTask()
                }
            )
        }
        .padding(.top, Spacing.xs)
    }

    private func openNeedsYou(_ item: NeedsYouItem) {
        if let approvalID = item.approvalId {
            workspace.router.presentSheet(.question(approvalId: approvalID))
            return
        }
        listProblem = nil
        Task { @MainActor in
            await workspace.session.approvals.load()
            await workspace.session.tasks.load()
            if let approval = workspace.activity.pendingApprovals.first(where: {
                $0.taskId == item.taskId
            }) ?? workspace.session.approvals.pending(taskId: item.taskId ?? "").first {
                workspace.router.presentSheet(.question(approvalId: approval.id))
            } else {
                listProblem = "The question couldn't be loaded. Tap to try again."
            }
        }
    }

    private func inProgressActions(_ task: TaskListItem) -> [RowAction] {
        var actions: [RowAction] = []
        if let chatID = task.chatId,
           workspace.session.mainChat.chat?.id == chatID
            || workspace.session.sideChats.contains(where: { $0.id == chatID }) {
            actions.append(
                RowAction(title: "Open chat", isDestructive: false) {
                    openChat(chatID)
                }
            )
        }
        actions.append(
            RowAction(title: "Stop task") {
                stopTask(task)
            }
        )
        return actions
    }

    private func finishedActions(_ task: TaskListItem) -> [RowAction] {
        var actions: [RowAction] = []
        if let chatID = task.chatId,
           workspace.session.mainChat.chat?.id == chatID
            || workspace.session.sideChats.contains(where: { $0.id == chatID }) {
            actions.append(
                RowAction(title: "Open chat", isDestructive: false) {
                    openChat(chatID)
                }
            )
        }
        actions.append(
            RowAction(title: "Delete") {
                requestDelete(task)
            }
        )
        return actions
    }

    private func openChat(_ chatID: String) {
        let place: ChatPlace
        if workspace.session.mainChat.chat?.id == chatID {
            place = .main
        } else {
            place = .side(id: chatID)
        }
        workspace.router.openChat(place)
    }

    private func requestDelete(_ task: TaskListItem) {
        listProblem = nil
        workspace.session.tasks.clearActionProblem()
        pendingDelete = task
    }

    private func deletePendingTask() {
        guard let task = pendingDelete else {
            return
        }
        pendingDelete = nil
        listProblem = nil
        workspace.session.tasks.clearActionProblem()
        Task { @MainActor in
            let deleted = await workspace.session.tasks.delete(id: task.id)
            if deleted {
                popOpenRouteIfDeleted(taskId: task.id)
            } else {
                listProblem = workspace.session.tasks.actionProblem
                    ?? "The task couldn't be deleted. Try again."
            }
        }
    }

    private func popOpenRouteIfDeleted(taskId: String) {
        if workspace.router.currentRoute(for: .tasks) == .task(id: taskId) {
            _ = workspace.router.pop(in: .tasks)
        }
    }

    private func deleteFinishedTasks() {
        guard !isBulkDeleting else {
            return
        }
        bulkProblem = nil
        workspace.session.tasks.clearActionProblem()
        isBulkDeleting = true
        Task { @MainActor in
            let cleared = await workspace.session.tasks.clearFinished()
            isBulkDeleting = false
            if cleared {
                if case .task(let openID)? = workspace.router.currentRoute(for: .tasks),
                   !workspace.session.tasks.tasks.contains(where: { $0.id == openID }) {
                    _ = workspace.router.pop(in: .tasks)
                }
            } else {
                let remaining = workspace.session.tasks.tasks.filter { item in
                    switch item.status {
                    case .completed, .failed, .canceled, .unknown:
                        return true
                    case .queued, .running, .waitingApproval:
                        return false
                    }
                }.count
                let problem = workspace.session.tasks.actionProblem
                    ?? "Some tasks could not be deleted."
                if remaining > 0 {
                    let unit = remaining == 1 ? "task is" : "tasks are"
                    bulkProblem = "\(remaining) finished \(unit) still here. \(problem)"
                } else {
                    bulkProblem = problem
                }
            }
        }
    }

    private func stopTask(_ task: TaskListItem) {
        guard stoppingTaskID == nil else {
            return
        }
        listProblem = nil
        workspace.session.tasks.clearActionProblem()
        stoppingTaskID = task.id
        Task { @MainActor in
            let stopped = await workspace.session.tasks.cancel(id: task.id)
            stoppingTaskID = nil
            if !stopped {
                listProblem = workspace.session.tasks.actionProblem
                    ?? "The task couldn't be stopped. Try again."
            }
        }
    }

    private func createQuickTask() {
        guard !isCreating else {
            return
        }
        let payload: TaskFormPayload
        switch TaskFormDraft.quickTask(from: quickDraft) {
        case .failure(let error):
            quickProblem = error.message
            return
        case .success(let value):
            payload = value
        }
        quickProblem = nil
        listProblem = nil
        workspace.session.tasks.clearActionProblem()
        isCreating = true
        Task { @MainActor in
            let created = await workspace.session.tasks.create(
                title: payload.title,
                prompt: payload.prompt,
                chatId: nil
            )
            isCreating = false
            if created != nil {
                quickDraft = ""
                quickProblem = nil
                workspace.session.tasks.clearActionProblem()
            } else {
                quickProblem = workspace.session.tasks.actionProblem
                    ?? "The task couldn't be created. Try again."
            }
        }
    }

    private func initialLoad() async {
        if !workspace.session.tasks.hasLoaded {
            await workspace.session.tasks.load()
        }
        if !workspace.session.routines.hasLoaded {
            await workspace.session.routines.load()
        }
        if !workspace.session.approvals.hasLoaded {
            await workspace.session.approvals.load()
        }
    }

    private func retryLoad() {
        listProblem = nil
        bulkProblem = nil
        workspace.session.tasks.clearActionProblem()
        Task { @MainActor in
            await workspace.session.refresh(includingRoutines: true)
            await workspace.session.tasks.load()
            await workspace.session.approvals.load()
            await workspace.session.routines.load()
        }
    }
}

private struct TasksEmptyRow: View {
    @Environment(\.style) private var style

    var body: some View {
        VStack(spacing: Spacing.xs) {
            Text("No tasks yet.")
                .font(TypeStyle.heading)
                .foregroundStyle(style.ink.color)
                .multilineTextAlignment(.center)
            Text("Taps works on tasks while you do something else.")
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, GeometryTokens.textEdge)
        .padding(.top, 64)
        .padding(.bottom, Spacing.lg)
        .accessibilityElement(children: .combine)
    }
}
