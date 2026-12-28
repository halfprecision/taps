import TapsCore
import SwiftUI
#if os(iOS)
import Combine
import UIKit
import UniformTypeIdentifiers
#endif

struct PhoneShell: View {
    let app: AppModel
    let session: SessionModel
    let device: Device

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isKeyboardVisible = false
    @State private var connectorSearch = ""
    @State private var isAttachOpen = false
    @State private var sidebarDrag: CGFloat = 0
    @State private var plusFrame: CGRect = .zero
    @State private var tabBarFrame: CGRect?
    @State private var attachTarget: ChatModel?
    @State private var isFileImporterPresented = false

    var body: some View {
        #if os(iOS)
        phoneContent
            .approvalSheet(session: session)
            .fileImporter(
                isPresented: $isFileImporterPresented,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                handleFiles(result)
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: UIResponder.keyboardWillShowNotification
                )
            ) { _ in
                withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
                    isKeyboardVisible = true
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: UIResponder.keyboardWillHideNotification
                )
            ) { _ in
                withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
                    isKeyboardVisible = false
                }
            }
            .task {
                await session.refresh()
            }
        #else
        phoneContent
            .approvalSheet(session: session)
            .task {
                await session.refresh()
            }
        #endif
    }

    private var phoneContent: some View {
        GeometryReader { geometry in
            let panelWidth = geometry.size.width
            let navigation = app.navigation
            let chatModel = session.chatModel(for: navigation.chatPlace)
            let sidebarVisible = navigation.isSidebarOpen || sidebarDrag > 0
            ZStack(alignment: .leading) {
                Palette.background.color.ignoresSafeArea()
                tabPager(width: panelWidth, chatModel: chatModel)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        HeaderBar(
                            app: app,
                            session: session,
                            title: headerTitle(chatModel: chatModel),
                            isSideChat: isSideChat,
                            leftSystemName: headerLeftSystemName,
                            leftLabel: headerLeftLabel,
                            onLeft: headerLeftAction
                        )
                    }
                    .safeAreaInset(edge: .bottom, spacing: Metrics.bottomContentGap) {
                        VStack(spacing: Metrics.bottomControlSpacing) {
                            ContextSlot(
                                app: app,
                                session: session,
                                model: chatModel,
                                connectorSearch: $connectorSearch,
                                onAddPicture: {
                                    attachTarget = chatModel
                                    withAnimation(
                                        Motion.attachMenu.animation(reduceMotion: reduceMotion)
                                    ) {
                                        isAttachOpen = true
                                    }
                                },
                                onPlusFrame: { newFrame in
                                    plusFrame = newFrame
                                },
                                isAttachOpen: isAttachOpen
                            )
                            .frame(maxWidth: Metrics.columnWidthPad)
                            .frame(maxWidth: .infinity)
                            if !isKeyboardVisible {
                                TabBar(
                                    navigation: navigation,
                                    hasPendingDecision: session.pendingDecision != nil
                                )
                                .onGeometryChange(for: CGRect.self) { proxy in
                                    proxy.frame(in: .global)
                                } action: { newFrame in
                                    tabBarFrame = newFrame
                                }
                                .transition(.opacity)
                            }
                        }
                        .padding(.bottom, isKeyboardVisible ? 8 : 4)
                        .background(BottomFade())
                    }
                    .accessibilityHidden(sidebarVisible || isAttachOpen)
                if sidebarVisible {
                    PhoneSidebar(
                        app: app,
                        session: session,
                        width: panelWidth,
                        externalOffset: navigation.isSidebarOpen
                            ? sidebarDrag
                            : sidebarDrag - panelWidth,
                        isPhoneLayout: device == .phone
                    )
                    .transition(.move(edge: .leading))
                }
                #if os(iOS)
                if isAttachOpen {
                    AttachPanel(
                        isPresented: $isAttachOpen,
                        buttonFrame: plusFrame,
                        attachmentLimit: max(
                            0,
                            ChatModel.maxAttachments
                                - (attachTarget?.waitingAttachments.count ?? 0)
                        ),
                        onPick: { result in
                            attachTarget?.stage(result)
                        },
                        onOpenFiles: {
                            isFileImporterPresented = true
                        },
                        openConnectors: {
                            app.navigation.select(.connectors)
                        }
                    )
                }
                #endif
                if navigation.overlay == .search {
                    SearchOverlay(app: app, session: session)
                }
                if navigation.overlay == .settings && device == .pad {
                    SettingsCardOverlay(app: app)
                }
                if navigation.isShowingMemory && device == .pad {
                    MemoryCardOverlay(app: app, session: session)
                }
            }
            .modifier(sidebarPanModifier(width: panelWidth))
            .sheet(isPresented: phoneSheetBinding) {
                if app.navigation.isShowingMemory {
                    MemoryPhoneSheet(app: app, session: session)
                } else {
                    PhoneSettingsSheet(app: app)
                }
            }
        }
    }

    private func sidebarPanModifier(width: CGFloat) -> some ViewModifier {
        #if os(iOS)
        return SidebarPanModifier(pan: sidebarPan(width: width))
        #else
        return EmptyModifier()
        #endif
    }

    #if os(iOS)
    private func sidebarPan(width: CGFloat) -> SidebarPan {
        SidebarPan(
            isOpen: app.navigation.isSidebarOpen,
            isEnabled: app.navigation.overlay == nil && !isAttachOpen,
            blockedFrame: isKeyboardVisible || app.navigation.isSidebarOpen
                ? nil
                : tabBarFrame,
            onChanged: { translation in
                sidebarDrag = SidebarDrag.clamped(
                    translation: translation,
                    width: width,
                    isOpen: app.navigation.isSidebarOpen
                )
            },
            onEnded: { translation, velocity in
                let isOpen = app.navigation.isSidebarOpen
                let shouldOpen = SidebarDrag.endsOpen(
                    isOpen: isOpen,
                    translation: translation,
                    velocity: velocity,
                    width: width
                )
                withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
                    app.navigation.isSidebarOpen = shouldOpen
                    sidebarDrag = 0
                }
            },
            onCancelled: {
                withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
                    sidebarDrag = 0
                }
            }
        )
    }
    #endif

    private var isSideChat: Bool {
        app.navigation.displayedSection == .chat && app.navigation.chatPlace != .main
    }

    private var tasksHeader: TasksHeaderState {
        tasksHeaderState(navigation: app.navigation, session: session)
    }

    private var headerLeftSystemName: String? {
        guard app.navigation.displayedSection == .tasks,
              app.navigation.section == .tasks,
              tasksHeader.showsBack else {
            return nil
        }
        return "chevron.left"
    }

    private var headerLeftLabel: String? {
        guard app.navigation.displayedSection == .tasks,
              app.navigation.section == .tasks,
              tasksHeader.showsBack else {
            return nil
        }
        return "Back"
    }

    private func headerTitle(chatModel: ChatModel?) -> String {
        let navigation = app.navigation
        let displayed = navigation.displayedSection
        if displayed == .tasks {
            return navigation.section == .tasks ? tasksHeader.title : displayed.title
        }
        guard displayed == .chat else {
            return displayed.title
        }
        switch navigation.chatPlace {
        case .main:
            return "Taps"
        case .side:
            return chatModel?.title ?? "Taps"
        case .draft:
            return session.draftChat?.title ?? "New chat"
        }
    }

    private func headerLeftAction() {
        if app.navigation.section == .tasks, let back = tasksBackAction(app: app) {
            back()
            return
        }
        if isSideChat {
            app.navigation.openMainChat()
        } else {
            withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
                app.navigation.isSidebarOpen = true
            }
        }
    }

    #if os(iOS)
    private func handleFiles(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result,
              !urls.isEmpty,
              let target = attachTarget else {
            return
        }
        Task { @MainActor in
            var outcomes: [Result<AttachmentDraft, AttachmentProblem>] = []
            for url in urls {
                do {
                    let draft = try await Task.detached(priority: .userInitiated) {
                        try AttachmentDraft.file(at: url)
                    }.value
                    outcomes.append(.success(draft))
                } catch {
                    outcomes.append(.failure(AttachmentProblem(error)))
                }
            }
            for outcome in outcomes {
                target.stage(outcome)
            }
        }
    }
    #endif

    private var phoneSheetBinding: Binding<Bool> {
        Binding(
            get: {
                device == .phone
                    && (app.navigation.overlay == .settings || app.navigation.isShowingMemory)
            },
            set: { isPresented in
                guard !isPresented else {
                    return
                }
                if app.navigation.isShowingMemory {
                    app.navigation.closeMemory()
                } else if app.navigation.overlay == .settings {
                    app.navigation.closeOverlay()
                }
            }
        )
    }

    private func tabPager(width: CGFloat, chatModel: ChatModel?) -> some View {
        let navigation = app.navigation
        let progress = navigation.activeTabProgress
        let offset = TabBarDrag.contentOffset(progress: progress, pageWidth: width)
        let animation: Animation? = navigation.isScrubbingTabs
            ? Motion.pillFollow.animation(reduceMotion: reduceMotion)
            : Motion.tabSettle.animation(reduceMotion: reduceMotion)
        return HStack(spacing: 0) {
            ForEach(AppSection.allCases) { section in
                tabPage(section, chatModel: chatModel)
                    .frame(width: width)
                    .frame(maxHeight: .infinity)
                    .clipped()
                    .allowsHitTesting(
                        section == navigation.section && !navigation.isScrubbingTabs
                    )
                    .accessibilityHidden(section != navigation.section)
            }
        }
        .offset(x: offset)
        .animation(animation, value: progress)
        .frame(width: width, alignment: .leading)
        .clipped()
    }

    @ViewBuilder
    private func tabPage(_ section: AppSection, chatModel: ChatModel?) -> some View {
        switch section {
        case .chat:
            if let chatModel {
                ChatScreen(
                    model: chatModel,
                    maxColumnWidth: Metrics.columnWidthPad,
                    targetMessageId: app.navigation.targetMessageId,
                    onTargetMessageShown: {
                        app.navigation.targetMessageId = nil
                    }
                )
                .id(ObjectIdentifier(chatModel))
            } else {
                Color.clear
            }
        case .tasks:
            TasksScreen(
                app: app,
                session: session,
                maxColumnWidth: Metrics.columnWidthPad,
                twoColumns: false
            )
        case .pages:
            PagesScreen(
                app: app,
                session: session,
                maxColumnWidth: Metrics.columnWidthPad
            )
        case .connectors:
            ConnectorsScreen(
                searchText: $connectorSearch,
                maxColumnWidth: Metrics.columnWidthPad,
                twoColumns: false,
                showsSearchField: false,
                isAddingConnector: Binding(
                    get: { app.navigation.isAddingConnector },
                    set: { app.navigation.isAddingConnector = $0 }
                )
            )
        }
    }
}

#if os(iOS)
private struct SidebarPanModifier: ViewModifier {
    let pan: SidebarPan

    func body(content: Content) -> some View {
        content.gesture(pan)
    }
}
#endif

private struct BottomFade: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [
                    Palette.background.color.opacity(0),
                    Palette.background.color,
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: Metrics.bottomFadeHeight)
            Palette.background.color
        }
        .padding(.top, -Metrics.bottomFadeHeight)
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct PhoneSettingsSheet: View {
    let app: AppModel

    var body: some View {
        #if os(iOS)
        SettingsScreen(
            app: app,
            model: app.settings,
            presentation: .sheet,
            onClose: {
                app.navigation.closeOverlay()
            }
        )
        .presentationBackground(Palette.surface.color)
        #else
        SettingsScreen(
            app: app,
            model: app.settings,
            presentation: .sheet,
            onClose: {
                app.navigation.closeOverlay()
            }
        )
        #endif
    }
}
