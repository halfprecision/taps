import Foundation
import TapsCore
import SwiftUI

struct UserBubble: View {
    let text: String
    let maxWidth: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            Text(text)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.userBubbleText.color)
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    Palette.userBubble.color,
                    in: RoundedRectangle(cornerRadius: Metrics.userBubbleRadius, style: .continuous)
                )
                .frame(maxWidth: maxWidth, alignment: .trailing)
        }
        .frame(maxWidth: .infinity)
    }
}

struct MessageRow: View {
    let message: Message
    let model: ChatModel
    let maxBubbleWidth: CGFloat
    let messages: [Message]

    var body: some View {
        Group {
            if message.role == .user {
                userRow
            } else {
                assistantRow
            }
        }
        .onChange(of: message.status) { oldStatus, newStatus in
            if oldStatus == .streaming && newStatus == .complete {
                AccessibilityNotification.Announcement("Taps answered").post()
            }
        }
    }

    private var userRow: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                UserBubble(text: message.text, maxWidth: maxBubbleWidth)
            }
            ForEach(Array(attachmentBlocks.enumerated()), id: \.offset) { _, block in
                attachmentLine(block)
            }
            if message.turn?.status == .failed && failedAssistantForTurn == nil {
                failureBlock(
                    errorText: message.turn?.error?.message,
                    retryUser: message
                )
            } else if message.turn?.status == .aborted && !hasAssistantForTurn {
                stoppedLine
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var attachmentBlocks: [MessageBlock] {
        message.blocks.filter { block in
            switch block {
            case .image, .file:
                return true
            default:
                return false
            }
        }
    }

    @ViewBuilder
    private func attachmentLine(_ block: MessageBlock) -> some View {
        switch block {
        case .image(let reference):
            MessageAttachmentLine(reference: reference, symbolName: "photo")
        case .file(let reference):
            MessageAttachmentLine(reference: reference, symbolName: "doc")
        default:
            EmptyView()
        }
    }

    private var assistantRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(message.blocks.indices, id: \.self) { index in
                blockView(message.blocks[index])
            }
            if message.status == .failed {
                failureBlock(
                    errorText: message.turn?.error?.message
                        ?? userMessageForTurn?.turn?.error?.message,
                    retryUser: failedUserMessageForTurn
                )
            } else if message.status == .aborted {
                stoppedLine
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: MessageBlock) -> some View {
        switch block {
        case .text(let text):
            if !text.isEmpty {
                AnswerView(text: text)
            }
        case .status(let state, let text):
            MessageStatusLine(state: state, text: text)
        case .approval(_, let title, let state):
            MessageApprovalLine(title: title, state: state)
        case .image(let reference):
            MessageAttachmentLine(reference: reference, symbolName: "photo")
        case .file(let reference):
            MessageAttachmentLine(reference: reference, symbolName: "doc")
        case .toolCall(_, _, _), .toolResult(_, _, _, _):
            EmptyView()
        case .unknown(_):
            Text("This part needs a newer version of Taps.")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
        }
    }

    private var failedAssistantForTurn: Message? {
        messages.first { candidate in
            candidate.role == .assistant
                && candidate.turnId == message.turnId
                && candidate.status == .failed
        }
    }

    private var hasAssistantForTurn: Bool {
        messages.contains { candidate in
            candidate.role == .assistant && candidate.turnId == message.turnId
        }
    }

    private var userMessageForTurn: Message? {
        messages.last { candidate in
            candidate.role == .user && candidate.turnId == message.turnId
        }
    }

    private var failedUserMessageForTurn: Message? {
        guard let user = userMessageForTurn else {
            return nil
        }
        if user.status == .failed || user.turn?.status == .failed {
            return user
        }
        return nil
    }

    private var isLastTurn: Bool {
        messages.last?.turnId == message.turnId
    }

    private var stoppedLine: some View {
        Text("Stopped")
            .font(TypeToken.secondary.font)
            .foregroundStyle(Palette.textSecondary.color)
    }

    @ViewBuilder
    private func failureBlock(errorText: String?, retryUser: Message?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Taps couldn't finish this answer.")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            if let errorText, !errorText.isEmpty {
                Text(errorText)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textHint.color)
            }
            if let retryUser, isLastTurn, model.activity == .idle {
                Button {
                    model.sendAgain(retryUser)
                } label: {
                    Text("Try again")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.action.color)
                        .frame(minHeight: Metrics.roundButton)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MessageStatusLine: View {
    let state: MessageBlock.StatusState
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            if state == .working {
                ProgressView()
                    .controlSize(.small)
                    .tint(Palette.textSecondary.color)
            } else {
                Image(systemName: symbolName)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(Palette.textSecondary.color)
            }
            Text(text)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
        }
    }

    private var symbolName: String {
        switch state {
        case .info:
            return "info.circle"
        case .working:
            return "hourglass"
        case .done:
            return "checkmark.circle"
        case .error:
            return "exclamationmark.triangle"
        }
    }
}

private struct MessageAttachmentLine: View {
    let reference: AttachmentReference
    let symbolName: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbolName)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Palette.textSecondary.color)
            Text(reference.filename)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(Int64(reference.sizeBytes).formatted(.byteCount(style: .file)))
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textHint.color)
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}

private struct MessageApprovalLine: View {
    let title: String
    let state: MessageBlock.ApprovalState

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbolName)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Palette.textSecondary.color)
            Text(title)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textPrimary.color)
            Text(stateText)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
        }
    }

    private var symbolName: String {
        switch state {
        case .pending:
            return "hand.raised"
        case .approved:
            return "checkmark.circle"
        case .denied:
            return "xmark.circle"
        }
    }

    private var stateText: String {
        switch state {
        case .pending:
            return "Waiting for you"
        case .approved:
            return "Approved"
        case .denied:
            return "Declined"
        }
    }
}
