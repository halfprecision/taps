import Foundation
import SwiftUI
import TapsCore

struct RoutineDetailView: View {
    let app: AppModel
    let session: SessionModel
    let routineId: String
    let maxColumnWidth: CGFloat

    @State private var showsDeleteConfirmation = false
    @State private var isRunning = false

    private var routines: RoutinesModel {
        session.routines
    }

    var body: some View {
        ZStack {
            ScrollView {
                Group {
                    if let routine = routines.routine(id: routineId) {
                        routineContent(routine)
                    } else if routines.runsLoading || !routines.hasLoaded {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Palette.textSecondary.color)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Routine unavailable")
                                .font(TypeToken.sectionTitle.font)
                                .foregroundStyle(Palette.textPrimary.color)
                            Text(routines.runsProblem ?? "This routine could not be loaded.")
                                .font(TypeToken.secondary.font)
                                .foregroundStyle(Palette.textSecondary.color)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: maxColumnWidth, alignment: .leading)
                .padding(.horizontal, Metrics.textMargin)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
            }
            .dismissesKeyboard()

            if showsDeleteConfirmation {
                ConfirmationOverlay(
                    title: "Delete this routine?",
                    message: "Its history is removed. Tasks it already ran stay in Done.",
                    cancelTitle: "Cancel",
                    confirmTitle: "Delete routine",
                    confirmStyle: .destructive,
                    isWorking: routines.isWorking,
                    onCancel: {
                        if !routines.isWorking {
                            showsDeleteConfirmation = false
                        }
                    },
                    onConfirm: {
                        deleteRoutine()
                    }
                )
            }
        }
        .task(id: routineId) {
            await routines.loadDetail(id: routineId)
        }
    }

