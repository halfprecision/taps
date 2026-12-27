import SwiftUI
import TapsCore

struct ApprovalSheet: View {
    let approval: Approval
    let session: SessionModel

    @State private var selectedOptionID: String?

    init(approval: Approval, session: SessionModel) {
        self.approval = approval
        self.session = session
        _selectedOptionID = State(initialValue: Self.initialSelection(for: approval))
    }

    private var approvals: ApprovalsModel {
        session.approvals
    }

    private var working: Bool {
        approvals.isWorking(approval)
    }

    private var selectedOption: ApprovalOption? {
        guard let selectedOptionID else {
            return nil
        }
        return approval.options.first { $0.id == selectedOptionID }
    }

    private var confirmEnabled: Bool {
        if working {
            return false
        }
        if approval.kind == .choice {
            return selectedOptionID != nil
        }
        return true
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 16)
                .padding(.top, 14)
            ScrollView {
                VStack(spacing: 12) {
                    ApprovalIconTile(
                        approval: approval,
                        size: 64,
                        imageSize: 38,
                        cornerRadius: 16
                    )
                    Text(approval.title)
                        .font(TypeToken.sectionTitle.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    if !approval.serviceLine.isEmpty {
                        Text(approval.serviceLine)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                            .multilineTextAlignment(.center)
                    }
                    if !approval.facts.isEmpty {
                        CardGroup {
                            SeparatedRows(approval.facts) { fact in
                                factRow(fact)
                            }
                        }
                    }
                    if approval.factsCut {
                        Text("Some values are too long to show in full.")
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let warning = approval.warning {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 13, weight: .regular))
                                .foregroundStyle(Palette.attention.color)
                            Text(warning)
                                .font(TypeToken.secondary.font)
                                .foregroundStyle(Palette.attention.color)
                                .multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if approval.kind == .choice {
                        choiceOptions
                    }
                    if let problem = approvals.problem(for: approval) {
                        Text(problem)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.attention.color)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 14)
            }
            #if os(macOS)
            .frame(maxHeight: 520)
            #endif
            footer
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .background(Palette.surfaceRaised.color.ignoresSafeArea())
    }

    private var topBar: some View {
        ZStack {
            HStack {
                Button {
                    approvals.close()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.textPrimary.color)
                        .frame(width: 32, height: 32)
                        .background(Palette.selection.color, in: Circle())
                        .frame(width: Metrics.roundButton, height: Metrics.roundButton)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // Escape closes; no button is the default one, so Return never answers.
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close")
                Spacer(minLength: 0)
            }
            if let position = approvals.position(of: approval) {
                Text(position)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
        }
        .frame(minHeight: Metrics.roundButton)
    }

    @ViewBuilder
    private func factRow(_ fact: ApprovalFact) -> some View {
        let label = fact.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let fullWidth = label.isEmpty || fact.value.count > 32
        if fullWidth {
            VStack(alignment: .leading, spacing: 3) {
                if !label.isEmpty {
                    Text(label)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                }
                Text(fact.value)
                    .font(usesCodeFont(fact) ? TypeToken.code.font : TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                Spacer(minLength: 8)
                Text(fact.value)
                    .font(usesCodeFont(fact) ? TypeToken.code.font : TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    private func usesCodeFont(_ fact: ApprovalFact) -> Bool {
        guard approval.risk == .permanent, approval.kind == .action else {
            return false
        }
        if fact.label.isEmpty {
            return true
        }
        return approval.facts.contains { $0.id == fact.id + 1 && $0.label.isEmpty }
    }

    private var choiceOptions: some View {
        VStack(spacing: 0) {
            ForEach(approval.options) { option in
                optionRow(option)
            }
        }
        .background(
            Palette.surface.color,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    private func optionRow(_ option: ApprovalOption) -> some View {
        let selected = selectedOptionID == option.id
        return Button {
            selectedOptionID = option.id
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(
                        (selected ? Palette.action : Palette.textSecondary).color
                    )
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label)
                        .font(TypeToken.body.font.weight(.semibold))
                        .foregroundStyle(Palette.textPrimary.color)
                        .multilineTextAlignment(.leading)
                    if approval.recommendedOptionId == option.id {
                        Text("Taps would take this.")
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                    }
                    if !option.detail.isEmpty {
                        Text(option.detail)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected ? Palette.selection.color : Color.clear,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    private var footer: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                sheetButton(
                    title: approval.declineLabel,
                    fill: Palette.selection,
                    foreground: Palette.textPrimary,
                    isWorking: false,
                    isEnabled: !working
                ) {
                    Task {
                        await approvals.answer(approval, with: .deny)
                    }
                }
                sheetButton(
                    title: approval.confirmLabel(selected: selectedOption),
                    fill: Palette.action,
                    foreground: Palette.userBubbleText,
                    isWorking: working,
                    isEnabled: confirmEnabled
                ) {
                    Task {
                        let optionId = approval.kind == .choice ? selectedOptionID : nil
                        await approvals.answer(approval, with: .approve(optionId: optionId))
                    }
                }
            }
            Text("Closing this card keeps it waiting.")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textHint.color)
                .multilineTextAlignment(.center)
        }
    }

    private func sheetButton(
        title: String,
        fill: ColorToken,
        foreground: ColorToken,
        isWorking: Bool,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isWorking {
                    ProgressView()
                        .controlSize(.small)
                        .tint(foreground.color)
                }
                Text(title)
                    .font(TypeToken.body.font.weight(.semibold))
                    .foregroundStyle(isEnabled || isWorking ? foreground.color : Palette.textHint.color)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(
                (isEnabled || isWorking ? fill : Palette.selection).color,
                in: Capsule()
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled || isWorking)
    }

    static func detentHeight(for approval: Approval) -> CGFloat {
        var height: CGFloat = 310
        if approval.kind == .choice {
            height += CGFloat(min(approval.options.count, 6)) * 62
        } else {
            height += CGFloat(min(approval.facts.count, 6)) * 42
            if approval.factsCut {
                height += 26
            }
        }
        if approval.warning != nil {
            height += 34
        }
        if !approval.serviceLine.isEmpty {
            height += 8
        }
        return min(max(height, 360), 680)
    }

    private static func initialSelection(for approval: Approval) -> String? {
        guard approval.kind == .choice,
              let recommended = approval.recommendedOptionId,
              approval.options.contains(where: { $0.id == recommended }) else {
            return nil
        }
        return recommended
    }
}

private struct ApprovalSheetModifier: ViewModifier {
    let session: SessionModel

    func body(content: Content) -> some View {
        content
            .sheet(
                item: Binding(
                    get: { session.approvals.opened },
                    set: { newValue in
                        if let newValue {
                            session.approvals.open(newValue)
                        } else {
                            session.approvals.close()
                        }
                    }
                )
            ) { approval in
                sheetContent(approval)
            }
            .task {
                await session.approvals.watch()
            }
    }

    @ViewBuilder
    private func sheetContent(_ approval: Approval) -> some View {
        #if os(macOS)
        ApprovalSheet(approval: approval, session: session)
            .frame(width: 420)
        #else
        ApprovalSheet(approval: approval, session: session)
            .presentationDetents([
                .height(ApprovalSheet.detentHeight(for: approval)),
                .large,
            ])
            .presentationDragIndicator(.hidden)
            .presentationBackground(Palette.surfaceRaised.color)
        #endif
    }
}

extension View {
    func approvalSheet(session: SessionModel) -> some View {
        modifier(ApprovalSheetModifier(session: session))
    }
}
