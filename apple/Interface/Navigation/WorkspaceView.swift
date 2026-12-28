import SwiftUI
import TapsCore

struct WorkspaceView: View {
    let workspace: Workspace
    let chrome: WorkspaceChrome

    @Environment(\.style) private var style

    private var isMac: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = WorkspaceLayout.resolve(
                windowWidth: proxy.size.width,
                isMac: isMac
            )
            let holdsWidePlace = layout.kind == .compact
                && chrome.wideDestination != nil
                && workspace.dirtyForms.hasDirtyForm(scope: .main)
            Group {
                if layout.kind == .wide || holdsWidePlace {
                    WideShell(workspace: workspace, chrome: chrome)
                } else {
                    CompactShell(workspace: workspace, chrome: chrome)
                }
            }
            .onAppear {
                workspace.chrome = chrome
                updateLayout(
                    width: proxy.size.width,
                    height: proxy.size.height,
                    bottomInset: proxy.safeAreaInsets.bottom
                )
                updateScreenMetrics(proxy: proxy)
            }
            .onChange(of: chrome.softwareKeyboardVisible) { _, _ in
                updateScreenMetrics(proxy: proxy)
            }
            .onChange(of: proxy.safeAreaInsets.top, initial: true) { _, inset in
                chrome.topSafeInset = inset
            }
            .onChange(of: proxy.size.width) { _, newWidth in
                updateLayout(
                    width: newWidth,
                    height: proxy.size.height,
                    bottomInset: proxy.safeAreaInsets.bottom
                )
                updateScreenMetrics(proxy: proxy)
            }
            .onChange(of: proxy.size.height) { _, newHeight in
                chrome.windowHeight = newHeight
                if !chrome.softwareKeyboardVisible {
                    chrome.bottomSafeInset = proxy.safeAreaInsets.bottom
                }
                updateScreenMetrics(proxy: proxy)
            }
        }
        .background(style.canvas.color.ignoresSafeArea())
        .background { PresentationHost(workspace: workspace, chrome: chrome) }
        .background {
            WorkspaceAnnouncementHost(workspace: workspace)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .leaveGuardAlert(
            workspace: workspace,
            scope: .main,
            isActive: !workspace.router.hasSheet
        )
        .onChange(of: workspace.dirtyForms.revision) { _, _ in
            convertWideDestinationIfNeeded()
        }
    }

    private func updateScreenMetrics(proxy: GeometryProxy) {
        let widthLayout = WorkspaceLayout.resolve(
            windowWidth: proxy.size.width,
            isMac: isMac
        )
        let next = WorkspaceScreenMetrics(
            usesCompactShell: widthLayout.kind == .compact,
            topInset: proxy.safeAreaInsets.top,
            bottomInset: proxy.safeAreaInsets.bottom,
            keyboardVisible: chrome.softwareKeyboardVisible
        )
        if workspace.screenMetrics != next {
            workspace.screenMetrics = next
        }
    }

    private func updateLayout(
        width: CGFloat,
        height: CGFloat,
        bottomInset: CGFloat
    ) {
        chrome.windowHeight = height
        chrome.bottomSafeInset = bottomInset
        let wasWide = workspace.router.layout.kind == .wide
        let layout = workspace.router.resize(toWidth: width, isMac: isMac)
        if layout.kind == .compact, wasWide, let destination = chrome.wideDestination {
            workspace.leave(.main) {
                chrome.wideDestination = nil
                workspace.router.open(destination)
            }
        }
    }

    private func convertWideDestinationIfNeeded() {
        guard workspace.screenMetrics.usesCompactShell,
              !workspace.dirtyForms.hasDirtyForm(scope: .main),
              let destination = chrome.wideDestination else {
            return
        }
        chrome.wideDestination = nil
        workspace.router.open(destination)
    }
}


private struct WorkspaceAnnouncementHost: View {
    let workspace: Workspace

    var body: some View {
        ZStack {
            ActivityAnnouncementRelay(workspace: workspace)
            ChatAnnouncementProbe(
                workspace: workspace,
                model: workspace.session.mainChat
            )
            if let draft = workspace.session.draftChat {
                ChatAnnouncementProbe(
                    workspace: workspace,
                    model: draft
                )
                .id(ObjectIdentifier(draft))
            }
            ForEach(workspace.session.sideChats) { chat in
                if let model = workspace.session.chatModel(forChatId: chat.id) {
                    ChatAnnouncementProbe(
                        workspace: workspace,
                        model: model
                    )
                    .id(ObjectIdentifier(model))
                }
            }
        }
        .frame(width: 0, height: 0)
    }
}

private struct ActivityAnnouncementRelay: View {
    let workspace: Workspace
    @State private var announcedCount = 0

    var body: some View {
        let _ = workspace.activity.announcements
        Color.clear
            .onAppear {
                announcedCount = workspace.activity.announcements.count
            }
            .onChange(of: workspace.activity.announcements) { _, items in
                if items.isEmpty {
                    announcedCount = 0
                    return
                }
                guard items.count > announcedCount else {
                    return
                }
                for item in items.dropFirst(announcedCount) {
                    if !workspace.isRetired {
                        PlatformAnnouncement.post(item.text)
                    }
                }
                announcedCount = items.count
            }
    }
}

private struct ChatAnnouncementProbe: View {
    let workspace: Workspace
    let model: ChatModel
    @State private var streamingMessageID: String?

    var body: some View {
        let _ = model.revision
        Color.clear
            .onAppear {
                streamingMessageID = currentStreamingMessage()?.id
            }
            .onChange(of: model.revision) { _, _ in
                updateAnnouncements()
            }
    }

    private func currentStreamingMessage() -> Message? {
        model.transcript.messages.last { message in
            message.role == .assistant && message.status == .streaming
        }
    }

    private func updateAnnouncements() {
        if let streaming = currentStreamingMessage() {
            if streamingMessageID != streaming.id {
                streamingMessageID = streaming.id
                if !workspace.isRetired {
                    _ = workspace.activity.announceTurnStarted(turnId: streaming.turnId)
                }
            }
            return
        }
        guard let id = streamingMessageID else {
            return
        }
        streamingMessageID = nil
        guard !workspace.isRetired,
              let message = model.transcript.messages.first(where: { $0.id == id }),
              message.status == .complete else {
            return
        }
        _ = workspace.activity.announceAnswerReady(messageId: message.id)
    }
}
