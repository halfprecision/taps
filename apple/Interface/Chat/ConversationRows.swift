import CoreGraphics
import Foundation
import SwiftUI
import TapsCore
#if os(iOS)
import UIKit
#endif
#if os(macOS)
import AppKit
#endif

enum ChatClipboard {
    @MainActor
    static func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        _ = NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

struct WorkStatusGlyph: View {
    let sign: ActivitySign
    let tone: ActivityTone
    var size: CGFloat = GeometryTokens.rowIconSize

    @Environment(\.style) private var style

    private var tint: StyleChannels {
        switch tone {
        case .waiting:
            return style.waiting
        case .quiet:
            return style.quiet
        case .danger:
            return style.danger
        }
    }

    var body: some View {
        Group {
            if sign == .ring {
                WorkRing()
                    .frame(
                        width: 24,
                        height: 24
                    )
            } else {
                Icon(
                    symbol: IconSymbol.status(sign),
                    size: size,
                    weight: .regular
                )
                .foregroundStyle(tint.color)
            }
        }
        .accessibilityHidden(true)
    }
}

struct ConversationMessageRow: View, Equatable {
    let message: Message
    let model: ChatModel
    let workspace: Workspace
    let bubbleWidth: CGFloat
    let isHighlighted: Bool
    let outcomes: [String: String]
    let canRetry: Bool

    @Environment(\.style) private var style

    nonisolated static func == (lhs: ConversationMessageRow, rhs: ConversationMessageRow) -> Bool {
        lhs.message == rhs.message
            && lhs.bubbleWidth == rhs.bubbleWidth
            && lhs.isHighlighted == rhs.isHighlighted
            && lhs.outcomes == rhs.outcomes
            && lhs.canRetry == rhs.canRetry
    }

    var body: some View {
        Group {
            if message.role == .user {
                userRow
            } else {
                assistantRow
            }
        }
        .frame(maxWidth: .infinity, alignment: message.role == .user ? .trailing : .leading)
        .padding(.horizontal, GeometryTokens.textEdge)
        .padding(.vertical, Spacing.xxs)
        .background {
            if isHighlighted {
                TokenShape(
                    spec: ContinuousShapeSpec(
                        radii: .all(Radius.row)
                    )
                )
                .fill(style.selected.color)
                .padding(.horizontal, Spacing.xs)
            }
        }
        .contextMenu {
            if !message.text.isEmpty {
                Button("Copy") {
                    ChatClipboard.copy(message.text)
                }
                Button("Share") {
                    share()
                }
            }
        }
        .accessibilityAction(named: Text("Copy")) {
            ChatClipboard.copy(message.text)
        }
        .accessibilityAction(named: Text("Share")) {
            share()
        }
    }

    private func share() {
        guard !message.text.isEmpty else {
            return
        }
        workspace.router.presentSheet(
            .localPreview(
                .sharedText(
                    title: message.role == .user ? "Your message" : "Taps answer",
                    text: message.text
                )
            )
        )
    }