    @ViewBuilder
    private func routineContent(_ routine: Routine) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            titleRow(routine)
            Text(RoutineScheduleFormatter.summary(for: routine, now: Date()))
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            if let actionProblem = routines.actionProblem {
                Text(actionProblem)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.attention.color)
            }
            if let lastRun = routine.lastRun, lastRun.status == .failed {
                failureBanner(routine: routine, lastRun: lastRun)
            }
            promptSection(routine)
            lastRunsSection(routine)
            bottomButtons(routine)
            deleteButton
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func titleRow(_ routine: Routine) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(routine.title)
                .font(TypeToken.pageTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Toggle(isOn: enabledBinding(for: routine)) {
                Text(routine.enabled ? "Turn \(routine.title) off" : "Turn \(routine.title) on")
            }
            .labelsHidden()
            .toggleStyle(RoutineSwitchStyle())
            .disabled(routines.isWorking)
            .padding(.top, 4)
        }
    }

    private func failureBanner(routine: Routine, lastRun: RoutineRun) -> some View {
        let count = routines.consecutiveFailures(for: routine)
        let title = count > 1 ? "\(count) failed runs in a row" : "Last run failed"
        let message: String
        if let errorMessage = lastRun.errorMessage,
           !errorMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            message = errorMessage
        } else {
            message = "The last run did not finish."
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.attention.color)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(TypeToken.body.font.weight(.semibold))
                        .foregroundStyle(Palette.textPrimary.color)
                    Text(message)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 10) {
                Button(action: {
                    runNow(routine)
                }) {
                    Text("Run now")
                        .font(TypeToken.secondary.font.weight(.semibold))
                        .foregroundStyle(Palette.primaryText.color)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 36)
                        .background(Palette.primaryFill.color, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isRunning || routines.isWorking)
                Button(action: {
                    guard let taskId = lastRun.taskId else {
                        return
                    }
                    openTask(taskId: taskId, routineId: routine.id)
                }) {
                    Text("See what happened")
                        .font(TypeToken.secondary.font.weight(.semibold))
                        .foregroundStyle(Palette.textPrimary.color)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 36)
                        .background(Palette.surfaceRaised.color, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(lastRun.taskId == nil)
                .opacity(lastRun.taskId == nil ? 0.45 : 1)
            }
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

    private func promptSection(_ routine: Routine) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Prompt")
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            Text(routine.prompt)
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

    private func lastRunsSection(_ routine: Routine) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Last runs")
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            if routines.runsLoading && routines.runs.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .tint(Palette.textSecondary.color)
                    .padding(.vertical, 8)
            } else if routines.runs.isEmpty {
                Text(routines.runsProblem ?? "No runs yet.")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            } else {
                CardGroup {
                    SeparatedRows(routines.runs) { run in
                        runRow(run, routine: routine)
                    }
                }
                if let runsProblem = routines.runsProblem {
                    Text(runsProblem)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.attention.color)
                }
            }
        }
    }

    @ViewBuilder
    private func runRow(_ run: RoutineRun, routine: Routine) -> some View {
        if run.status != .skipped, let taskId = run.taskId {
            Button(action: {
                openTask(taskId: taskId, routineId: routine.id)
            }) {
                runRowContent(run, showsChevron: true)
            }
            .buttonStyle(.plain)
        } else {
            runRowContent(run, showsChevron: false)
        }
    }

    private func runRowContent(_ run: RoutineRun, showsChevron: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if run.status == .running || run.status == .queued {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Palette.textSecondary.color)
                } else {
                    Image(systemName: RoutineRunPresentation.iconName(for: run.status))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(RoutineRunPresentation.color(for: run.status))
                }
            }
            .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(runHeadline(run))
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                    Spacer(minLength: 0)
                    Text(RoutineRunPresentation.timeText(run.startedAt))
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textHint.color)
                }
                if let detail = runDetail(run) {
                    Text(detail)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(run.status == .failed ? Palette.attention.color : Palette.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textHint.color)
                    .padding(.top, 3)
            }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func runHeadline(_ run: RoutineRun) -> String {
        if run.trigger == .manual {
            return "\(run.status.label) · Run now"
        }
        return run.status.label
    }

    private func runDetail(_ run: RoutineRun) -> String? {
        if run.status == .skipped {
            return run.skipReason?.label ?? "Skipped."
        }
        if let errorMessage = run.errorMessage,
           !errorMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return errorMessage
        }
        if let summary = run.summary,
           !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return summary
        }
        return nil
    }

    private func bottomButtons(_ routine: Routine) -> some View {
        HStack(spacing: 12) {
            PillButton(
                title: "Edit",
                style: .secondary,
                isEnabled: !routines.isWorking && !isRunning,
                action: {
                    app.navigation.taskSheetMode = .editRoutine(id: routine.id)
                }
            )
            PillButton(
                title: "Run now",
                style: .primary,
                isWorking: isRunning,
                isEnabled: !routines.isWorking,
                action: {
                    runNow(routine)
                }
            )
        }
    }

    private var deleteButton: some View {
        Button {
            showsDeleteConfirmation = true
        } label: {
            Text("Delete routine")
                .font(TypeToken.body.font.weight(.semibold))
                .foregroundStyle(Palette.destructive.color)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(routines.isWorking)
    }

    private func enabledBinding(for routine: Routine) -> Binding<Bool> {
        Binding(
            get: { routine.enabled },
            set: { newValue in
                Task {
                    await routines.setEnabled(id: routine.id, enabled: newValue)
                }
            }
        )
    }

    private func runNow(_ routine: Routine) {
        guard !isRunning else {
            return
        }
        isRunning = true
        Task {
            let record = await routines.runNow(id: routine.id)
            if record != nil {
                await routines.loadDetail(id: routine.id)
            }
            isRunning = false
        }
    }

    private func openTask(taskId: String, routineId: String) {
        app.navigation.openRoutineId = routineId
        app.navigation.taskReturnRoutineId = routineId
        app.navigation.openTaskId = taskId
    }

    private func deleteRoutine() {
        Task {
            let deleted = await routines.delete(id: routineId)
            showsDeleteConfirmation = false
            if deleted {
                app.navigation.openRoutineId = nil
                app.navigation.taskReturnRoutineId = nil
            }
        }
    }
}
