import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

struct RoutinesScreen: View {
    let workspace: Workspace

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var pendingDelete: Routine?
    @State private var localProblem: String?
    @State private var lastLoadedAt: Date?

    private var routines: RoutinesModel {
        workspace.session.routines
    }

    private var hidesBack: Bool {
        workspace.isSplitFirstDetail(tab: .tasks, route: .routines)
    }

    var body: some View {
        ScreenFrame(
            title: "Routines",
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
                )
        ) {
            content
        }
        .task(id: "routines-load-once") {
            let model = await MainActor.run {
                workspace.session.routines
            }
            let hasLoaded = await MainActor.run {
                model.hasLoaded
            }
            if !hasLoaded {
                await model.load()
                let succeeded = await MainActor.run {
                    model.hasLoaded && model.problem == nil
                }
                if succeeded {
                    await MainActor.run {
                        lastLoadedAt = Date()
                    }
                }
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
            name: pendingDelete?.title ?? "routine",
            whatIsLost: "This removes the routine and its run history."
        ) {
            deletePendingRoutine()
        }
    }

    @ViewBuilder
    private var content: some View {
        if !routines.hasLoaded && routines.isLoading {
            VStack {
                DelayedWorkRing()
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 80)
        } else if routines.routines.isEmpty {
            if let problem = routines.problem {
                if ConnectionCopy.isUnreachable(problem) {
                    StateNote(kind: .offline, retry: retryLoad)
                        .fillsPage()
                } else {
                    StateNote(
                        kind: .error(message: ConnectionCopy.message(problem)),
                        retry: retryLoad
                    )
                }
            } else {
                StateNote(
                    kind: .empty(
                        title: "No routines yet.",
                        message: "A routine is a task that repeats, like a nightly backup check."
                    )
                )
            }
        } else {
            VStack(spacing: 0) {
                if routines.problem != nil || localProblem != nil || routines.actionProblem != nil {
                    inlineProblem
                }
                List {
                    ForEach(routines.routines) { routine in
                        routineRow(routine)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(style.canvas.color)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(style.canvas.color)
            }
        }
    }

    @ViewBuilder
    private var inlineProblem: some View {
        if let action = localProblem ?? routines.actionProblem {
            StateNote(
                kind: .inline(message: action, lastChecked: nil),
                retry: nil
            )
        } else if let problem = routines.problem {
            if ConnectionCopy.isUnreachable(problem) {
                StateNote(kind: .offline, retry: retryLoad)
            } else {
                StateNote(
                    kind: .inline(
                        message: "Can't update.",
                        lastChecked: lastLoadedAt.map(ConnectionCopy.timeText)
                    ),
                    retry: retryLoad
                )
            }
        }
    }

    private func routineRow(_ routine: Routine) -> some View {
        BrowseRow(
            twoLines: true,
            action: {
                workspace.router.push(.routine(id: routine.id), in: .tasks)
            }
        ) {
            RowLabel(
                title: routine.title,
                second: WorkDateFormat.routineSummary(for: routine)
            )
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.vertical, Spacing.xs)
        }
        .trailingRowActions([
            RowAction(title: "Delete") {
                requestDelete(routine)
            }
        ])
        .rowContextActions([
            RowAction(title: "Edit", isDestructive: false) {
                workspace.router.presentSheet(.routineEditor(routineId: routine.id))
            },
            RowAction(title: "Delete") {
                requestDelete(routine)
            }
        ])
    }

    private func requestDelete(_ routine: Routine) {
        localProblem = nil
        routines.clearActionProblem()
        pendingDelete = routine
    }

    private func deletePendingRoutine() {
        guard let routine = pendingDelete else {
            return
        }
        pendingDelete = nil
        localProblem = nil
        routines.clearActionProblem()
        Task { @MainActor in
            let deleted = await routines.delete(id: routine.id)
            if !deleted {
                localProblem = routines.actionProblem
                    ?? "The routine couldn't be deleted. Try again."
            }
        }
    }

    private func retryLoad() {
        localProblem = nil
        routines.clearActionProblem()
        Task { @MainActor in
            await routines.load()
            if routines.hasLoaded, routines.problem == nil {
                lastLoadedAt = Date()
            }
        }
    }
}

struct RoutineDetail: View {
    let routineId: String
    let workspace: Workspace

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var confirmDelete = false
    @State private var localProblem: String?
    @State private var isToggling = false
    @State private var isRunning = false
    @State private var isDeleting = false
    @State private var lastLoadedAt: Date?