    private var userRow: some View {
        VStack(alignment: .trailing, spacing: Spacing.xs) {
            if !message.text.isEmpty {
                Text(verbatim: message.text)
                    .font(TypeStyle.body)
                    .foregroundStyle(style.ink.color)
                    .multilineTextAlignment(.leading)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Spacing.md)
                    .padding(.vertical, Spacing.sm)
                    .background(
                        style.field.color,
                        in: TokenShape(spec: .card())
                    )
                    .overlay {
                        if style.increasedContrast {
                            TokenShape(spec: .card())
                                .stroke(style.line.color, lineWidth: style.hairlineWidth)
                        }
                    }
                    .frame(maxWidth: bubbleWidth, alignment: .trailing)
            }
            attachmentsView
            if message.status == .aborted && !hasAssistantMessage {
                stoppedLine
            }
            if isFailedUserTurn && canRetry {
                TextAction(title: "Try again") {
                    model.sendAgain(message)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var assistantRow: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            ForEach(Array(message.blocks.enumerated()), id: \.offset) { _, block in
                if isAttachmentBlock(block) {
                    EmptyView()
                } else {
                    blockView(block)
                }
            }
            attachmentsView
            if message.status == .aborted {
                stoppedLine
            }
            if isFailedAssistant {
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text("Taps couldn't finish this answer.")
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                    if let reason = failureText {
                        Text(reason)
                            .font(TypeStyle.second)
                            .foregroundStyle(style.danger.color)
                            .accessibilityLabel("Error: \(reason)")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var hasAssistantMessage: Bool {
        message.role == .user && message.turn?.status == .aborted
    }

    private var isFailedUserTurn: Bool {
        message.status == .failed || message.turn?.status == .failed
    }

    private var isFailedAssistant: Bool {
        message.role == .assistant
            && (message.status == .failed || message.turn?.status == .failed)
    }

    private var failureText: String? {
        if let messageText = message.turn?.error?.message,
           !messageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return messageText
        }
        return nil
    }

    private var stoppedLine: some View {
        Text("Stopped")
            .font(TypeStyle.meta)
            .foregroundStyle(style.quiet.color)
    }

    @ViewBuilder
    private func blockView(_ block: MessageBlock) -> some View {
        switch block {
        case .text(let text):
            if !text.isEmpty {
                ReadingText(text: text)
            }
        case .status(let state, let text):
            if !text.isEmpty {
                statusLine(for: state, text: text)
            }
        case .toolCall(_, let name, _):
            let readable = name.replacingOccurrences(of: "_", with: " ")
            if message.status == .streaming {
                statusLine(for: .working, text: "Using \(readable)")
            }
        case .toolResult(_, _, let ok, let output):
            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = trimmed.isEmpty ? (ok ? "Step done" : "Step failed") : trimmed
            statusLine(for: ok ? .done : .error, text: text)
        case .approval(let approvalId, let title, let state, _, let outcome, let choice):
            approvalBlock(
                approvalId: approvalId,
                title: title,
                state: state,
                outcome: outcome,
                choice: choice
            )
        case .image, .file:
            EmptyView()
        case .unknown:
            Text("This part needs a newer version of Taps.")
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
        }
    }

    private func statusLine(
        for state: MessageBlock.StatusState,
        text: String
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
            Group {
                if state == .working && message.status == .streaming {
                    WorkRing()
                } else {
                    Icon(
                        symbol: statusSymbol(for: state),
                        size: GeometryTokens.arrowIcon,
                        scalesWithText: false
                    )
                    .foregroundStyle(state == .error ? style.danger.color : style.quiet.color)
                }
            }
            .frame(width: 20, height: 20, alignment: .center)
            .accessibilityHidden(true)
            Text(text)
                .font(TypeStyle.second)
                .foregroundStyle(state == .error ? style.danger.color : style.quiet.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(state == .error ? "Error: \(text)" : text)
        }
    }

    private func statusSymbol(for state: MessageBlock.StatusState) -> IconSymbol {
        switch state {
        case .info:
            return .queued
        case .working:
            return .queued
        case .done:
            return .done
        case .error:
            return .failed
        }
    }

    @ViewBuilder
    private func approvalBlock(
        approvalId: String,
        title: String,
        state: MessageBlock.ApprovalState,
        outcome: String?,
        choice: String?
    ) -> some View {
        let resolved = outcomes[approvalId]
            ?? fallbackOutcomeText(state: state, outcome: outcome, choice: choice)
        if let resolved {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(title)
                    .font(TypeStyle.title)
                    .foregroundStyle(style.ink.color)
                Text(resolved)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, Spacing.xxs)
            .accessibilityElement(children: .combine)
        }
    }

    private func fallbackOutcomeText(
        state: MessageBlock.ApprovalState,
        outcome: String?,
        choice: String?
    ) -> String? {
        switch state {
        case .pending:
            return nil
        case .approved:
            switch outcome {
            case "ready":
                return "Approved. Not done yet."
            case "running":
                return "Approved. Running."
            case "succeeded":
                return "Done"
            case "failed":
                return "Approved, but it failed"
            case "skipped":
                return "Approved, but not done"
            case "unknown":
                return "May not have worked. Check before you try again."
            case "choice":
                return "You chose “\(choice ?? "an option")”"
            default:
                return "Approved. Not done yet."
            }
        case .denied:
            if outcome == "expired" {
                return "No answer in 24 hours. Nothing was done."
            }
            if outcome == "canceled" {
                return "No longer needed"
            }
            return "You said no"
        }
    }

    private func isAttachmentBlock(_ block: MessageBlock) -> Bool {
        switch block {
        case .image, .file:
            return true
        default:
            return false
        }
    }

    private var imageReferences: [AttachmentReference] {
        message.blocks.compactMap { block in
            if case .image(let reference) = block {
                return reference
            }
            return nil
        }
    }

    private var fileReferences: [AttachmentReference] {
        message.blocks.compactMap { block in
            if case .file(let reference) = block {
                return reference
            }
            return nil
        }
    }

    @ViewBuilder
    private var attachmentsView: some View {
        let images = imageReferences
        let files = fileReferences
        if !images.isEmpty || !files.isEmpty {
            VStack(
                alignment: message.role == .user ? .trailing : .leading,
                spacing: Spacing.xs
            ) {
                if images.count == 1, let reference = images.first {
                    imageAttachment(reference)
                } else if images.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: GeometryTokens.pictureGap) {
                            ForEach(Array(images.enumerated()), id: \.offset) { _, reference in
                                imageTile(reference)
                            }
                        }
                    }
                    .frame(maxWidth: bubbleWidth, alignment: message.role == .user ? .trailing : .leading)
                }
                ForEach(Array(files.enumerated()), id: \.offset) { _, reference in
                    fileAttachment(reference)
                }
            }
        }
    }

