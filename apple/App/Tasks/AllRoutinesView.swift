import Foundation
import SwiftUI
import TapsCore

struct AllRoutinesView: View {
    let app: AppModel
    let session: SessionModel
    let maxColumnWidth: CGFloat

    private var routines: RoutinesModel {
        session.routines
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let problem = routines.problem {
                    ProblemNote(problem: problem)
                }
                if routines.routines.isEmpty {
                    if routines.hasLoaded {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("No routines yet")
                                .font(TypeToken.sectionTitle.font)
                                .foregroundStyle(Palette.textPrimary.color)
                                .accessibilityAddTraits(.isHeader)
                            Text("Tap + to schedule a recurring task.")
                                .font(TypeToken.secondary.font)
                                .foregroundStyle(Palette.textSecondary.color)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 12)
                    } else if routines.isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Palette.textSecondary.color)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    }
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                        ForEach(routines.routines) { routine in
                            RoutineListCard(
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
                }
                if let actionProblem = routines.actionProblem {
                    Text(actionProblem)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.attention.color)
                }
            }
            .frame(maxWidth: maxColumnWidth, alignment: .leading)
            .padding(.horizontal, Metrics.textMargin)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .dismissesKeyboard()
        .task(id: ObjectIdentifier(routines)) {
            await routines.load()
        }
    }

    private var columns: [GridItem] {
        [GridItem(.flexible(), spacing: 12)]
    }
}

struct RoutineListCard: View {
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

    private var lastRunText: String {
        RoutineRunPresentation.lastRunLine(for: routine.lastRun)
    }

    private var isFailed: Bool {
        routine.lastRun?.status == .failed
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Button(action: onOpen) {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: iconName)
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(iconColor)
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
                        Text(lastRunText)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(
                                isFailed ? Palette.attention.color : Palette.textHint.color
                            )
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
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Palette.surface.color,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    private var iconName: String {
        if isFailed {
            return "exclamationmark.triangle"
        }
        return routine.enabled ? "clock" : "pause.circle"
    }

    private var iconColor: Color {
        if isFailed {
            return Palette.attention.color
        }
        return routine.enabled ? Palette.textPrimary.color : Palette.textHint.color
    }
}

enum RoutineRunPresentation {
    static func iconName(for status: RoutineRunStatus) -> String {
        switch status {
        case .queued:
            return "clock"
        case .running:
            return "arrow.triangle.2.circlepath"
        case .waitingApproval:
            return "hand.raised"
        case .completed:
            return "checkmark"
        case .failed:
            return "exclamationmark.triangle"
        case .canceled:
            return "xmark"
        case .skipped:
            return "forward.end"
        case .unknown:
            return "questionmark"
        }
    }

    static func color(for status: RoutineRunStatus) -> Color {
        switch status {
        case .failed, .waitingApproval:
            return Palette.attention.color
        case .completed:
            return Palette.textPrimary.color
        case .queued, .running, .canceled, .skipped, .unknown:
            return Palette.textSecondary.color
        }
    }

    static func timeText(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    static func lastRunLine(for run: RoutineRun?) -> String {
        guard let run else {
            return "No runs yet"
        }
        let time = timeText(run.startedAt)
        switch run.status {
        case .completed:
            return "Last run \(time) · Completed"
        case .failed:
            if let message = run.errorMessage,
               !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "Last run \(time) · Failed: \(message)"
            }
            return "Last run \(time) · Failed"
        case .canceled:
            return "Last run \(time) · Canceled"
        case .skipped:
            let reason = run.skipReason?.label ?? "Skipped."
            return "Last run \(time) · \(reason)"
        case .queued:
            return "Last run \(time) · Queued"
        case .running:
            return "Last run \(time) · Running"
        case .waitingApproval:
            return "Last run \(time) · Waiting for approval"
        case .unknown:
            return "Last run \(time)"
        }
    }
}
