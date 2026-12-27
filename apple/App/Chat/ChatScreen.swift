import TapsCore
import SwiftUI

struct ChatScreen: View {
    let model: ChatModel
    let maxColumnWidth: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isAtBottom = true
    @State private var pendingAnchor: String?

    init(model: ChatModel, maxColumnWidth: CGFloat = .infinity) {
        self.model = model
        self.maxColumnWidth = maxColumnWidth
    }

    var body: some View {
        GeometryReader { geometry in
            let columnWidth = min(geometry.size.width, maxColumnWidth)
            let contentWidth = max(0, columnWidth - 2 * Metrics.textMargin)
            let bubbleWidth = max(120, contentWidth * 0.8)
            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            LazyVStack(alignment: .leading, spacing: 16) {
                                earlierButton
                                conversation(bubbleWidth: bubbleWidth)
                            }
                            .padding(.horizontal, Metrics.textMargin)
                            .padding(.top, 8)
                            .padding(.bottom, 12)
                            .frame(maxWidth: columnWidth, alignment: .leading)
                            .frame(maxWidth: .infinity)
                            Color.clear
                                .frame(height: 1)
                                .id("chatEnd")
                        }
                    }
                    .dismissesKeyboard()
                    .defaultScrollAnchor(.bottom)
                    .onScrollGeometryChange(for: Bool.self) { scrollGeometry in
                        scrollGeometry.contentSize.height + scrollGeometry.contentInsets.bottom - scrollGeometry.visibleRect.maxY <= 120
                    } action: { _, value in
                        isAtBottom = value
                    }
                    .onChange(of: model.revision) { _, _ in
                        guard pendingAnchor == nil else {
                            return
                        }
                        if isAtBottom || model.pendingText != nil {
                            proxy.scrollTo("chatEnd", anchor: .bottom)
                        }
                    }
                    .onChange(of: model.pendingText) { _, newValue in
                        if newValue != nil {
                            proxy.scrollTo("chatEnd", anchor: .bottom)
                        }
                    }
                    .onChange(of: model.isLoadingOlder) { _, isLoading in
                        if !isLoading, let anchor = pendingAnchor {
                            pendingAnchor = nil
                            proxy.scrollTo(anchor, anchor: .top)
                        }
                    }
                    .onChange(of: model.chat?.id) { _, _ in
                        isAtBottom = true
                        pendingAnchor = nil
                    }
                    if showsEmptyPrompt {
                        Text("What's on your mind?")
                            .font(TypeToken.sectionTitle.font)
                            .foregroundStyle(Palette.textHint.color)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, Metrics.textMargin)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                            .allowsHitTesting(false)
                            .accessibilityAddTraits(.isHeader)
                    }
                    if !isAtBottom && !model.transcript.messages.isEmpty {
                        RoundButton(
                            systemName: "arrow.down",
                            label: "Go to the newest message"
                        ) {
                            withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
                                proxy.scrollTo("chatEnd", anchor: .bottom)
                            }
                        }
                        .padding(.trailing, Metrics.controlMargin)
                        .padding(.bottom, 12)
                    }
                }
            }
        }
        .task(id: model.chat?.id) {
            await model.load()
        }
        .safeAreaInset(edge: .bottom, spacing: 8) {
            if model.notice != nil || !model.waitingAttachments.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if let notice = model.notice {
                        NoticeBanner(notice: notice)
                    }
                    if !model.waitingAttachments.isEmpty {
                        WaitingAttachmentsBanner(
                            attachments: model.waitingAttachments,
                            remove: {
                                model.removeWaitingAttachments()
                            }
                        )
                    }
                }
                .padding(.horizontal, Metrics.textMargin)
                .padding(.bottom, 4)
            }
        }
    }

    @ViewBuilder
    private var earlierButton: some View {
        if model.transcript.nextBefore != nil || model.isLoadingOlder {
            Button {
                pendingAnchor = model.transcript.messages.first?.id
                Task {
                    await model.loadOlder()
                }
            } label: {
                HStack(spacing: 8) {
                    if model.isLoadingOlder {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Palette.textSecondary.color)
                    } else {
                        Text("Show earlier messages")
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                    }
                }
                .frame(minHeight: Metrics.roundButton)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.isLoadingOlder)
            .accessibilityLabel("Show earlier messages")
        }
    }

    @ViewBuilder
    private func conversation(bubbleWidth: CGFloat) -> some View {
        switch model.loadState {
        case .notLoaded, .loading:
            HStack {
                Spacer(minLength: 0)
                ProgressView()
                    .tint(Palette.textPrimary.color)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 40)
        case .failed(let problem):
            LoadFailedView(problem: problem) {
                Task {
                    await model.load()
                }
            }
        case .loaded:
            loadedConversation(bubbleWidth: bubbleWidth)
        }
    }

    @ViewBuilder
    private func loadedConversation(bubbleWidth: CGFloat) -> some View {
        let messages = model.transcript.messages
        ForEach(messages) { message in
            MessageRow(
                message: message,
                model: model,
                maxBubbleWidth: bubbleWidth,
                messages: messages
            )
        }
        if let pending = model.pendingText,
           !pending.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            UserBubble(text: pending, maxWidth: bubbleWidth)
        }
        if showsThinking {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(Palette.textSecondary.color)
                Text("Thinking")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
        }
    }

    private var showsEmptyPrompt: Bool {
        model.loadState == .loaded
            && model.transcript.messages.isEmpty
            && model.pendingText == nil
            && model.activity == .idle
    }

    private var showsThinking: Bool {
        guard model.activity == .sending || model.activity == .answering else {
            return false
        }
        if model.pendingText != nil {
            return true
        }
        guard let turnId = model.transcript.messages.last?.turnId else {
            return false
        }
        return !model.transcript.messages.contains { message in
            message.role == .assistant && message.turnId == turnId && !message.text.isEmpty
        }
    }
}

