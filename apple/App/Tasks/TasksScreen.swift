import Foundation
import SwiftUI
import TapsCore

struct TasksScreen: View {
    let app: AppModel
    let session: SessionModel
    let maxColumnWidth: CGFloat
    let twoColumns: Bool

    @State private var showsClearConfirmation = false

    private var tasks: TasksModel {
        session.tasks
    }

    private var routines: RoutinesModel {
        session.routines
    }

    private var activeTasks: [TaskListItem] {
        tasks.tasks.filter { task in
            switch task.status {
            case .queued, .running, .waitingApproval:
                return true
            case .completed, .failed, .canceled, .unknown:
                return false
            }
        }
    }

    private var finishedTasks: [TaskListItem] {
        let finished = tasks.tasks.filter { $0.status.isFinished }
        return finished.sorted { first, second in
            let firstDate = first.completedAt ?? first.updatedAt
            let secondDate = second.completedAt ?? second.updatedAt
            if firstDate != secondDate {
                return firstDate > secondDate
            }
            return first.id > second.id
        }
    }

    var body: some View {
        ZStack {
            screenContent
            if showsClearConfirmation {
                ConfirmationOverlay(
                    title: "Clear finished tasks?",
                    message: "This removes every task in Done. It can't be undone.",
                    cancelTitle: "Cancel",
                    confirmTitle: "Clear",
                    confirmStyle: .destructive,
                    isWorking: tasks.isWorking,
                    onCancel: {
                        if !tasks.isWorking {
                            showsClearConfirmation = false
                        }
                    },
                    onConfirm: {
                        Task {
                            _ = await tasks.clearFinished()
                            showsClearConfirmation = false
                        }
                    }
                )
            }
        }
        .task(id: ObjectIdentifier(tasks)) {
            await tasks.watch()
        }
        .task(id: ObjectIdentifier(routines)) {
            await routines.load()
        }
        .sheet(item: taskSheetBinding) { mode in
            TaskRoutineSheet(
                session: session,
                mode: mode,
                editingRoutine: editingRoutine(for: mode),
                defaultToSchedule: app.navigation.showingAllRoutines
            )
        }
    }

    @ViewBuilder
    private var screenContent: some View {
        if let openId = app.navigation.openTaskId {
            taskDetailView(id: openId)
        } else if let routineId = app.navigation.openRoutineId {
            RoutineDetailView(
                app: app,
                session: session,
                routineId: routineId,
                maxColumnWidth: maxColumnWidth
            )
        } else if app.navigation.showingAllRoutines {
            AllRoutinesView(
                app: app,
                session: session,
                maxColumnWidth: maxColumnWidth
            )
        } else {
            rootList
        }
    }

