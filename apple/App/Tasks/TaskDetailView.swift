import Foundation
import SwiftUI
import TapsCore

struct TaskDetailView: View {
    let app: AppModel
    let session: SessionModel
    let task: TaskListItem
    let detail: TaskDetail?
    let approval: Approval?
    let maxColumnWidth: CGFloat

    @State private var showsStopConfirmation = false
    @State private var isRunningAgain = false

    private var tasks: TasksModel {
        session.tasks
    }

    private var isActive: Bool {
        !task.status.isFinished
    }

    private var events: [TaskEventRecord] {
        detail?.events ?? []
    }

    var body: some View {
        ZStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if let problem = tasks.actionProblem {
                        Text(problem)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.attention.color)
                    }
                    if task.status == .waitingApproval {
                        waitingInfo
                    }
                    if isActive {
                        timelineSection
                        promptSection
                        PillButton(
                            title: "Stop task",
                            style: .secondary,
                            isEnabled: !tasks.isWorking,
                            action: {
                                showsStopConfirmation = true
                            }
                        )
                    } else {
                        if task.status == .failed {
                            failureBanner
                        }
                        resultSection
                        finishedButtons
                    }
                }
                .frame(maxWidth: maxColumnWidth, alignment: .leading)
                .padding(.horizontal, Metrics.textMargin)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
            }
            .dismissesKeyboard()

            if showsStopConfirmation {
                ConfirmationOverlay(
                    title: "Stop this task?",
                    message: "Stopped work cannot continue.",
                    cancelTitle: "Keep going",
                    confirmTitle: "Stop task",
                    confirmStyle: .primary,
                    isWorking: tasks.isWorking,
                    onCancel: {
                        if !tasks.isWorking {
                            showsStopConfirmation = false
                        }
                    },
                    onConfirm: {
                        Task {
                            _ = await tasks.cancel(id: task.id)
                            showsStopConfirmation = false
                        }
                    }
                )
            }
        }
        .onChange(of: task.status) { _, newStatus in
            if newStatus.isFinished {
                showsStopConfirmation = false
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(task.title)
                .font(TypeToken.pageTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if isActive {
                activeSubtitle
            } else {
                Text(finishedSubtitle)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
        }
    }

    @ViewBuilder
    private var activeSubtitle: some View {
        switch task.status {
        case .waitingApproval:
            Text("Waiting for your answer")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.attention.color)
        case .queued:
            Text("Queued")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
        case .running:
            TaskRunningLine(start: task.startedAt ?? task.createdAt)
        case .completed, .failed, .canceled, .unknown:
            EmptyView()
        }
    }

    private var finishedSubtitle: String {
        let end = task.completedAt ?? task.updatedAt
        let start = task.startedAt ?? task.createdAt
        let duration = Self.durationText(from: start, to: end)
        switch task.status {
        case .completed:
            return "Completed at \(Self.clockText(end)) · \(duration)"
        case .failed:
            return "Failed at \(Self.clockText(end)) · \(duration)"
        case .canceled:
            return "Canceled at \(Self.clockText(end)) · \(duration)"
        case .queued, .running, .waitingApproval, .unknown:
            return "Updated at \(Self.clockText(end))"
        }
    }

    @ViewBuilder
    private var waitingInfo: some View {
        if let approval {
            VStack(alignment: .leading, spacing: 4) {
                Text("Waiting for your answer since \(Self.clockText(approval.createdAt))")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.attention.color)
                Text(
                    "Without an answer the task stops \(Self.dayText(approval.expiresAt)) at \(Self.clockText(approval.expiresAt)). Nothing is changed."
                )
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text("Needs your answer")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.attention.color)
        }
    }

    private var timelineSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Timeline")
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            if events.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Palette.textSecondary.color)
                    Text("Starting")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(events) { event in
                        TimelineEventRow(
                            event: event,
                            isLast: event.id == events.last?.id,
                            isActive: isActive
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var promptSection: some View {
        if let prompt = detail?.task.prompt,
           !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("What you asked")
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text(prompt)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        Palette.surface.color,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
            }
        }
    }

    private var failureBanner: some View {
        let message: String
        if let messageText = task.error?.message,
           !messageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            message = messageText
        } else {
            message = "This task failed."
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.attention.color)
            Text(message)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Palette.attention.color.opacity(0.12),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Palette.attention.color.opacity(0.4), lineWidth: 1)
        }
    }

    @ViewBuilder
    private var resultSection: some View {
        let result = detail?.task.result?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let summary = task.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !result.isEmpty {
            AnswerView(text: result)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Palette.surface.color,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
        } else if !summary.isEmpty {
            AnswerView(text: summary)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Palette.surface.color,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
        }
    }

    private var finishedButtons: some View {
        HStack(spacing: 12) {
            PillButton(
                title: "Run again",
                style: .primary,
                isWorking: isRunningAgain,
                isEnabled: !isRunningAgain,
                action: runAgain
            )
            PillButton(
                title: "Ask about this",
                style: .secondary,
                isEnabled: !isRunningAgain,
                action: askAbout
            )
        }
    }

    private func runAgain() {
        guard !isRunningAgain else {
            return
        }
        isRunningAgain = true
        let prompt = detail?.task.prompt ?? task.title
        Task {
            let created = await tasks.create(title: task.title, prompt: prompt)
            if let created {
                app.navigation.openTaskId = created.id
            }
            isRunningAgain = false
        }
    }

    private func askAbout() {
        let draft = session.startDraft()
        draft.draftText = "Help me with this task: \(task.title)"
        app.navigation.openDraft()
    }

    private static func clockText(_ date: Date) -> String {
        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", components.hour ?? 0, components.minute ?? 0)
    }

    private static func dayText(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return "today"
        }
        if calendar.isDateInTomorrow(date) {
            return "tomorrow"
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    private static func durationText(from start: Date, to end: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(start)))
        if seconds < 60 {
            return "\(seconds)s"
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return "\(minutes) min"
        }
        let hours = minutes / 60
        let remaining = minutes % 60
        if remaining == 0 {
            return "\(hours) h"
        }
        return "\(hours) h \(remaining) min"
    }
}

