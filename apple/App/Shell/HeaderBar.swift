import TapsCore
import SwiftUI

struct HeaderBar: View {
    let app: AppModel
    let session: SessionModel
    let title: String
    let isSideChat: Bool
    let onLeft: () -> Void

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
                        systemName: isSideChat ? "chevron.left" : "line.3.horizontal",
                        label: isSideChat ? "Back to the main chat" : "Menu",
                        size: Metrics.roundButton,
                        hitSize: Metrics.roundButton,
                        fill: Palette.surface.color,
                        action: onLeft
                    )
                } trailing: {
                    if showsAddConnector {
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