    private var routines: RoutinesModel {
        workspace.session.routines
    }

    private var routine: Routine? {
        routines.routine(id: routineId)
    }

    var body: some View {
        ScreenFrame(
            title: "Routine",
            surface: .canvas,
            leading: AnyView(
                RoundAction(
                    symbol: .back,
                    label: "Back",
                    surface: .canvas
                ) {
                    _ = workspace.router.pop()
                }
            )
        ) {
            content
        }
        .task(id: routineId) {
            await loadDetail()
        }
        .deleteConfirmation(
            isPresented: $confirmDelete,
            name: routine?.title ?? "routine",
            whatIsLost: "This removes the routine and its run history."
        ) {
            deleteRoutine()
        }
    }

    @ViewBuilder
    private var content: some View {
        if let routine {
            VStack(spacing: 0) {
                if let problem = routines.runsProblem {
                    if ConnectionCopy.isUnreachable(text: problem) {
                        StateNote(kind: .offline, retry: reloadDetail)
                    } else if !routines.runs.isEmpty {
                        StateNote(
                            kind: .inline(
                                message: "Can't update.",
                                lastChecked: lastLoadedAt.map(ConnectionCopy.timeText)
                            ),
                            retry: reloadDetail
                        )
                    }
                }
                ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(routine.title)
                        .font(TypeStyle.docTitle)
                        .foregroundStyle(style.ink.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, Spacing.lg)
                        .padding(.bottom, Spacing.md)
                    SettingsGroup {
                        SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                            Toggle(
                                isOn: Binding(
                                    get: { routine.enabled },
                                    set: { newValue in
                                        setEnabled(newValue)
                                    }
                                )
                            ) {
                                Text("On a schedule")
                            }
                            .toggleStyle(GroupToggleStyle(style: style))
                            .disabled(isToggling || isDeleting)
                            .padding(.vertical, Spacing.xs)
                        }
                        SettingsRow(showsDivider: false, dividerLeading: Spacing.md) {
                            HStack(alignment: .center, spacing: Spacing.sm) {
                                VStack(alignment: .leading, spacing: Spacing.xxs) {
                                    Text(WorkDateFormat.routineSummary(for: routine))
                                        .font(TypeStyle.body)
                                        .foregroundStyle(style.ink.color)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text("Time zone: \(routine.timeZone)")
                                        .font(TypeStyle.second)
                                        .foregroundStyle(style.quiet.color)
                                }
                                Spacer(minLength: Spacing.xs)
                                if isRunning {
                                    WorkRing()
                                } else {
                                    TextAction(
                                        title: "Run now",
                                        isEnabled: !routines.isWorking && !isDeleting
                                    ) {
                                        runNow()
                                    }
                                }
                            }
                            .padding(.vertical, Spacing.xs)
                        }
                    }
                    GroupLabel(title: "Prompt")
                    Text(verbatim: routine.prompt)
                        .font(TypeStyle.body)
                        .foregroundStyle(style.ink.color)
                        .readingLeading()
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, Spacing.sm)
                    GroupLabel(title: "Last runs")
                    runsSection
                    if let problem = localProblem ?? routines.actionProblem {
                        Text(problem)
                            .font(TypeStyle.second)
                            .foregroundStyle(style.danger.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, Spacing.sm)
                            .accessibilityLabel("Error: \(problem)")
                    }
                    actionsRow(routine: routine)
                }
                .padding(.horizontal, GeometryTokens.textEdge)
                .padding(.bottom, Spacing.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
                .readingColumn()
                }
            }
        } else if let problem = routines.runsProblem {
            if ConnectionCopy.isUnreachable(text: problem) {
                StateNote(kind: .offline, retry: reloadDetail)
                    .fillsPage()
            } else {
                StateNote(
                    kind: .error(message: ConnectionCopy.message(text: problem)),
                    retry: reloadDetail
                )
            }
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
    private var runsSection: some View {
        if routines.runsLoading && routines.runs.isEmpty {
            HStack {
                DelayedWorkRing()
                Spacer(minLength: 0)
            }
            .padding(.vertical, Spacing.sm)
        } else if let problem = routines.runsProblem, routines.runs.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(ConnectionCopy.message(text: problem))
                    .font(TypeStyle.second)
                    .foregroundStyle(style.danger.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Error: \(ConnectionCopy.message(text: problem))")
                TextAction(title: "Try again") {
                    reloadDetail()
                }
            }
            .padding(.vertical, Spacing.xs)
        } else if routines.runs.isEmpty {
            Text("No runs yet.")
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
                .padding(.vertical, Spacing.xs)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(routines.runs.enumerated()), id: \.element.id) { index, run in
                    if index > 0 {
                        RowSeparator(leading: 0)
                    }
                    RoutineRunRow(run: run)
                }
            }
        }
    }

    @ViewBuilder
    private func actionsRow(routine: Routine) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                actionsEdit(routine)
                actionsDelete
            }
            .padding(.top, Spacing.lg)
        } else {
            HStack(spacing: Spacing.sm) {
                actionsEdit(routine)
                Spacer(minLength: Spacing.xs)
                actionsDelete
            }
            .padding(.top, Spacing.lg)
        }
    }

    private func actionsEdit(_ routine: Routine) -> some View {
        TextAction(title: "Edit") {
            workspace.router.presentSheet(.routineEditor(routineId: routine.id))
        }
    }

    private var actionsDelete: some View {
        TextAction(
            title: "Delete",
            role: .destructive,
            isEnabled: !isDeleting
        ) {
            localProblem = nil
            routines.clearActionProblem()
            confirmDelete = true
        }
    }

    @MainActor
    private func loadDetail() async {
        let model = await MainActor.run {
            workspace.session.routines
        }
        await model.loadDetail(id: routineId)
        if model.runsProblem == nil {
            lastLoadedAt = Date()
        }
    }

    private func reloadDetail() {
        Task { @MainActor in
            await loadDetail()
        }
    }

    private func setEnabled(_ value: Bool) {
        guard !isToggling else {
            return
        }
        localProblem = nil
        routines.clearActionProblem()
        isToggling = true
        Task { @MainActor in
            let changed = await routines.setEnabled(id: routineId, enabled: value)
            isToggling = false
            if !changed {
                localProblem = routines.actionProblem
                    ?? "The routine couldn't be changed. Try again."
            }
        }
    }

    private func runNow() {
        guard !isRunning else {
            return
        }
        localProblem = nil
        routines.clearActionProblem()
        isRunning = true
        Task { @MainActor in
            let task = await routines.runNow(id: routineId)
            if task != nil {
                await routines.loadDetail(id: routineId)
            } else {
                localProblem = routines.actionProblem
                    ?? "The routine couldn't start. Try again."
            }
            isRunning = false
        }
    }

    private func deleteRoutine() {
        guard !isDeleting else {
            return
        }
        localProblem = nil
        routines.clearActionProblem()
        isDeleting = true
        Task { @MainActor in
            let deleted = await routines.delete(id: routineId)
            isDeleting = false
            if deleted || routines.routine(id: routineId) == nil {
                _ = workspace.router.pop()
            } else {
                localProblem = routines.actionProblem
                    ?? "The routine couldn't be deleted. Try again."
            }
        }
    }
}