    private func imageTile(_ reference: AttachmentReference) -> some View {
        let samples = workspace.localSamples()
        let sample = samples.first(where: {
            $0.draft.filename == reference.filename || $0.title == reference.filename
        })
        return Button {
            openAttachment(reference)
        } label: {
            Group {
                if let sample {
                    LocalImageThumbnail(
                        data: sample.draft.data,
                        side: GeometryTokens.pictureTile,
                        cornerRadius: Radius.row
                    )
                } else {
                    ZStack {
                        style.field.color
                        Icon(
                            symbol: .photos,
                            size: GeometryTokens.rowIconSize,
                            scalesWithText: false
                        )
                        .foregroundStyle(style.quiet.color)
                    }
                    .frame(
                        width: GeometryTokens.pictureTile,
                        height: GeometryTokens.pictureTile
                    )
                    .clipShape(
                        TokenShape(spec: ContinuousShapeSpec(radius: Radius.row))
                    )
                }
            }
        }
        .buttonStyle(PlainFocusButtonStyle(shape: .row))
        .accessibilityLabel("Open \(reference.filename)")
    }

    private func imageAttachment(_ reference: AttachmentReference) -> some View {
        let samples = workspace.localSamples()
        if let sample = samples.first(where: {
            $0.draft.filename == reference.filename || $0.title == reference.filename
        }) {
            return AnyView(
                Button {
                    openAttachment(reference)
                } label: {
                    ImagePreviewAttachment(
                        data: sample.draft.data,
                        maxWidth: min(max(120, bubbleWidth), 320)
                    )
                }
                .buttonStyle(PlainFocusButtonStyle(shape: .row))
                .accessibilityLabel("Open \(reference.filename)")
            )
        }
        return AnyView(
            Button {
                openAttachment(reference)
            } label: {
                fileAttachmentLabel(reference)
            }
            .buttonStyle(PlainFocusButtonStyle(shape: .row))
            .accessibilityLabel("Open \(reference.filename)")
        )
    }

    private func fileAttachment(_ reference: AttachmentReference) -> some View {
        Button {
            openAttachment(reference)
        } label: {
            fileAttachmentLabel(reference)
        }
        .buttonStyle(PlainFocusButtonStyle(shape: .row))
        .accessibilityLabel("Open \(reference.filename)")
    }

