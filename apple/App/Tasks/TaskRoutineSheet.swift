import Foundation
import SwiftUI
import TapsCore

private enum TaskCreateMode: Hashable {
    case now
    case schedule
}

private extension View {
    @ViewBuilder
    func routineSheetChrome() -> some View {
        #if os(iOS)
        self
            .presentationBackground(Palette.background.color)
            .presentationDragIndicator(.visible)
        #else
        self
            .frame(minWidth: 480, minHeight: 620)
        #endif
    }
}

struct TaskRoutineSheet: View {
    let session: SessionModel
    let mode: TaskSheetMode
    let editingRoutine: Routine?

    @Environment(\.dismiss) private var dismiss
    @State private var createMode: TaskCreateMode = .now
    @State private var promptText = ""
    @State private var titleText = ""
    @State private var titleEdited = false
    @State private var draft: RoutineScheduleDraft
    @State private var showsAdvanced = false
    @State private var localError: String? = nil
    @State private var isSubmitting = false

    init(
        session: SessionModel,
        mode: TaskSheetMode,
        editingRoutine: Routine? = nil,
        defaultToSchedule: Bool = false
    ) {
        self.session = session
        self.mode = mode
        self.editingRoutine = editingRoutine
        if case .editRoutine = mode, let routine = editingRoutine {
            _createMode = State(initialValue: .schedule)
            _promptText = State(initialValue: routine.prompt)
            _titleText = State(initialValue: routine.title)
            _titleEdited = State(initialValue: true)
            _draft = State(initialValue: RoutineScheduleDraft(
                schedule: routine.schedule,
                timeZone: routine.timeZone
            ))
        } else {
            _createMode = State(initialValue: defaultToSchedule ? .schedule : .now)
            _promptText = State(initialValue: "")
            _titleText = State(initialValue: "")
            _titleEdited = State(initialValue: false)
            _draft = State(initialValue: RoutineScheduleDraft())
        }
    }

    private var isEditing: Bool {
        if case .editRoutine = mode {
            return true
        }
        return false
    }

    private var isScheduleView: Bool {
        isEditing || createMode == .schedule
    }

    private var isBusy: Bool {
        isSubmitting || session.tasks.isWorking || session.routines.isWorking
    }

    private var sheetTitle: String {
        if isEditing {
            return "Edit routine"
        }
        return createMode == .now ? "New task" : "New routine"
    }

    private var primaryTitle: String {
        if isEditing {
            return "Save changes"
        }
        return createMode == .now ? "Start" : "Save routine"
    }

    private var displayedError: String? {
        if let localError {
            return localError
        }
        if isEditing || createMode == .schedule {
            return session.routines.actionProblem
        }
        return session.tasks.actionProblem
    }

    private var timeZoneIdentifiers: [String] {
        var zones = TimeZone.knownTimeZoneIdentifiers
        zones.sort()
        if !zones.contains(draft.timeZone) {
            zones.insert(draft.timeZone, at: 0)
        }
        return zones
    }

    private var promptBinding: Binding<String> {
        Binding(
            get: { promptText },
            set: { newValue in
                promptText = newValue
                localError = nil
                if !titleEdited {
                    let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    titleText = trimmed.isEmpty ? "" : RoutineTitleDeriver.title(from: newValue)
                }
            }
        )
    }

    private var titleBinding: Binding<String> {
        Binding(
            get: { titleText },
            set: { newValue in
                titleText = newValue
                titleEdited = true
                localError = nil
            }
        )
    }

    var body: some View {
        Group {
            if isEditing && editingRoutine == nil {
                unavailableView
            } else {
                sheetContent
            }
        }
        .background(Palette.background.color.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .routineSheetChrome()
        .interactiveDismissDisabled(isBusy)
        .onAppear {
            session.tasks.clearActionProblem()
            session.routines.clearActionProblem()
        }
        .onChange(of: draft.useCustomCron) { _, isCustom in
            if isCustom && draft.customCron.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                var sentenceDraft = draft
                sentenceDraft.useCustomCron = false
                draft.customCron = sentenceDraft.cronPreview
            }
        }
        .onChange(of: draft.frequency) { _, _ in
            if draft.useCustomCron {
                draft.useCustomCron = false
            }
        }
    }