private struct RoutineRunRow: View {
    let run: RoutineRun

    @Environment(\.style) private var style

    private var statusText: String {
        switch run.status {
        case .queued:
            return "Queued"
        case .running:
            return "Running"
        case .waitingApproval:
            return "Needs you"
        case .completed:
            return "Done"
        case .failed:
            return "Failed"
        case .canceled:
            return "Stopped"
        case .skipped:
            return "Skipped"
        case .unknown:
            return "Status unknown"
        }
    }

    private var statusColor: StyleChannels {
        switch run.status {
        case .failed:
            return style.danger
        case .skipped, .canceled:
            return style.quiet
        default:
            return style.ink
        }
    }

    private var detailText: String? {
        if let summary = run.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty {
            return summary
        }
        if let error = run.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
           !error.isEmpty {
            return error
        }
        if let reason = run.skipReason {
            return reason.label
        }
        return run.trigger.label
    }

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.sm) {
            VStack(alignment: .leading, spacing: GeometryTokens.titleToSecond) {
                Text(statusText)
                    .font(TypeStyle.title)
                    .foregroundStyle(statusColor.color)
                if let detailText {
                    Text(detailText)
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Spacing.xs)
            Text(WorkDateFormat.compact(run.startedAt))
                .font(TypeStyle.fixedDigits(TypeStyle.meta))
                .foregroundStyle(style.quiet.color)
                .lineLimit(1)
        }
        .padding(.vertical, Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
