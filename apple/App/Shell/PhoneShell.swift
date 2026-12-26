import TapsCore
import SwiftUI
#if os(iOS)
import Combine
import UIKit
#endif

struct PhoneShell: View {
    let app: AppModel
    let session: SessionModel
    let device: Device

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isKeyboardVisible = false
    @State private var connectorSearch = ""
    @State private var isAttachOpen = false
    @State private var openingDrag: CGFloat = 0
    @State private var plusFrame: CGRect = .zero

    var body: some View {
        #if os(iOS)
        phoneContent
            .onReceive(
                NotificationCenter.default.publisher(
                    for: UIResponder.keyboardWillShowNotification
                )
            ) { _ in
                isKeyboardVisible = true
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: UIResponder.keyboardWillHideNotification
                )
            ) { _ in
                isKeyboardVisible = false
            }
            .task {
                await session.refresh()
            }
        #else
        phoneContent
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
            let sidebarVisible = navigation.isSidebarOpen || openingDrag > 0
            ZStack(alignment: .leading) {
                Palette.background.color.ignoresSafeArea()
                screenContent(model: chatModel)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        HeaderBar(
                            title: headerTitle(chatModel: chatModel),
                            isSideChat: isSideChat,
                            onLeft: headerLeftAction
                        )
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        VStack(spacing: 6) {
                            ContextSlot(
                                app: app,
                                session: session,
                                model: chatModel,
                                connectorSearch: $connectorSearch,
                                onAddPicture: {
                                    withAnimation(
                                        Motion.attachMenu.animation(reduceMotion: reduceMotion)
                                    ) {
                                        isAttachOpen = true
                                    }
                                },
                                onPlusFrame: { newFrame in
                                    plusFrame = newFrame
                                }
                            )
                            .frame(maxWidth: Metrics.columnWidthPad)
                            .frame(maxWidth: .infinity)
                            if !isKeyboardVisible {
                                TabBar(
                                    navigation: navigation,
                                    hasPendingDecision: session.pendingDecision != nil
                                )
                            }
                        }
                        .padding(.bottom, 4)
                    }
                    .accessibilityHidden(sidebarVisible || isAttachOpen)
                if sidebarVisible {
                    PhoneSidebar(
                        app: app,
                        session: session,
                        width: panelWidth,
                        externalOffset: navigation.isSidebarOpen
                            ? 0
                            : openingDrag - panelWidth,
                        isPhoneLayout: device == .phone
                    )
                    .transition(.move(edge: .leading))
                }
                #if os(iOS)
                if isAttachOpen {
                    AttachPanel(
                        isPresented: $isAttachOpen,
                        buttonFrame: plusFrame,
                        onPick: { result in
                            session.chatModel(for: app.navigation.chatPlace)?.stage(result)
                        },
                        openConnectors: {
                            app.navigation.select(.connectors)
                        }
                    )
                    .transition(.opacity)
                }
                #endif
                if navigation.overlay == .search {
                    SearchOverlay(app: app, session: session)
                }
                if navigation.overlay == .settings && device == .pad {
                    SettingsCardOverlay(app: app)
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 12, coordinateSpace: .global)
                    .onChanged { value in
                        guard !navigation.isSidebarOpen,
                              !isAttachOpen,
                              navigation.overlay == nil else {
                            return
                        }
                        if openingDrag == 0,
                           value.startLocation.x <= 30,
                           value.translation.width > 0 {
                            openingDrag = min(value.translation.width, panelWidth)
                        } else if openingDrag > 0 {
                            openingDrag = min(max(0, value.translation.width), panelWidth)
                        }
                    }
                    .onEnded { value in
                        guard openingDrag > 0 else {
                            return
                        }
                        let shouldOpen = openingDrag > panelWidth * 0.3
                            || value.predictedEndTranslation.width > panelWidth * 0.5
                        withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
                            if shouldOpen {
                                app.navigation.isSidebarOpen = true
                            }
                            openingDrag = 0
                        }
                    }
            )
            .sheet(isPresented: settingsSheetBinding) {
                PhoneSettingsSheet(app: app)
            }
        }
    }

    private var isSideChat: Bool {
        app.navigation.section == .chat && app.navigation.chatPlace != .main
    }

    private func headerTitle(chatModel: ChatModel?) -> String {
        let navigation = app.navigation
        guard navigation.section == .chat else {
            return navigation.section.title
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
        if isSideChat {
            app.navigation.openMainChat()
        } else {
            withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
                app.navigation.isSidebarOpen = true
            }
        }
    }

    private var settingsSheetBinding: Binding<Bool> {
        Binding(
            get: {
                device == .phone && app.navigation.overlay == .settings
            },
            set: { isPresented in
                if !isPresented, app.navigation.overlay == .settings {
                    app.navigation.closeOverlay()
                }
            }
        )
    }

    @ViewBuilder
    private func screenContent(model: ChatModel?) -> some View {
        switch app.navigation.section {
        case .chat:
            if let model {
                ChatScreen(model: model, maxColumnWidth: Metrics.columnWidthPad)
                    .id(ObjectIdentifier(model))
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
                fromBottomCard: true,
                showsSearchField: false
            )
        }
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
