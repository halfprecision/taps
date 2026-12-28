import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

struct QuestionSheet: View {
    let workspace: Workspace
    let approvalId: String?
    var onHeightChange: ((CGFloat) -> Void)? = nil

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var contentHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var reportedHeight: CGFloat = 0
    @State private var pendingSubmit: SubmitAction?

    private enum SubmitAction: Equatable {
        case approve
        case deny
    }

    private var isChooser: Bool {
        approvalId == nil
    }

    private var isPushedQuestion: Bool {
        workspace.router.sheetStack.count > 1
    }

    private var approval: Approval? {
        guard let approvalId else {
            return nil
        }
        if let found = workspace.activity.approvals[approvalId] {
            return found
        }
        return workspace.session.approvals.pending.first(where: { $0.id == approvalId })
    }

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(
                title: "Question",
                surface: .plane,
                showsBottomFade: false,
                leading: {
                    RoundAction(
                        symbol: isPushedQuestion ? .back : .close,
                        label: isPushedQuestion ? "Back" : "Close",
                        surface: .plane
                    ) {
                        if isPushedQuestion {
                            _ = workspace.router.popSheet()
                        } else {
                            workspace.requestSheetClose()
                        }
                    }
                },
                trailing: {
                    EmptyView()
                }
            )
            if isChooser {
                chooserView
            } else {
                detailView
            }
        }
        .background(style.plane.color)
        .onKeyPress(.return) {
            .handled
        }
        .onAppear {
            reportHeight()
            if let approval {
                workspace.decisions.applyApproval(approval)
                if approval.status == .pending {
                    workspace.decisions.clearSelection(for: approval.id)
                }
            }
        }
        .onChange(of: approval) { _, newValue in
            if let newValue {
                workspace.decisions.applyApproval(newValue)
            }
        }
        .onChange(of: dynamicTypeSize) { _, _ in
            reportHeight()
        }
        .onChange(of: contentHeight) { _, _ in
            reportHeight()
        }
        .onChange(of: footerHeight) { _, _ in
            reportHeight()
        }
        .task(id: approval?.id) {
            await watchExpiry()
        }
    }

    private func reportHeight() {
        let total = GeometryTokens.headerHeight
            + max(0, contentHeight)
            + (isChooser ? 0 : max(0, footerHeight))
        guard total > 0, abs(total - reportedHeight) > 0.5 else {
            return
        }
        reportedHeight = total
        onHeightChange?(total)
    }

    private var chooserView: some View {
        var byID: [String: Approval] = [:]
        for approval in workspace.activity.approvals.values {
            byID[approval.id] = approval
        }
        for approval in workspace.session.approvals.pending {
            byID[approval.id] = approval
        }
        let pending = QuestionAttention.pending(Array(byID.values))
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if pending.isEmpty {
                    VStack(spacing: Spacing.xs) {
                        Text("No questions")
                            .font(TypeStyle.heading)
                            .foregroundStyle(style.ink.color)
                            .multilineTextAlignment(.center)
                        Text("Nothing needs an answer right now.")
                            .font(TypeStyle.second)
                            .foregroundStyle(style.quiet.color)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, GeometryTokens.textEdge)
                    .padding(.top, 80)
                    .padding(.bottom, Spacing.lg)
                    .accessibilityElement(children: .combine)
                } else {
                    ForEach(Array(pending.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            RowSeparator(leading: GeometryTokens.rowFlatTextStart)
                        }
                        BrowseRow(
                            twoLines: true,
                            action: {
                                workspace.router.pushSheet(.question(approvalId: item.id))
                            }
                        ) {
                            RowLabel(
                                title: item.title,
                                second: QuestionAttention.firstFactLine(for: item)
                            )
                            .padding(.horizontal, GeometryTokens.textEdge)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, Spacing.lg)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { newHeight in
                contentHeight = newHeight
            }
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private var detailView: some View {
        if let approval {
            detailContent(for: approval)
        } else {
            missingView
        }
    }

    private var missingView: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Text("This question is no longer here.")
                .font(TypeStyle.heading)
                .foregroundStyle(style.ink.color)
                .fixedSize(horizontal: false, vertical: true)
            CommitAction(
                title: "Close",
                role: .secondary,
                expands: false
            ) {
                workspace.requestSheetClose()
            }
        }
        .padding(.horizontal, GeometryTokens.textEdge)
        .padding(.top, Spacing.lg)
        .padding(.bottom, Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { newHeight in
            contentHeight = newHeight
            footerHeight = 0
        }
    }

    private func detailContent(for approval: Approval) -> some View {
        let controller = workspace.decisions
        let presentation = controller.presentation(for: approval)
        let outcomeText = outcomeText(for: approval)
        let isResolved = approval.status != .pending || outcomeText != nil
        let expired = controller.isExpired(approval) && approval.status == .pending
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.md) {
                    if !presentation.support.isSupported {
                        Text(presentation.support.message ?? "This question can't be shown here.")
                            .font(TypeStyle.heading)
                            .foregroundStyle(style.ink.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("Error: \(presentation.support.message ?? "This question can't be shown here.")")
                    } else {
                        detailBody(
                            approval: approval,
                            presentation: presentation,
                            outcomeText: outcomeText,
                            isResolved: isResolved || expired
                        )
                    }
                }
                .padding(.horizontal, GeometryTokens.textEdge)
                .padding(.top, Spacing.md)
                .padding(.bottom, Spacing.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    contentHeight = newHeight
                }
            }
            .frame(maxHeight: .infinity)
            footer(
                approval: approval,
                presentation: presentation,
                outcomeText: outcomeText,
                isResolved: isResolved || expired
            )
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { newHeight in
                footerHeight = newHeight
            }
        }
    }

    @ViewBuilder
    private func detailBody(
        approval: Approval,
        presentation: DecisionPresentation,
        outcomeText: String?,
        isResolved: Bool
    ) -> some View {
        Text(approval.title)
            .font(TypeStyle.docTitle)
            .foregroundStyle(style.ink.color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        if !approval.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(verbatim: approval.detail)
                .font(TypeStyle.body)
                .foregroundStyle(style.ink.color)
                .readingLeading()
                .fixedSize(horizontal: false, vertical: true)
        }
        if let outcomeText {
            Text(outcomeText)
                .font(TypeStyle.title)
                .foregroundStyle(style.ink.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Answer: \(outcomeText)")
        }
        if presentation.support.isSupported {
            factsSection(approval: approval, presentation: presentation)
            if !isResolved && presentation.isChoice {
                choiceList(approval: approval)
            }
            if let footnote = presentation.footnote {
                Text(footnote)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem = workspace.decisions.displayProblem(for: approval.id),
               problem != outcomeText {
                Text(problem)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.danger.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Error: \(problem)")
            }
        }
    }

    @ViewBuilder
    private func factsSection(
        approval: Approval,
        presentation: DecisionPresentation
    ) -> some View {
        let facts = workspace.decisions.displayedFacts(for: approval)
        let controller = workspace.decisions
        if !facts.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                    factRow(fact)
                }
            }
        }
        if presentation.factsCut && !controller.factsAreShown(for: approval.id) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(DecisionPresentation.factsCutNoticeText)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let problem = controller.fullFactsProblems[approval.id] {
                    Text(problem)
                        .font(TypeStyle.second)
                        .foregroundStyle(style.danger.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Error: \(problem)")
                }
                HStack(spacing: Spacing.sm) {
                    if controller.fullFactsLoading.contains(approval.id) {
                        WorkRing()
                    }
                    TextAction(
                        title: DecisionPresentation.showEverythingLabel,
                        isEnabled: !controller.fullFactsLoading.contains(approval.id)
                    ) {
                        Task {
                            _ = await workspace.decisions.showEverything(for: approval)
                        }
                    }
                }
            }
        }
    }

    private func factRow(_ fact: ApprovalFact) -> some View {
        let valueText = Text(verbatim: fact.value)
            .font(TypeStyle.body)
            .foregroundStyle(style.ink.color)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text(fact.label)
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                    valueText
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
                    Text(fact.label)
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                        .frame(width: 88, alignment: .leading)
                    valueText
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(fact.label): \(fact.value)")
    }

    private func choiceList(approval: Approval) -> some View {
        let controller = workspace.decisions
        let locked = controller.isWorking(approval.id)
            || approval.status != .pending
            || controller.isExpired(approval)
        return SettingsGroup {
            ForEach(Array(approval.options.enumerated()), id: \.element.id) { index, option in
                let selected = controller.selectedOption(for: approval.id) == option.id
                SettingsRow(
                    showsDivider: index < approval.options.count - 1,
                    dividerLeading: Spacing.md
                ) {
                    Button {
                        _ = controller.select(optionId: option.id, for: approval)
                    } label: {
                        HStack(alignment: .top, spacing: Spacing.sm) {
                            VStack(alignment: .leading, spacing: GeometryTokens.titleToSecond) {
                                if dynamicTypeSize.isAccessibilitySize {
                                    VStack(alignment: .leading, spacing: Spacing.xxs) {
                                        Text(option.label)
                                            .font(TypeStyle.title)
                                            .foregroundStyle(style.ink.color)
                                            .multilineTextAlignment(.leading)
                                        if approval.recommendedOptionId == option.id {
                                            Text("Recommended")
                                                .font(TypeStyle.meta)
                                                .foregroundStyle(style.quiet.color)
                                        }
                                    }
                                } else {
                                    HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                                        Text(option.label)
                                            .font(TypeStyle.title)
                                            .foregroundStyle(style.ink.color)
                                            .multilineTextAlignment(.leading)
                                        if approval.recommendedOptionId == option.id {
                                            Text("Recommended")
                                                .font(TypeStyle.meta)
                                                .foregroundStyle(style.quiet.color)
                                        }
                                    }
                                }
                                if !option.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Text(verbatim: option.detail)
                                        .font(TypeStyle.second)
                                        .foregroundStyle(style.quiet.color)
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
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
                        .padding(.vertical, Spacing.sm)
                        .frame(maxWidth: .infinity, minHeight: GeometryTokens.rowOneLine, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainFocusButtonStyle(shape: .row))
                    .disabled(locked)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(optionLabel(option: option, recommended: approval.recommendedOptionId == option.id))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private func optionLabel(option: ApprovalOption, recommended: Bool) -> String {
        var parts = [option.label]
        if recommended {
            parts.append("Recommended")
        }
        let detail = option.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if !detail.isEmpty {
            parts.append(detail)
        }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private func footer(
        approval: Approval,
        presentation: DecisionPresentation,
        outcomeText: String?,
        isResolved: Bool
    ) -> some View {
        let controller = workspace.decisions
        let working = controller.isWorking(approval.id)
        if !presentation.support.isSupported || isResolved {
            CommitAction(
                title: "Close",
                role: .secondary,
                expands: true
            ) {
                workspace.requestSheetClose()
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, Spacing.sm)
            .padding(.bottom, Spacing.md)
            .frame(maxWidth: .infinity)
        } else {
            let confirmEnabled = controller.canConfirm(approval) && !working
            let denyEnabled = controller.canDeny(approval) && !working
            VStack(spacing: Spacing.xs) {
                if dynamicTypeSize.isAccessibilitySize {
                    CommitAction(
                        title: presentation.confirmLabel,
                        role: presentation.isDestructive ? .destructive : .primary,
                        isEnabled: confirmEnabled,
                        isBusy: working && pendingSubmit == .approve,
                        expands: true
                    ) {
                        submit(approval: approval, approve: true)
                    }
                    CommitAction(
                        title: presentation.declineLabel,
                        role: .secondary,
                        isEnabled: denyEnabled,
                        isBusy: working && pendingSubmit == .deny,
                        expands: true
                    ) {
                        submit(approval: approval, approve: false)
                    }
                } else {
                    HStack(spacing: Spacing.xs) {
                        CommitAction(
                            title: presentation.declineLabel,
                            role: .secondary,
                            isEnabled: denyEnabled,
                            isBusy: working && pendingSubmit == .deny,
                            expands: true
                        ) {
                            submit(approval: approval, approve: false)
                        }
                        CommitAction(
                            title: presentation.confirmLabel,
                            role: presentation.isDestructive ? .destructive : .primary,
                            isEnabled: confirmEnabled,
                            isBusy: working && pendingSubmit == .approve,
                            expands: true
                        ) {
                            submit(approval: approval, approve: true)
                        }
                    }
                }
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, Spacing.sm)
            .padding(.bottom, Spacing.md)
        }
    }

    private func submit(approval: Approval, approve: Bool) {
        guard pendingSubmit == nil else {
            return
        }
        pendingSubmit = approve ? .approve : .deny
        Task {
            let result = await workspace.decisions.submit(approval, approve: approve)
            await MainActor.run {
                pendingSubmit = nil
                switch result {
                case .accepted, .alreadyAnswered:
                    workspace.requestSheetClose()
                case .expired, .missing, .unsupported, .ignored, .failed:
                    break
                }
            }
        }
    }

    private func outcomeText(for approval: Approval) -> String? {
        if let activityText = workspace.activity.outcomeText(for: approval) {
            return activityText
        }
        return workspace.decisions.outcomeText(for: approval)
    }

    @MainActor
    private func watchExpiry() async {
        guard let current = approval, current.status == .pending else {
            return
        }
        if workspace.decisions.isExpired(current) {
            _ = await workspace.decisions.checkExpiry(for: current)
            return
        }
        let interval = current.expiresAt.timeIntervalSince(Date())
        if interval > 0 {
            let bounded = min(max(interval, 0.1), 1.0)
            do {
                try await Task.sleep(nanoseconds: UInt64(bounded * 1_000_000_000))
            } catch {
                return
            }
        }
        if Task.isCancelled {
            return
        }
        if let updated = approval, updated.status == .pending,
           workspace.decisions.isExpired(updated) {
            _ = await workspace.decisions.checkExpiry(for: updated)
        } else if let updated = approval, updated.status == .pending {
            await watchExpiry()
        }
    }
}