    private var unavailableView: some View {
        VStack(spacing: 14) {
            Text("That routine is no longer available.")
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .multilineTextAlignment(.center)
            PillButton(title: "Close", style: .secondary) {
                dismiss()
            }
            .frame(maxWidth: 240)
        }
        .padding(Metrics.textMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sheetContent: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    topBar
                    if isScheduleView {
                        if isEditing {
                            titleField
                        }
                        promptField
                        if !isEditing {
                            modePicker
                        }
                        scheduleBuilder
                        if let errorText = scheduleErrorText {
                            Text(errorText)
                                .font(TypeToken.secondary.font)
                                .foregroundStyle(Palette.attention.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        upcomingPreview
                        advancedSection
                    } else {
                        promptField
                        modePicker
                        Text("Runs in the background. You can close the app.")
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                    }
                    if let displayedError {
                        Text(displayedError)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.attention.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(.horizontal, Metrics.textMargin)
                .padding(.top, 18)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
            }
            .dismissesKeyboard()

            primaryButtonBar
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Text(sheetTitle)
                .font(TypeToken.pageTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            RoundButton(
                systemName: "xmark",
                label: "Close",
                size: Metrics.roundButton,
                hitSize: Metrics.roundButton,
                fill: Palette.surfaceRaised.color,
                action: {
                    if !isBusy {
                        dismiss()
                    }
                }
            )
            .disabled(isBusy)
        }
    }

    private var modePicker: some View {
        Picker("Mode", selection: $createMode) {
            Text("Now").tag(TaskCreateMode.now)
            Text("On a schedule").tag(TaskCreateMode.schedule)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(isBusy)
    }

    private var titleField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Title")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            TextField(
                "Title",
                text: titleBinding,
                prompt: Text("Title").foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.body.font)
            .foregroundStyle(Palette.textPrimary.color)
            .tint(Palette.textPrimary.color)
            .textFieldStyle(.plain)
            .plainFieldInput()
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(
                Palette.surface.color,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
        }
    }

    private var promptField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What should Taps do?")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            TextEditor(text: promptBinding)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
                .tint(Palette.textPrimary.color)
                .frame(minHeight: 120)
                .scrollContentBackground(.hidden)
                .padding(10)
                .background(
                    Palette.surface.color,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .accessibilityLabel("What should Taps do?")
        }
    }

    private var scheduleErrorText: String? {
        switch draft.buildSchedule() {
        case .success:
            return nil
        case .failure(let error):
            return error.message
        }
    }

    private var scheduleBuilder: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("Every")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                    Picker("Frequency", selection: $draft.frequency) {
                        ForEach(RoutineFrequency.presets) { frequency in
                            Text(frequency.phrase).tag(frequency)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .foregroundStyle(Palette.textPrimary.color)
                    .tint(Palette.textPrimary.color)
                    .disabled(isBusy)
                }
                if draft.frequency == .week {
                    HStack(spacing: 6) {
                        ForEach(RoutineWeekday.allCases) { weekday in
                            weekdayButton(weekday)
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Days")
                }
                if draft.frequency == .month {
                    HStack(spacing: 8) {
                        Text("on day")
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textPrimary.color)
                        Picker("Day of month", selection: $draft.dayOfMonth) {
                            ForEach(1...31, id: \.self) { day in
                                Text("\(day)").tag(day)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .foregroundStyle(Palette.textPrimary.color)
                        .tint(Palette.textPrimary.color)
                        .disabled(isBusy)
                    }
                }
                if draft.frequency.usesClockTime && !draft.useCustomCron {
                    HStack(spacing: 4) {
                        Text("at")
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textPrimary.color)
                        Picker("Hour", selection: $draft.hour) {
                            ForEach(0..<24, id: \.self) { hour in
                                Text(String(format: "%02d", hour)).tag(hour)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .foregroundStyle(Palette.textPrimary.color)
                        .tint(Palette.textPrimary.color)
                        .disabled(isBusy)
                        Text(":")
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textPrimary.color)
                        Picker("Minute", selection: $draft.minute) {
                            ForEach(0..<60, id: \.self) { minute in
                                Text(String(format: "%02d", minute)).tag(minute)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .foregroundStyle(Palette.textPrimary.color)
                        .tint(Palette.textPrimary.color)
                        .disabled(isBusy)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Palette.surface.color,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }
    }

    private func weekdayButton(_ weekday: RoutineWeekday) -> some View {
        let selected = draft.weekdays.contains(weekday)
        return Button {
            if selected {
                draft.weekdays.remove(weekday)
            } else {
                draft.weekdays.insert(weekday)
            }
            localError = nil
        } label: {
            Text(weekday.shortLabel)
                .font(TypeToken.secondary.font.weight(.semibold))
                .foregroundStyle(
                    selected ? Palette.primaryText.color : Palette.textSecondary.color
                )
                .frame(width: 32, height: 32)
                .background(
                    selected ? Palette.primaryFill.color : Palette.selection.color,
                    in: Circle()
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .accessibilityLabel(weekday.fullName)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var upcomingPreview: some View {
        let summary = draft.upcomingSummary(from: Date())
        return VStack(alignment: .leading, spacing: 4) {
            Text(summary.primary)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
            if let secondary = summary.secondary {
                Text(secondary)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var advancedSection: some View {
        DisclosureGroup(isExpanded: $showsAdvanced) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Time zone")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                    Picker("Time zone", selection: $draft.timeZone) {
                        ForEach(timeZoneIdentifiers, id: \.self) { zone in
                            Text(zone).tag(zone)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .foregroundStyle(Palette.textPrimary.color)
                    .tint(Palette.textPrimary.color)
                    .disabled(isBusy)
                }
                HStack(spacing: 12) {
                    Text("Use cron expression")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                    Spacer(minLength: 0)
                    Toggle(isOn: $draft.useCustomCron) {
                        Text("Use cron expression")
                    }
                    .labelsHidden()
                    .toggleStyle(RoutineSwitchStyle())
                    .disabled(isBusy)
                }
                if draft.useCustomCron {
                    VStack(alignment: .leading, spacing: 6) {
                        TextField(
                            "Cron expression",
                            text: $draft.customCron,
                            prompt: Text("0 7 * * *").foregroundStyle(Palette.textHint.color)
                        )
                        .font(TypeToken.code.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .tint(Palette.textPrimary.color)
                        .textFieldStyle(.plain)
                        .plainFieldInput()
                        .padding(.horizontal, 14)
                        .frame(minHeight: 46)
                        .background(
                            Palette.surface.color,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                        Text("Five fields: minute, hour, day of month, month, weekday.")
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textHint.color)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Cron line")
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                        Text(draft.cronPreview)
                            .font(TypeToken.code.font)
                            .foregroundStyle(Palette.textPrimary.color)
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(.top, 12)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Advanced")
                    .font(TypeToken.body.font.weight(.semibold))
                    .foregroundStyle(Palette.textPrimary.color)
                Text("Time zone, cron line")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
        }
        .tint(Palette.textSecondary.color)
    }

    private var primaryButtonBar: some View {
        VStack(spacing: 0) {
            Divider()
                .overlay(Palette.selection.color)
            PillButton(
                title: primaryTitle,
                style: .primary,
                isWorking: isBusy,
                isEnabled: canSubmit,
                action: submit
            )
            .frame(maxWidth: 560)
            .padding(.horizontal, Metrics.textMargin)
            .padding(.top, 12)
            .padding(.bottom, 12)
        }
        .background(Palette.background.color)
    }

    private var canSubmit: Bool {
        guard !isBusy else {
            return false
        }
        guard !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        if isEditing && titleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        if isScheduleView {
            if case .failure = draft.buildSchedule() {
                return false
            }
        }
        return true
    }

    private func submit() {
        guard !isBusy else {
            return
        }
        localError = nil
        let trimmedPrompt = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedPrompt.isEmpty {
            localError = "Say what it should do."
            return
        }
        let trimmedTitle = isEditing
            ? titleText.trimmingCharacters(in: .whitespacesAndNewlines)
            : RoutineTitleDeriver.title(from: trimmedPrompt)
        if trimmedTitle.isEmpty {
            localError = "Give it a title."
            return
        }
        if isScheduleView {
            let schedule: RoutineSchedule
            switch draft.buildSchedule() {
            case .success(let built):
                schedule = built
            case .failure(let error):
                localError = error.message
                return
            }
            let zone = draft.timeZone.trimmingCharacters(in: .whitespacesAndNewlines)
            isSubmitting = true
            if case .editRoutine(let id) = mode {
                Task {
                    let updated = await session.routines.update(
                        id: id,
                        RoutinePatch(
                            title: trimmedTitle,
                            prompt: trimmedPrompt,
                            schedule: schedule,
                            timeZone: zone
                        )
                    )
                    isSubmitting = false
                    if updated != nil {
                        dismiss()
                    }
                }
            } else {
                Task {
                    let created = await session.routines.create(
                        title: trimmedTitle,
                        prompt: trimmedPrompt,
                        schedule: schedule,
                        timeZone: zone,
                        enabled: true
                    )
                    isSubmitting = false
                    if created != nil {
                        dismiss()
                    }
                }
            }
            return
        }
        isSubmitting = true
        Task {
            let created = await session.tasks.create(
                title: trimmedTitle,
                prompt: trimmedPrompt
            )
            isSubmitting = false
            if created != nil {
                dismiss()
            }
        }
    }
}