    @ViewBuilder
    private func taskDetailView(id: String) -> some View {
        Group {
            if let task = tasks.task(id: id) {
                TaskDetailView(
                    app: app,
                    session: session,
                    task: task,
                    detail: tasks.detail?.task.id == id ? tasks.detail : nil,
                    approval: session.approvals.pending(taskId: id).first,
                    maxColumnWidth: maxColumnWidth
                )
            } else if let problem = tasks.detailProblem {
                EmptyNote(title: "Task unavailable", message: problem)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .tint(Palette.textSecondary.color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: id) {
            await tasks.watchDetail(id: id)
            if !Task.isCancelled,
               tasks.task(id: id) == nil,
               app.navigation.openTaskId == id {
                app.navigation.openTaskId = nil
                if let routineId = app.navigation.taskReturnRoutineId {
                    app.navigation.openRoutineId = routineId
                    app.navigation.taskReturnRoutineId = nil
                }
            }
        }
    }

    @ViewBuilder
    private var rootList: some View {
        if !tasks.hasLoaded && activeTasks.isEmpty && finishedTasks.isEmpty
            && routines.routines.isEmpty {
            Color.clear
        } else if tasks.hasLoaded && activeTasks.isEmpty && finishedTasks.isEmpty
            && routines.routines.isEmpty && tasks.problem == nil && routines.problem == nil {
            EmptyNote(
                title: "No tasks yet",
                message: "When Taps works in the background, its tasks will show here. Tap + to start a task or schedule a routine."
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if let problem = tasks.problem {
                        ProblemNote(problem: problem)
                    }
                    if let problem = routines.problem {
                        ProblemNote(problem: problem)
                    }
                    if !activeTasks.isEmpty {
                        workingSection
                    }
                    if !routines.routines.isEmpty {
                        routinesSection
                    }
                    if !finishedTasks.isEmpty {
                        doneSection
                    }
                }
                .frame(maxWidth: maxColumnWidth, alignment: .leading)
                .padding(.horizontal, Metrics.textMargin)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
            }
            .dismissesKeyboard()
            .onDisappear {
                showsClearConfirmation = false
            }
        }
    }

    private var workingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Working now")
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            CardGroup {
                SeparatedRows(activeTasks) { task in
                    Button {
                        openTask(task.id)
                    } label: {
                        ActiveTaskRow(task: task)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var routinesSection: some View {
        let allRoutines = routines.routines
        let visible = Array(allRoutines.prefix(3))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Routines")
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if !allRoutines.isEmpty {
                    Button {
                        app.navigation.showingAllRoutines = true
                    } label: {
                        Text(allRoutines.count > 3 ? "All \(allRoutines.count)" : "All")
                            .font(TypeToken.secondary.font.weight(.semibold))
                            .foregroundStyle(Palette.textSecondary.color)
                            .frame(minHeight: 32)
                            .padding(.horizontal, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("All routines")
                }
            }
            CardGroup {
                SeparatedRows(visible) { routine in
                    RoutineSummaryRow(
                        routine: routine,
                        isWorking: routines.isWorking,
                        onOpen: {
                            app.navigation.openRoutineId = routine.id
                        },
                        onToggle: { newValue in
                            Task {
                                await routines.setEnabled(id: routine.id, enabled: newValue)
                            }
                        }
                    )
                }
            }
            if let actionProblem = routines.actionProblem {
                Text(actionProblem)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.attention.color)
            }
        }
    }

    private var doneSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Done")
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button {
                    showsClearConfirmation = true
                } label: {
                    Text("Clear")
                        .font(TypeToken.secondary.font.weight(.semibold))
                        .foregroundStyle(Palette.destructive.color)
                        .frame(minHeight: 32)
                        .padding(.horizontal, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(tasks.isWorking)
                .accessibilityLabel("Clear finished tasks")
            }
            if let actionProblem = tasks.actionProblem {
                Text(actionProblem)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.attention.color)
            }
            VStack(spacing: 10) {
                ForEach(finishedTasks) { task in
                    SwipeDeleteRow(
                        isEnabled: !tasks.isWorking,
                        onDelete: {
                            Task {
                                _ = await tasks.delete(id: task.id)
                            }
                        },
                        content: {
                            Button {
                                openTask(task.id)
                            } label: {
                                FinishedTaskRow(task: task)
                            }
                            .buttonStyle(.plain)
                        }
                    )
                }
            }
        }
    }

    private func openTask(_ id: String) {
        app.navigation.taskReturnRoutineId = nil
        app.navigation.openTaskId = id
    }

    private func editingRoutine(for mode: TaskSheetMode) -> Routine? {
        if case .editRoutine(let id) = mode {
            return routines.routine(id: id)
        }
        return nil
    }

    private var taskSheetBinding: Binding<TaskSheetMode?> {
        Binding(
            get: { app.navigation.taskSheetMode },
            set: { newValue in
                app.navigation.taskSheetMode = newValue
            }
        )
    }
}

private struct ActiveTaskRow: View {
    let task: TaskListItem

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            indicator
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(task.title)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.leading)
                statusLine
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.textHint.color)
                .padding(.top, 3)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var indicator: some View {
        switch task.status {
        case .running:
            ProgressView()
                .controlSize(.small)
                .tint(Palette.textSecondary.color)
        case .waitingApproval:
            Image(systemName: "hand.raised")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(Palette.attention.color)
        case .queued:
            Image(systemName: "circle.dotted")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(Palette.textSecondary.color)
        case .completed, .failed, .canceled, .unknown:
            Image(systemName: "circle")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(Palette.textSecondary.color)
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        switch task.status {
        case .waitingApproval:
            Text("Needs your answer")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.attention.color)
        case .queued:
            Text("Queued")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
        case .running:
            ElapsedTimeText(start: task.startedAt ?? task.createdAt)
        case .completed, .failed, .canceled, .unknown:
            Text(task.summary ?? "")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
                .lineLimit(2)
        }
    }
}

private struct ElapsedTimeText: View {
    let start: Date

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 1)) { context in
            Text("Running for \(Self.elapsedText(from: start, to: context.date))")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
        }
    }

    private static func elapsedText(from start: Date, to now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        if seconds < 60 {
            return "\(seconds)s"
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return "\(minutes) min"
        }
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        if remainingMinutes == 0 {
            return "\(hours) h"
        }
        return "\(hours) h \(remainingMinutes) min"
    }
}

private struct RoutineSummaryRow: View {
    let routine: Routine
    let isWorking: Bool
    let onOpen: () -> Void
    let onToggle: (Bool) -> Void

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { routine.enabled },
            set: { newValue in
                onToggle(newValue)
            }
        )
    }

    private var isFailed: Bool {
        routine.lastRun?.status == .failed
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Button(action: onOpen) {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: isFailed ? "exclamationmark.triangle" : (routine.enabled ? "clock" : "pause.circle"))
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(isFailed ? Palette.attention.color : (routine.enabled ? Palette.textPrimary.color : Palette.textHint.color))
                        .frame(width: 22, height: 22)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(routine.title)
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textPrimary.color)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(RoutineScheduleFormatter.summary(for: routine, now: Date()))
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Toggle(isOn: enabledBinding) {
                Text(routine.enabled ? "Turn \(routine.title) off" : "Turn \(routine.title) on")
            }
            .labelsHidden()
            .toggleStyle(RoutineSwitchStyle())
            .disabled(isWorking)
        }
        .padding(.vertical, 10)
    }
}

private struct FinishedTaskRow: View {
    let task: TaskListItem

    private var timestamp: String {
        let date = task.completedAt ?? task.updatedAt
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            icon
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(task.title)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.leading)
                detailLine
                Text(timestamp)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textHint.color)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.textHint.color)
                .padding(.top, 3)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Palette.surface.color,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .contentShape(Rectangle())
    }

    private var icon: some View {
        Group {
            switch task.status {
            case .completed:
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary.color)
            case .failed:
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.attention.color)
            case .canceled:
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary.color)
            case .queued, .running, .waitingApproval, .unknown:
                Image(systemName: "circle")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(Palette.textSecondary.color)
            }
        }
    }

    @ViewBuilder
    private var detailLine: some View {
        if task.status == .failed {
            Text(failureText)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.attention.color)
        } else if let summary = task.summary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(summary)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
                .lineLimit(2)
        } else {
            Text(task.status == .canceled ? "Canceled" : "Completed")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
        }
    }

    private var failureText: String {
        if let message = task.error?.message,
           !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return message
        }
        return "Failed"
    }
}
