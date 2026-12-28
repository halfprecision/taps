import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

enum WorkFormMode: Hashable, Sendable {
    case newTask
    case newRoutine
    case routine(id: String?)
}

enum WorkDateFormat {
    static func time(_ date: Date, timeZone: TimeZone? = nil) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        if let timeZone {
            formatter.timeZone = timeZone
        }
        return formatter.string(from: date)
    }

    static func compact(
        _ date: Date,
        now: Date = Date(),
        timeZone: TimeZone? = nil
    ) -> String {
        var calendar = Calendar.current
        if let timeZone {
            calendar.timeZone = timeZone
        }
        if calendar.isDate(date, inSameDayAs: now) {
            return time(date, timeZone: timeZone)
        }
        if calendar.isDateInYesterday(date) {
            return "Yesterday"
        }
        return dayText(date, calendar: calendar)
    }

    static func dayText(_ date: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    static func nextRun(
        _ date: Date,
        now: Date = Date(),
        timeZone: TimeZone? = nil
    ) -> String {
        var calendar = Calendar.current
        if let timeZone {
            calendar.timeZone = timeZone
        }
        let clock = time(date, timeZone: timeZone)
        if calendar.isDate(date, inSameDayAs: now) {
            let hour = calendar.component(.hour, from: date)
            return hour >= 18 ? "tonight at \(clock)" : "today at \(clock)"
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)),
           calendar.isDate(date, inSameDayAs: tomorrow) {
            return "tomorrow at \(clock)"
        }
        let weekday = DateFormatter()
        weekday.calendar = calendar
        weekday.timeZone = calendar.timeZone
        weekday.dateFormat = "EEEE"
        return "\(weekday.string(from: date)) at \(clock)"
    }

    static func routineSummary(
        for routine: Routine,
        now: Date = Date()
    ) -> String {
        let base = RoutineScheduleFormatter.summary(for: routine, now: now)
        guard routine.enabled, let next = routine.nextRunAt else {
            return base
        }
        if base.contains("next") {
            return base
        }
        let zone = TimeZone(identifier: routine.timeZone)
        return "\(base) · next \(nextRun(next, now: now, timeZone: zone))"
    }
}

struct WorkForm: View {
    let mode: WorkFormMode
    let workspace: Workspace

    @Environment(\.style) private var style
    @State private var ready = false
    @State private var loadFailed = false
    @State private var loadAttempt = 0
    @State private var title = ""
    @State private var prompt = ""
    @State private var schedule = RoutineScheduleDraft()
    @State private var enabled = true
    @State private var hourText = "09"
    @State private var minuteText = "00"
    @State private var dayText = "1"
    @State private var original: Snapshot?
    @State private var problem: String?
    @State private var isSaving = false

    private struct Snapshot: Equatable {
        let title: String
        let prompt: String
        let schedule: RoutineScheduleDraft
        let enabled: Bool
        let hourText: String
        let minuteText: String
        let dayText: String
    }

    private struct LoadKey: Hashable {
        let mode: WorkFormMode
        let attempt: Int
    }

    private var registrationID: String {
        switch mode {
        case .newTask:
            return "work-form-new-task"
        case .newRoutine:
            return "work-form-new-routine"
        case .routine(let id):
            return "work-form-routine-\(id ?? "new")"
        }
    }

    private var formTitle: String {
        switch mode {
        case .newTask:
            return "New task"
        case .newRoutine:
            return "New routine"
        case .routine(let id):
            return id == nil ? "New routine" : "Edit routine"
        }
    }

    private var formName: String {
        let value = original?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !value.isEmpty {
            return value
        }
        switch mode {
        case .newTask:
            return "task"
        default:
            return "routine"
        }
    }

    private var snapshot: Snapshot {
        Snapshot(
            title: title,
            prompt: prompt,
            schedule: schedule,
            enabled: enabled,
            hourText: hourText,
            minuteText: minuteText,
            dayText: dayText
        )
    }

    private var isDirty: Bool {
        guard ready, let original else {
            return false
        }
        return snapshot != original
    }

