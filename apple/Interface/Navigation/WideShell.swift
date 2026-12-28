import SwiftUI

struct WideShell: View {
    let workspace: Workspace
    let chrome: WorkspaceChrome

    @Environment(\.style) private var style

    private var isSidebarVisible: Bool {
        !chrome.isMacSidebarHidden
    }

    private var isMac: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    private var selectedTab: RootTab {
        workspace.router.selectedTab
    }

    var body: some View {
        GeometryReader { proxy in
            let base = WorkspaceLayout.resolve(
                windowWidth: proxy.size.width,
                isMac: isMac
            )
            let sidebarWidth: CGFloat = (isMac && !isSidebarVisible)
                ? 0
                : base.sidebarWidth
            let remaining = max(0, proxy.size.width - sidebarWidth)
            let showsSplit = WorkspaceLayout.showsSplit(remainingWidth: remaining)
            let plan = WideContentPlan.resolve(
                tab: selectedTab,
                showsSplit: showsSplit
            )
            let split = chrome.wideDestination == nil && plan == .split
            let dividerWidth: CGFloat = split ? 1 : 0
            let listWidth: CGFloat = split
                ? GeometryTokens.listColumnWidth
                : remaining
            let detailWidth: CGFloat = split
                ? max(0, remaining - listWidth - dividerWidth)
                : remaining

            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    Sidebar(
                        workspace: workspace,
                        chrome: chrome,
                        presentation: .wide(isMac: isMac),
                        onCollapseSidebar: isMac ? {
                            chrome.isMacSidebarHidden = true
                        } : nil
                    )
                    .frame(width: sidebarWidth, height: proxy.size.height)
                    .clipped()
                    .opacity(sidebarWidth > 0 ? 1 : 0)
                    .allowsHitTesting(sidebarWidth > 0)
                    .accessibilityHidden(sidebarWidth <= 0)
                    verticalDivider
                        .frame(width: sidebarWidth > 0 ? style.hairlineWidth : 0)
                        .clipped()
                        .opacity(sidebarWidth > 0 ? 1 : 0)
                        .accessibilityHidden(sidebarWidth <= 0)
                    if let destination = chrome.wideDestination {
                        wideDestinationColumn(
                            destination: destination,
                            width: remaining,
                            height: proxy.size.height
                        )
                    } else {
                        switch plan {
                        case .full:
                            tabDetailColumn(
                                root: ScreenRouteBuilder.root(
                                    for: selectedTab,
                                    workspace: workspace
                                ),
                                width: remaining,
                                height: proxy.size.height
                            )
                        case .split:
                            listColumn(
                                tab: selectedTab,
                                width: listWidth,
                                height: proxy.size.height
                            )
                            verticalDivider
                            splitDetailColumn(
                                tab: selectedTab,
                                width: detailWidth,
                                height: proxy.size.height
                            )
                        case .pushed:
                            tabDetailColumn(
                                root: ScreenRouteBuilder.root(
                                    for: selectedTab,
                                    workspace: workspace
                                ),
                                width: detailWidth,
                                height: proxy.size.height
                            )
                        }
                    }
                }
                .frame(
                    width: proxy.size.width,
                    height: proxy.size.height,
                    alignment: .leading
                )
                .background(style.canvas.color)
                if isMac && !isSidebarVisible {
                    RoundAction(
                        symbol: .menu,
                        label: "Show sidebar",
                        surface: .canvas,
                        action: { chrome.isMacSidebarHidden = false }
                    )
                    .padding(Spacing.xs)
                }
            }
            .onChange(of: proxy.size.width) { _, _ in
                chrome.isDrawerOpen = false
            }
        }
    }

    private var verticalDivider: some View {
        Rectangle()
            .fill(style.line.color)
            .frame(width: style.hairlineWidth)
            .frame(maxHeight: .infinity)
            .accessibilityHidden(true)
    }

    private func listColumn(
        tab: RootTab,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        ScreenRouteBuilder.root(for: tab, workspace: workspace)
            .frame(width: width, height: height, alignment: .topLeading)
            .background(style.canvas.color)
    }

    private func tabDetailColumn(
        root: AnyView,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        let tokens = workspace.router.routeTokens(for: selectedTab)
        return StackHost(
            path: tokens,
            root: { root },
            destination: { route in
                ScreenRouteBuilder.destination(route, workspace: workspace)
            },
            onPop: {
                _ = workspace.router.pop(in: selectedTab)
            },
            canBeginPop: { point in
                canBeginPop(at: point)
            }
        )
        .id(selectedTab)
        .frame(width: width, height: height)
        .background(style.canvas.color)
    }

    @ViewBuilder
    private func splitDetailColumn(
        tab: RootTab,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        let tokens = workspace.router.routeTokens(for: tab)
        if let first = tokens.first {
            StackHost(
                path: Array(tokens.dropFirst()),
                root: {
                    ScreenRouteBuilder.destination(first.route, workspace: workspace)
                },
                destination: { route in
                    ScreenRouteBuilder.destination(route, workspace: workspace)
                },
                onPop: {
                    _ = workspace.router.pop(in: tab)
                },
                canBeginPop: { point in
                    canBeginPop(at: point)
                }
            )
            .id(first.id)
            .frame(width: width, height: height)
            .background(style.canvas.color)
        } else {
            WideDetailEmptyNote(tab: tab)
                .frame(width: width, height: height)
        }
    }

    @ViewBuilder
    private func wideDestinationColumn(
        destination: Destination,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        if let root = destination.sheetRoute {
            PlaceStackHost(
                workspace: workspace,
                root: root,
                presentation: .page,
                chrome: chrome
            )
            .id(destination)
            .frame(width: width, height: height, alignment: .topLeading)
            .background(style.canvas.color)
        } else {
            ScreenRouteBuilder.destination(destination, workspace: workspace)
                .frame(width: width, height: height, alignment: .topLeading)
                .background(style.canvas.color)
        }
    }

    private func canBeginPop(at point: CGPoint) -> Bool {
        guard !workspace.router.hasSheet else {
            return false
        }
        return true
    }
}

private struct WideDetailEmptyNote: View {
    let tab: RootTab

    @Environment(\.style) private var style

    private var text: String {
        switch tab {
        case .tasks:
            return "Choose a task"
        case .pages:
            return "Choose a page"
        case .chat:
            return ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(text)
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
                .padding(.top, 96)
                .padding(.leading, GeometryTokens.textEdge)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(style.canvas.color)
    }
}
