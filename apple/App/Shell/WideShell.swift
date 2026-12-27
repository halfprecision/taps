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
                        WideHeader(app: app, session: session)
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
        _ = model
        return nil
        #endif
    }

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

    @ViewBuilder
    private func content(twoColumns: Bool) -> some View {
        switch app.navigation.section {
        case .chat:
            if let model = session.chatModel(for: app.navigation.chatPlace) {
                ChatScreen(model: model, maxColumnWidth: maxColumnWidth)
                    .id(ObjectIdentifier(model))
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        ChatComposer(
                            session: session,
                            model: model,
                            onAddPicture: addPictureAction(for: model),
                            onPlusFrame: { newFrame in
                                plusFrame = newFrame
                            },
                            isAttachOpen: isAttachOpen
                        )
                        .frame(maxWidth: maxColumnWidth)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 12)
                    }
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

private struct WideHeader: View {
    let app: AppModel
    let session: SessionModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let tasks = tasksHeaderState(navigation: app.navigation, session: session)
        Group {
            if PageHeader.isShown(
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
                    } else {
                        Color.clear
                            .frame(width: Metrics.roundButton, height: Metrics.roundButton)
                    }
                }
            }
        }
        .padding(.vertical, 6)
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