    var body: some View {
        ScreenFrame(
            title: formTitle,
            surface: .plane,
            leading: AnyView(
                TextAction(title: "Cancel") {
                    workspace.requestSheetClose()
                }
            ),
            trailing: AnyView(
                HeaderSave(isEnabled: ready, isBusy: isSaving) {
                    Task {
                        if await save() {
                            workspace.requestSheetClose()
                        }
                    }
                }
            )
        ) {
            content
        }
        .task(id: LoadKey(mode: mode, attempt: loadAttempt)) {
            await loadIfNeeded()
        }
        .onAppear {
            if ready {
                registerDirtyForm()
            }
        }
        .onDisappear {
            workspace.dirtyForms.unregister(id: registrationID)
        }
        .onChange(of: snapshot) { _, _ in
            if ready {
                problem = nil
                workspace.dirtyForms.refresh()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !ready {
            if loadFailed {
                StateNote(
                    kind: .error(message: "That routine no longer exists."),
                    retry: {
                        loadFailed = false
                        loadAttempt += 1
                    }
                )
            } else {
                VStack {
                    DelayedWorkRing()
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 80)
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.md) {
                    if isRoutineMode {
                        routineFields
                    } else {
                        taskFields
                    }
                    if let problem {
                        Text(problem)
                            .font(TypeStyle.second)
                            .foregroundStyle(style.danger.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("Error: \(problem)")
                    }
                }
                .padding(.horizontal, GeometryTokens.textEdge)
                .padding(.top, Spacing.lg)
                .padding(.bottom, Spacing.xl)
            }
        }
    }

    private var isRoutineMode: Bool {
        switch mode {
        case .newTask:
            return false
        case .newRoutine, .routine:
            return true
        }
    }

    private var taskFields: some View {
        SettingsGroup {
            SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                fieldColumn(title: "Title") {
                    WorkTextArea(
                        text: $title,
                        placeholder: "Title",
                        minHeight: 24,
                        maxHeight: 96,
                        accessibilityLabel: "Title"
                    )
                }
            }
            SettingsRow {
                fieldColumn(title: "Prompt") {
                    WorkTextArea(
                        text: $prompt,
                        placeholder: "What should the task do?",
                        minHeight: 96,
                        maxHeight: 240,
                        accessibilityLabel: "Prompt"
                    )
                }
            }
        }
    }

    private var routineFields: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup {
                SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                    fieldColumn(title: "Title") {
                        WorkTextArea(
                            text: $title,
                            placeholder: "Title",
                            minHeight: 24,
                            maxHeight: 96,
                            accessibilityLabel: "Title"
                        )
                    }
                }
                SettingsRow {
                    fieldColumn(title: "Prompt") {
                        WorkTextArea(
                            text: $prompt,
                            placeholder: "What should the routine do?",
                            minHeight: 96,
                            maxHeight: 240,
                            accessibilityLabel: "Prompt"
                        )
                    }
                }
            }
            GroupLabel(title: "Schedule")
            SettingsGroup {
                scheduleRows
            }
        }
    }

    private func fieldColumn<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(title)
                .font(TypeStyle.label)
                .foregroundStyle(style.quiet.color)
            content()
        }
        .padding(.vertical, Spacing.sm)
    }

    @ViewBuilder
    private var scheduleRows: some View {
        SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
            Menu {
                ForEach(RoutineFrequency.presets, id: \.id) { frequency in
                    Button(frequencyTitle(frequency)) {
                        schedule.useCustomCron = false
                        schedule.frequency = frequency
                    }
                }
                Button("Custom cron") {
                    schedule.useCustomCron = true
                }
            } label: {
                RowLabel(
                    title: "Repeats",
                    second: schedule.useCustomCron
                        ? "Custom cron"
                        : frequencyTitle(schedule.frequency),
                    showsArrow: true
                )
                .padding(.vertical, Spacing.sm)
            }
        }
        if schedule.useCustomCron {
            SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                fieldColumn(title: "Cron expression") {
                    WorkTextField(
                        text: Binding(
                            get: { schedule.customCron },
                            set: { schedule.customCron = $0 }
                        ),
                        placeholder: "0 2 * * *",
                        accessibilityLabel: "Cron expression"
                    )
                }
            }
        } else {
            if schedule.frequency == .week {
                ForEach(RoutineWeekday.allCases) { weekday in
                    SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                        weekdayRow(weekday)
                    }
                }
            }
            if schedule.frequency.usesClockTime {
                SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                    timeRow
                }
            }
            if schedule.frequency == .month {
                SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                    fieldColumn(title: "Day of month") {
                        WorkTextField(
                            text: $dayText,
                            placeholder: "1",
                            accessibilityLabel: "Day of month"
                        )
                        .frame(maxWidth: 80, alignment: .leading)
                    }
                }
            }
        }
        SettingsRow(showsDivider: false, dividerLeading: Spacing.md) {
            fieldColumn(title: "Time zone") {
                WorkTextField(
                    text: Binding(
                        get: { schedule.timeZone },
                        set: { schedule.timeZone = $0 }
                    ),
                    placeholder: "UTC",
                    accessibilityLabel: "Time zone"
                )
            }
        }
    }

    private var timeRow: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text("Time")
                .font(TypeStyle.label)
                .foregroundStyle(style.quiet.color)
            HStack(spacing: Spacing.xs) {
                WorkTextField(
                    text: $hourText,
                    placeholder: "09",
                    accessibilityLabel: "Hour"
                )
                .frame(width: 56)
                Text(":")
                    .font(TypeStyle.body)
                    .foregroundStyle(style.ink.color)
                WorkTextField(
                    text: $minuteText,
                    placeholder: "00",
                    accessibilityLabel: "Minute"
                )
                .frame(width: 56)
            }
        }
        .padding(.vertical, Spacing.sm)
    }

    private func weekdayRow(_ weekday: RoutineWeekday) -> some View {
        let selected = schedule.weekdays.contains(weekday)
        return Button {
            if selected {
                schedule.weekdays.remove(weekday)
            } else {
                schedule.weekdays.insert(weekday)
            }
            workspace.dirtyForms.refresh()
        } label: {
            HStack {
                Text(weekday.fullName)
                    .font(TypeStyle.body)
                    .foregroundStyle(style.ink.color)
                Spacer(minLength: Spacing.xs)
                if selected {
                    Icon(
                        symbol: .selected,
                        size: GeometryTokens.rowIconSize,
                        scalesWithText: false
                    )
                    .foregroundStyle(style.link.color)
                }
            }
            .frame(minHeight: GeometryTokens.minimumTouch)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainFocusButtonStyle(shape: .row))
        .accessibilityLabel(weekday.fullName)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func frequencyTitle(_ frequency: RoutineFrequency) -> String {
        switch frequency {
        case .minutes15:
            return "Every 15 minutes"
        case .minutes30:
            return "Every 30 minutes"
        case .hours(let count):
            return count == 1 ? "Every hour" : "Every \(count) hours"
        case .day:
            return "Every day"
        case .week:
            return "Every week"
        case .month:
            return "Every month"
        }
    }

    @MainActor
    private func loadIfNeeded() async {
        guard !ready else {
            return
        }
        loadFailed = false
        if case .routine(let id) = mode, let id {
            let existing = workspace.session.routines.routine(id: id)
            let routine: Routine?
            if let existing {
                routine = existing
            } else {
                await workspace.session.routines.load()
                routine = workspace.session.routines.routine(id: id)
            }
            guard let routine else {
                loadFailed = true
                return
            }
            let draft = RoutineFormDraft(routine: routine)
            title = draft.title
            prompt = draft.prompt
            schedule = draft.schedule
            enabled = draft.enabled
            hourText = String(format: "%02d", draft.schedule.hour)
            minuteText = String(format: "%02d", draft.schedule.minute)
            dayText = "\(draft.schedule.dayOfMonth)"
            original = snapshot
            ready = true
            registerDirtyForm()
            workspace.dirtyForms.refresh()
            return
        }
        if case .newTask = mode, let seed = workspace.newTaskSeed {
            title = seed.title
            prompt = seed.prompt
            workspace.newTaskSeed = nil
        }
        if isRoutineMode {
            schedule = RoutineScheduleDraft()
            hourText = String(format: "%02d", schedule.hour)
            minuteText = String(format: "%02d", schedule.minute)
            dayText = "\(schedule.dayOfMonth)"
        }
        original = snapshot
        ready = true
        registerDirtyForm()
        workspace.dirtyForms.refresh()
    }

    private func registerDirtyForm() {
        workspace.dirtyForms.register(
            DirtyFormRegistration(
                id: registrationID,
                name: formName,
                isDirty: { isDirty },
                canSave: { ready && !isSaving },
                save: { await save() },
                discard: {
                    restoreOriginal()
                    workspace.dirtyForms.refresh()
                },
                finish: {
                    workspace.requestSheetClose()
                }
            )
        )
    }

    private func restoreOriginal() {
        guard let original else {
            return
        }
        title = original.title
        prompt = original.prompt
        schedule = original.schedule
        enabled = original.enabled
        hourText = original.hourText
        minuteText = original.minuteText
        dayText = original.dayText
        problem = nil
    }

    private func parsedSchedule() -> Result<RoutineScheduleDraft, WorkFormValidationError> {
        var draft = schedule
        if !draft.useCustomCron && draft.frequency.usesClockTime {
            guard let hour = Int(hourText.trimmingCharacters(in: .whitespaces)),
                  (0...23).contains(hour),
                  let minute = Int(minuteText.trimmingCharacters(in: .whitespaces)),
                  (0...59).contains(minute) else {
                return .failure(.schedule("Enter a valid time."))
            }
            if draft.frequency == .month {
                guard let day = Int(dayText.trimmingCharacters(in: .whitespaces)),
                      (1...31).contains(day) else {
                    return .failure(.schedule("Choose a day from 1 to 31."))
                }
                draft.dayOfMonth = day
            }
            draft.hour = hour
            draft.minute = minute
        }
        return .success(draft)
    }

    @MainActor
    private func save() async -> Bool {
        guard ready, !isSaving else {
            return false
        }
        problem = nil
        if isRoutineMode {
            let parsed = parsedSchedule()
            let draftSchedule: RoutineScheduleDraft
            switch parsed {
            case .failure(let error):
                problem = error.message
                workspace.dirtyForms.refresh()
                return false
            case .success(let value):
                draftSchedule = value
            }
            let draft = RoutineFormDraft(
                title: title,
                prompt: prompt,
                schedule: draftSchedule,
                enabled: enabled
            )
            let payload: RoutineFormPayload
            switch draft.validate() {
            case .failure(let error):
                problem = error.message
                workspace.dirtyForms.refresh()
                return false
            case .success(let value):
                payload = value
            }
            isSaving = true
            defer {
                isSaving = false
            }
            let saved: Routine?
            switch mode {
            case .newRoutine:
                saved = await workspace.session.routines.create(
                    title: payload.title,
                    prompt: payload.prompt,
                    schedule: payload.schedule,
                    timeZone: payload.timeZone,
                    enabled: payload.enabled
                )
            case .routine(let id):
                if let id {
                    saved = await workspace.session.routines.update(
                        id: id,
                        RoutinePatch(
                            title: payload.title,
                            prompt: payload.prompt,
                            schedule: payload.schedule,
                            timeZone: payload.timeZone,
                            enabled: nil
                        )
                    )
                } else {
                    saved = await workspace.session.routines.create(
                        title: payload.title,
                        prompt: payload.prompt,
                        schedule: payload.schedule,
                        timeZone: payload.timeZone,
                        enabled: payload.enabled
                    )
                }
            case .newTask:
                saved = nil
            }
            guard saved != nil else {
                problem = workspace.session.routines.actionProblem
                    ?? "The routine couldn't be saved. Try again."
                workspace.dirtyForms.refresh()
                return false
            }
            workspace.session.routines.clearActionProblem()
            original = snapshot
            workspace.dirtyForms.refresh()
            return true
        }
        let draft = TaskFormDraft(title: title, prompt: prompt)
        let payload: TaskFormPayload
        switch draft.validate() {
        case .failure(let error):
            problem = error.message
            workspace.dirtyForms.refresh()
            return false
        case .success(let value):
            payload = value
        }
        isSaving = true
        defer {
            isSaving = false
        }
        let created = await workspace.session.tasks.create(
            title: payload.title,
            prompt: payload.prompt,
            chatId: nil
        )
        guard created != nil else {
            problem = workspace.session.tasks.actionProblem
                ?? "The task couldn't be created. Try again."
            workspace.dirtyForms.refresh()
            return false
        }
        workspace.session.tasks.clearActionProblem()
        original = snapshot
        workspace.dirtyForms.refresh()
        return true
    }
}