private struct LoadFailedView: View {
    let problem: ConnectionProblem
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Text(problem.title)
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(problem.advice)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
                .multilineTextAlignment(.center)
            Button(action: retry) {
                Text("Try again")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.action.color)
                    .frame(minHeight: Metrics.roundButton)
                    .padding(.horizontal, 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: 320)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity)
    }
}

private struct NoticeBanner: View {
    let notice: ChatModel.Notice

    var body: some View {
        Group {
            switch notice {
            case .notSent(let problem):
                VStack(alignment: .leading, spacing: 2) {
                    Text(problem.title)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textPrimary.color)
                    Text("Your message is back in the field.")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                }
            case .lostConnection:
                Text("The connection was lost. This is what the server saved.")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            case .stillAnswering:
                Text("Taps is still answering here. Try again in a moment.")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            case .attachment(let problem):
                Text(problem.text)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textPrimary.color)
            case .attachmentNotSent(let problem):
                VStack(alignment: .leading, spacing: 2) {
                    Text(problem.text)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textPrimary.color)
                    Text("Your message and attachments are still here.")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                }
            }
        }
        .bannerSurface()
        .accessibilityElement(children: .combine)
    }
}

private struct WaitingAttachmentsBanner: View {
    let attachments: [StagedAttachment]
    let remove: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(text)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: remove) {
                Text("Remove")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.action.color)
                    .frame(minHeight: Metrics.roundButton)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove attachments")
        }
        .bannerSurface()
    }

    private var text: String {
        if attachments.count == 1, let filename = attachments.first?.draft.filename {
            return "\(filename) goes with your next message."
        }
        return "\(attachments.count) attachments go with your next message."
    }
}

private struct BannerSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                Palette.surface.color,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
    }
}

private extension View {
    func bannerSurface() -> some View {
        modifier(BannerSurface())
    }
}
