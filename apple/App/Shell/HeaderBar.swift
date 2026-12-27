import TapsCore
import SwiftUI

struct HeaderBar: View {
    let app: AppModel
    let session: SessionModel
    let title: String
    let isSideChat: Bool
    let leftSystemName: String?
    let leftLabel: String?
    let onLeft: () -> Void

    init(
        app: AppModel,
        session: SessionModel,
        title: String,
        isSideChat: Bool,
        leftSystemName: String? = nil,
        leftLabel: String? = nil,
        onLeft: @escaping () -> Void
    ) {
        self.app = app
        self.session = session
        self.title = title
        self.isSideChat = isSideChat
        self.leftSystemName = leftSystemName
        self.leftLabel = leftLabel
        self.onLeft = onLeft
    }

    private var resolvedSystemName: String {
        leftSystemName ?? (isSideChat ? "chevron.left" : "line.3.horizontal")
    }

    private var resolvedLabel: String {
        leftLabel ?? (isSideChat ? "Back to the main chat" : "Menu")
    }

    var body: some View {
        Group {
            if PageHeader.isShown(
                navigation: app.navigation,
                editor: session.pageEditor
            ) {
                pageHeader
            } else {
                ShellHeader(title: title) {
                    RoundButton(
                        systemName: resolvedSystemName,
                        label: resolvedLabel,
                        size: Metrics.roundButton,
                        hitSize: Metrics.roundButton,
                        fill: Palette.surface.color,
                        action: onLeft
                    )
                } trailing: {
                    if app.navigation.displayedSection == .tasks {
                        TasksHeaderTrailing(
                            app: app,
                            session: session,
                            kind: app.navigation.section == .tasks
                                ? tasksHeaderState(
                                    navigation: app.navigation,
                                    session: session
                                ).trailing
                                : .newItem
                        )
                    } else if showsAddConnector {
                        RoundButton(
                            systemName: "plus",
                            label: "Add a connector",
                            fill: Palette.surface.color,
                            action: {
                                app.navigation.isAddingConnector = true
                            }
                        )
                    } else if app.navigation.displayedSection == .chat {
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
        .padding(.top, 4)
        .padding(.bottom, 8)
        .background(alignment: .top) {
            Color.clear
                .tapsGlass(.headerBlur, cornerRadius: 0)
                .padding(.bottom, -12)
                .ignoresSafeArea(edges: .top)
        }
    }

    private var showsAddConnector: Bool {
        app.navigation.displayedSection == .connectors && app.connectorManager?.canManage == true
    }

    private var pageHeader: some View {
        let editor = session.pageEditor
        return ShellHeader(title: PageHeader.title(editor: editor)) {
            PageHeaderLeftButton(
                app: app,
                session: session,
                fill: Palette.surface.color
            )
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
}