private struct WorkTextArea: View {
    @Binding var text: String
    let placeholder: String
    let minHeight: CGFloat
    let maxHeight: CGFloat
    let accessibilityLabel: String

    @Environment(\.style) private var style
    @State private var selection = NSRange(location: 0, length: 0)
    @State private var isFocused = false
    @State private var measuredHeight: CGFloat = 0

    private var contentHeight: CGFloat {
        min(max(minHeight, measuredHeight), maxHeight)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(TypeStyle.body)
                    .foregroundStyle(style.quiet.color)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            NativeTextEditor(
                text: $text,
                selection: $selection,
                isFocused: $isFocused,
                measuredHeight: $measuredHeight,
                maxHeight: maxHeight,
                accessibilityLabel: accessibilityLabel
            )
            .frame(height: contentHeight)
            .appFieldFocusRing(isFocused: isFocused, shape: .field)
        }
        .frame(minHeight: max(minHeight, 24), alignment: .leading)
    }
}

private struct WorkTextField: View {
    @Binding var text: String
    let placeholder: String
    let accessibilityLabel: String

    @Environment(\.style) private var style
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .font(TypeStyle.body)
            .foregroundStyle(style.ink.color)
            .textFieldStyle(PlainTextFieldStyle())
            .frame(minHeight: GeometryTokens.minimumTouch)
            .focused($isFocused)
            .appFieldFocusRing(isFocused: isFocused, shape: .field)
            .accessibilityLabel(accessibilityLabel)
    }
}