    private func fileAttachmentLabel(_ reference: AttachmentReference) -> some View {
        HStack(spacing: Spacing.sm) {
            Icon(
                symbol: .file,
                size: GeometryTokens.rowIconSize,
                scalesWithText: false
            )
            .foregroundStyle(style.quiet.color)
            VStack(alignment: .leading, spacing: GeometryTokens.titleToSecond) {
                Text(reference.filename)
                    .font(TypeStyle.body)
                    .foregroundStyle(style.ink.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if reference.sizeBytes > 0 {
                    Text(Self.sizeText(reference.sizeBytes))
                        .font(TypeStyle.meta)
                        .foregroundStyle(style.quiet.color)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, Spacing.sm)
        .frame(minHeight: GeometryTokens.rowOneLine)
        .background(style.field.color, in: TokenShape(spec: .card()))
        .overlay {
            if style.increasedContrast {
                TokenShape(spec: .card())
                    .stroke(style.line.color, lineWidth: style.hairlineWidth)
            }
        }
    }

    private func openAttachment(_ reference: AttachmentReference) {
        workspace.router.presentSheet(
            .localPreview(.sampleAttachment(name: reference.filename))
        )
    }

    private static func sizeText(_ bytes: Int) -> String {
        if bytes < 1024 {
            return "\(bytes) B"
        }
        let value = Double(bytes) / 1024.0
        if value < 1024 {
            return "\(Int(value.rounded())) KB"
        }
        let megabytes = value / 1024.0
        return String(format: "%.1f MB", megabytes)
    }
}

struct ImagePreviewAttachment: View {
    let data: Data
    let maxWidth: CGFloat

    @Environment(\.style) private var style

    var body: some View {
        if let image = AttachmentThumbnail.make(data: data, maxPixel: 900) {
            let ratio = image.height > 0
                ? CGFloat(image.width) / CGFloat(image.height)
                : 1
            Image(decorative: image, scale: 1)
                .resizable()
                .aspectRatio(ratio, contentMode: .fit)
                .frame(
                    maxWidth: maxWidth,
                    maxHeight: GeometryTokens.pictureSingleMaxHeight,
                    alignment: .leading
                )
                .clipShape(TokenShape(spec: ContinuousShapeSpec(radius: Radius.row)))
                .overlay {
                    if style.increasedContrast {
                        TokenShape(spec: ContinuousShapeSpec(radius: Radius.row))
                            .stroke(style.line.color, lineWidth: style.hairlineWidth)
                    }
                }
        } else {
            HStack(spacing: Spacing.xs) {
                Icon(symbol: .photos, size: GeometryTokens.rowIconSize)
                    .foregroundStyle(style.quiet.color)
                Text("Picture")
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
            }
            .padding(Spacing.sm)
            .background(style.field.color, in: TokenShape(spec: .card()))
        }
    }
}

struct ConversationTaskRow: View, Equatable {
    let task: TaskListItem
    let presentation: WorkPresentation
    let workspace: Workspace

    @Environment(\.style) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func == (lhs: ConversationTaskRow, rhs: ConversationTaskRow) -> Bool {
        lhs.task == rhs.task && lhs.presentation == rhs.presentation
    }

    var body: some View {
        Button {
            workspace.router.push(.task(id: task.id), in: .chat)
        } label: {
            HStack(alignment: .top, spacing: GeometryTokens.iconToText) {
                WorkStatusGlyph(sign: presentation.sign, tone: presentation.tone)
                    .frame(width: 24, height: 24, alignment: .center)
                VStack(alignment: .leading, spacing: GeometryTokens.titleToSecond) {
                    Text(task.title)
                        .font(TypeStyle.title)
                        .foregroundStyle(style.ink.color)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(presentation.text)
                        .font(TypeStyle.second)
                        .foregroundStyle(toneColor.color)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let result = resultText {
                        Text(result)
                            .font(TypeStyle.second)
                            .foregroundStyle(style.quiet.color)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(style.field.color, in: TokenShape(spec: .card()))
            .overlay {
                if style.increasedContrast {
                    TokenShape(spec: .card())
                        .stroke(style.line.color, lineWidth: style.hairlineWidth)
                }
            }
            .contentShape(TokenShape(spec: .card()))
        }
        .buttonStyle(PressButtonStyle(style: style, reduceMotion: reduceMotion, scale: 0.985, ringShape: .card))
        .padding(.horizontal, GeometryTokens.containerEdge)
        .padding(.vertical, Spacing.xxs)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.isButton)
    }

    private var toneColor: StyleChannels {
        switch presentation.tone {
        case .waiting:
            return style.waiting
        case .quiet:
            return style.quiet
        case .danger:
            return style.danger
        }
    }

    private var resultText: String? {
        guard presentation.status.isFinished else {
            return nil
        }
        let trimmed = task.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private var accessibilityText: String {
        if let resultText {
            return "\(task.title), \(presentation.text), \(resultText)"
        }
        return "\(task.title), \(presentation.text)"
    }
}