private struct TaskRunningLine: View {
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
        let remaining = minutes % 60
        if remaining == 0 {
            return "\(hours) h"
        }
        return "\(hours) h \(remaining) min"
    }
}

private struct TimelineEventRow: View {
    let event: TaskEventRecord
    let isLast: Bool
    let isActive: Bool

    private var isWorkingEvent: Bool {
        switch event.kind {
        case .created, .started, .progress:
            return isActive && isLast
        case .completed, .failed, .canceled, .unknown:
            return false
        }
    }

    private var markerColor: Color {
        switch event.kind {
        case .failed:
            return Palette.attention.color
        case .completed, .started, .created, .progress, .canceled, .unknown:
            return Palette.textSecondary.color
        }
    }

    private var markerIcon: String {
        switch event.kind {
        case .created:
            return "circle"
        case .started, .progress:
            return "circle.fill"
        case .completed:
            return "checkmark"
        case .failed:
            return "exclamationmark.triangle"
        case .canceled:
            return "xmark"
        case .unknown:
            return "circle"
        }
    }

    private var text: String {
        switch event.kind {
        case .created:
            return "Created"
        case .started:
            return "Started"
        case .progress:
            let message = event.message.trimmingCharacters(in: .whitespacesAndNewlines)
            return message.isEmpty ? "Working" : message
        case .completed:
            return "Completed"
        case .failed:
            return "Failed"
        case .canceled:
            return "Canceled"
        case .unknown:
            let message = event.message.trimmingCharacters(in: .whitespacesAndNewlines)
            return message.isEmpty ? "Update" : message
        }
    }

    private var clockText: String {
        let components = Calendar.current.dateComponents([.hour, .minute], from: event.createdAt)
        return String(format: "%02d:%02d", components.hour ?? 0, components.minute ?? 0)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 2) {
                Group {
                    if isWorkingEvent {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Palette.textSecondary.color)
                    } else {
                        Image(systemName: markerIcon)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(markerColor)
                    }
                }
                .frame(width: 18, height: 18)
                if !isLast {
                    Rectangle()
                        .fill(Palette.selection.color)
                        .frame(width: 1, height: 18)
                }
            }
            .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(text)
                        .font(TypeToken.body.font)
                        .foregroundStyle(
                            event.kind == .failed
                                ? Palette.attention.color
                                : Palette.textPrimary.color
                        )
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text(clockText)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textHint.color)
                }
            }
            .padding(.bottom, isLast ? 0 : 12)
        }
    }
}
