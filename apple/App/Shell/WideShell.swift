import SwiftUI
import TapsCore
import UniformTypeIdentifiers

struct WideShell: View {
    let app: AppModel
    let session: SessionModel
    let device: Device

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var connectorSearch = ""
    @State private var isAttachOpen = false
    @State private var plusFrame: CGRect = .zero
    @State private var attachTarget: ChatModel?
    @State private var isFileImporterPresented = false
    @State private var isDropTargeted = false
    @State private var memoryRoute: MemoryRoute = .list

    private var isMac: Bool {
        device == .mac
    }

    private var sidebarWidth: CGFloat {
        isMac ? Metrics.sidebarWidthMac : Metrics.sidebarWidthPad
    }

    private var maxColumnWidth: CGFloat {
        isMac ? Metrics.columnWidthMac : Metrics.columnWidthPad
    }

    var body: some View {
        ZStack(alignment: .leading) {
            Palette.background.color.ignoresSafeArea()
            if app.navigation.isSidebarVisible {
                Palette.sidebar.color
                    .ignoresSafeArea()
                    .frame(width: sidebarWidth)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 0) {
                if app.navigation.isSidebarVisible {
                    SidebarContent(
                        app: app,
                        session: session,
                        showsSections: true,
                        showsMainRows: false,
                        showsShortcuts: isMac,
                        isMacLayout: isMac,
                        isPhoneLayout: false,
                        topPadding: 12,
                        onNavigate: {}
                    )
                    .frame(width: sidebarWidth)
                    .frame(maxHeight: .infinity, alignment: .top)
                }
                GeometryReader { proxy in
                    let twoColumns = proxy.size.width >= 700
                    VStack(spacing: 0) {
                        WideHeader(
                            app: app,
                            session: session,
                            twoColumns: twoColumns,
                            memoryRoute: $memoryRoute
                        )
                        content(twoColumns: twoColumns)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .accessibilityHidden(isAttachOpen)
            if app.navigation.overlay == .search {
                SearchOverlay(app: app, session: session)
            }
            if app.navigation.overlay == .settings && !isMac {
                SettingsCardOverlay(app: app)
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
        }
        .animation(Motion.sheet.animation(reduceMotion: reduceMotion), value: app.navigation.isSidebarVisible)
        .approvalSheet(session: session)
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            handleFiles(result)
        }
        .task {
            await session.refresh()
        }
    }

    private func addPictureAction(for model: ChatModel) -> (() -> Void)? {
        #if os(iOS)
        if device == .mac {
            return nil
        }
        return {
            attachTarget = model
            withAnimation(Motion.attachMenu.animation(reduceMotion: reduceMotion)) {
                isAttachOpen = true
            }
        }
        #else
        return {
            attachTarget = model
            isFileImporterPresented = true
        }
        #endif
    }

    private func handleFiles(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result,
              !urls.isEmpty,
              let target = attachTarget else {
            return
        }
        Task { @MainActor in
            let outcomes = await Task.detached(priority: .userInitiated) {
                AttachmentIntake.drafts(fromFileURLs: urls)
            }.value
            AttachmentIntake.stage(outcomes, into: target)
        }
    }

    @ViewBuilder
    private func content(twoColumns: Bool) -> some View {
        if app.navigation.isShowingMemory {
            MemoryWideScreen(
                app: app,
                session: session,
                twoColumns: twoColumns,
                isMac: isMac,
                route: $memoryRoute
            )
        } else {
            switch app.navigation.section {
            case .chat:
                if let model = session.chatModel(for: app.navigation.chatPlace) {
                    Group {
                        ChatScreen(
                            model: model,
                            maxColumnWidth: maxColumnWidth,
                            targetMessageId: app.navigation.targetMessageId,
                            onTargetMessageShown: {
                                app.navigation.targetMessageId = nil
                            }
                        )
                        .id(ObjectIdentifier(model))
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            ChatComposer(
                                session: session,
                                model: model,
                                onAddPicture: addPictureAction(for: model),
                                onPlusFrame: { newFrame in
                                    plusFrame = newFrame
                                },
                                isAttachOpen: isAttachOpen,
                                isPasteEnabled: app.navigation.overlay == nil
                                    && session.pendingDecision == nil
                            )
                            .frame(maxWidth: maxColumnWidth)
                            .frame(maxWidth: .infinity)
                            .padding(.bottom, 12)
                        }
                    }
                    #if os(macOS)
                    .dropDestination(for: MacDroppedItem.self) { items, _ in
                        handleDroppedItems(items, into: model)
                    } isTargeted: { targeted in
                        withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
                            isDropTargeted = targeted
                        }
                    }
                    .overlay {
                        if isDropTargeted {
                            MacDropTargetOverlay()
                                .transition(.opacity)
                        }
                    }
                    #endif
                }
            case .tasks:
                let barItems = approvalBarItems(
                    session: session,
                    openTaskId: app.navigation.openTaskId
                )
                TasksScreen(
                    app: app,
                    session: session,
                    maxColumnWidth: twoColumns ? Metrics.columnWidthTwo : maxColumnWidth,
                    twoColumns: twoColumns
                )
                .safeAreaInset(edge: .bottom, spacing: 8) {
                    if !barItems.isEmpty {
                        ApprovalBar(approvals: barItems, session: session)
                            .padding(.horizontal, Metrics.controlMargin)
                            .frame(maxWidth: twoColumns ? Metrics.columnWidthTwo : maxColumnWidth)
                            .frame(maxWidth: .infinity)
                            .padding(.bottom, 12)
                            .transition(.opacity)
                    }
                }
                .animation(Motion.sheet.animation(reduceMotion: reduceMotion), value: barItems.map(\.id))
            case .pages:
                PagesScreen(
                    app: app,
                    session: session,
                    maxColumnWidth: maxColumnWidth
                )
            case .connectors:
                ConnectorsScreen(
                    searchText: $connectorSearch,
                    maxColumnWidth: twoColumns ? Metrics.columnWidthTwo : maxColumnWidth,
                    twoColumns: twoColumns,
                    showsSearchField: true,
                    isAddingConnector: Binding(
                        get: { app.navigation.isAddingConnector },
                        set: { app.navigation.isAddingConnector = $0 }
                    )
                )
            }
        }
    }

    #if os(macOS)
    private func handleDroppedItems(_ items: [MacDroppedItem], into model: ChatModel) -> Bool {
        guard !items.isEmpty else {
            return false
        }
        let payloads = items.map(\.payload)
        Task { @MainActor in
            let outcomes = await Task.detached(priority: .userInitiated) {
                payloads.flatMap { AttachmentIntake.process($0) }
            }.value
            AttachmentIntake.stage(outcomes, into: model)
        }
        return true
    }
    #endif
}

private struct WideHeader: View {
    let app: AppModel
    let session: SessionModel
    let twoColumns: Bool
    @Binding var memoryRoute: MemoryRoute

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let tasks = tasksHeaderState(navigation: app.navigation, session: session)
        Group {
            if app.navigation.isShowingMemory {
                memoryHeader
            } else if PageHeader.isShown(
                navigation: app.navigation,
                editor: session.pageEditor
            ) {
                pageHeader
            } else {
                ShellHeader(title: title) {
                    if app.navigation.section == .tasks, let back = tasksBackAction(app: app) {
                        HStack(spacing: 8) {
                            sidebarButton
                            RoundButton(
                                systemName: "chevron.left",
                                label: "Back",
                                fill: Palette.surface.color,
                                action: back
                            )
                        }
                    } else {
                        sidebarButton
                    }
                } trailing: {
                    if app.navigation.section == .tasks {
                        TasksHeaderTrailing(app: app, session: session, kind: tasks.trailing)
                    } else if showsAddConnector {
                        RoundButton(
                            systemName: "plus",
                            label: "Add a connector",
                            fill: Palette.surface.color,
                            action: {
                                app.navigation.isAddingConnector = true
                            }
                        )
                    } else if app.navigation.section == .chat {
                        ChatExportMenuButton(
                            app: app,
                            session: session,
                            fill: Palette.surface.color
                        )
                    } else {
                        Color.clear
                            .frame(width: Metrics.roundButton, height: Metrics.roundButton)
                    }
                }
            }
        }
        .padding(.vertical, 6)
    }

    private var memoryHeader: some View {
        let showsBack = !twoColumns && memoryRoute != .list
        return ShellHeader(title: "Memory") {
            HStack(spacing: 8) {
                sidebarButton
                if showsBack {
                    RoundButton(
                        systemName: "chevron.left",
                        label: "Back",
                        fill: Palette.surface.color,
                        action: memoryBackTapped
                    )
                }
            }
        } trailing: {
            if session.memory.activeForm == nil {
                RoundButton(
                    systemName: "plus",
                    label: "New memory",
                    fill: Palette.surface.color,
                    action: {
                        withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
                            session.memory.beginNewMemory()
                        }
                    }
                )
            } else {
                Color.clear
                    .frame(width: Metrics.roundButton, height: Metrics.roundButton)
            }
        }
    }

    private func memoryBackTapped() {
        if memoryRoute == .archive {
            memoryRoute = .options
            return
        }
        if case .memory(let id) = memoryRoute {
            if app.navigation.openMemoryId == id {
                app.navigation.openMemoryId = nil
            }
        } else if app.navigation.openMemoryId != nil {
            app.navigation.openMemoryId = nil
        }
        memoryRoute = .list
    }

    private var showsAddConnector: Bool {
        app.navigation.section == .connectors && app.connectorManager?.canManage == true
    }

    private var sidebarButton: some View {
        RoundButton(
            systemName: "sidebar.left",
            label: app.navigation.isSidebarVisible ? "Hide sidebar" : "Show sidebar",
            fill: Palette.surface.color,
            action: {
                withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
                    app.navigation.isSidebarVisible.toggle()
                }
            }
        )
    }

    private var pageHeader: some View {
        let editor = session.pageEditor
        return ShellHeader(title: PageHeader.title(editor: editor)) {
            HStack(spacing: 8) {
                sidebarButton
                PageHeaderLeftButton(
                    app: app,
                    session: session,
                    fill: Palette.surface.color
                )
            }
        } trailing: {
            pageHeaderTrailing
        }
    }

    @ViewBuilder
    private var pageHeaderTrailing: some View {
        let editor = session.pageEditor
        if editor.isEditing {
            PageHeaderSaveButton(editor: editor)
        } else {
            PageReadingMenuButton(
                app: app,
                session: session,
                fill: Palette.surface.color
            )
        }
    }

    private var title: String {
        let navigation = app.navigation
        if navigation.section == .tasks {
            return tasksHeaderState(navigation: navigation, session: session).title
        }
        guard navigation.section == .chat else {
            return navigation.section.title
        }
        switch navigation.chatPlace {
        case .main:
            return "Taps"
        case .side(let id):
            return session.chatModel(forChatId: id)?.title ?? "Taps"
        case .draft:
            return session.draftChat?.title ?? "New chat"
        }
    }
}
