import SwiftUI
import TapsCore

struct CompactShell: View {
    let workspace: Workspace
    let chrome: WorkspaceChrome

    @Environment(\.style) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selectedTab: RootTab {
        workspace.router.selectedTab
    }

    private var pendingQuestionCount: Int {
        workspace.activity.pendingApprovals.count
    }

    private var showsTabBar: Bool {
        ChromeVisibility.tabBarVisible(
            isInnerPage: workspace.router.isInnerPage,
            softwareKeyboardOccludesWindow: chrome.softwareKeyboardVisible
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(0, proxy.size.width)
            let height = max(0, proxy.size.height)
            let hasHomeIndicator = proxy.safeAreaInsets.bottom > 0
                || chrome.bottomSafeInset > 0
            let tabBarFrame: CGRect? = showsTabBar
                ? tabBarBlockedFrame(
                    proxy: proxy,
                    width: width,
                    height: height,
                    hasHomeIndicator: hasHomeIndicator
                )
                : nil

            DrawerHost(
                workspace: workspace,
                chrome: chrome,
                hasPresentation: workspace.router.hasSheet || chrome.hasModalOverlay,
                isInnerPage: workspace.router.isInnerPage,
                tabBarBlockedFrame: tabBarFrame,
                drawer: {
                    Sidebar(
                        workspace: workspace,
                        chrome: chrome,
                        presentation: .drawer
                    )
                    .padding(.top, chrome.topSafeInset)
                    .background(style.plane.color)
                },
                content: {
                    TabShellStage(
                        workspace: workspace,
                        chrome: chrome,
                        width: width,
                        height: height,
                        hasHomeIndicator: hasHomeIndicator,
                        showsTabBar: showsTabBar,
                        selectedTab: selectedTab,
                        pendingQuestionCount: pendingQuestionCount
                    )
                }
            )
        }
        .ignoresSafeArea(.container, edges: [.top, .bottom])
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    private func tabBarBlockedFrame(
        proxy: GeometryProxy,
        width: CGFloat,
        height: CGFloat,
        hasHomeIndicator: Bool
    ) -> CGRect {
        CGRect(
            x: proxy.frame(in: .global).minX + GeometryTokens.containerEdge,
            y: proxy.frame(in: .global).minY + max(
                0,
                height
                    - GeometryTokens.bottomBarInset(hasHomeIndicator: hasHomeIndicator)
                    - GeometryTokens.tabBarHeight
            ),
            width: max(0, width - GeometryTokens.containerEdge * 2),
            height: GeometryTokens.tabBarHeight
        )
    }
}

private struct TabShellStage: View {
    let workspace: Workspace
    let chrome: WorkspaceChrome
    let width: CGFloat
    let height: CGFloat
    let hasHomeIndicator: Bool
    let showsTabBar: Bool
    let selectedTab: RootTab
    let pendingQuestionCount: Int

    @Environment(\.style) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var stripCenter: CGFloat = 0
    @State private var stripDriver: SettleDriver?
    @State private var stripSlide: TabSlide?
    @State private var stripHighlighted: RootTab = .chat
    @State private var lastDragVelocity: CGFloat = 0
    @State private var lastTicks = 0
    @State private var hasAppeared = false

    private var barWidth: CGFloat {
        max(0, width - GeometryTokens.containerEdge * 2)
    }

    private var cellWidth: CGFloat {
        barWidth / CGFloat(RootTab.allCases.count)
    }

    private var targetCenter: CGFloat {
        TabSlide.centerX(for: selectedTab, barWidth: barWidth)
    }

    private var isScrubbing: Bool {
        stripDriver != nil || stripSlide != nil
    }

    private func currentCenter(at time: TimeInterval, barWidth: CGFloat) -> CGFloat {
        if let stripDriver {
            return stripDriver.sample(at: time).position
        }
        let fallback = hasAppeared
            ? stripCenter
            : TabSlide.centerX(for: selectedTab, barWidth: barWidth)
        return min(
            max(-GeometryTokens.tabSlideGive, fallback),
            max(0, barWidth) + GeometryTokens.tabSlideGive
        )
    }

    private func beginSettle(
        from center: CGFloat,
        velocity: CGFloat,
        to tab: RootTab,
        at time: TimeInterval
    ) {
        let target = TabSlide.centerX(for: tab, barWidth: barWidth)
        stripHighlighted = tab
        if abs(center - target) < 0.0001 && abs(velocity) < 0.0001 {
            stripCenter = target
            stripDriver = nil
            return
        }
        stripCenter = center
        stripDriver = TabStripSettle.driver(
            from: center,
            velocity: velocity,
            to: tab,
            barWidth: barWidth,
            at: time,
            reduceMotion: reduceMotion
        )
    }

    private func handleTabTap(_ tab: RootTab) {
        let action = workspace.router.tapTab(tab)
        handleTabTapAction(action: action, tab: tab)
        let time = Date().timeIntervalSinceReferenceDate
        let current = currentCenter(at: time, barWidth: barWidth)
        beginSettle(from: current, velocity: 0, to: tab, at: time)
    }

    private func handleTabTapAction(action: TabTapAction, tab: RootTab) {
        switch action {
        case .switched, .poppedToRoot, .scrollToTop, .scrollToNewest:
            chrome.scrollRequest = tab == .chat && action == .scrollToNewest
                ? .chatNewest
                : (action == .scrollToTop || action == .scrollToNewest ? .top(tab) : nil)
        }
    }

    var body: some View {
        let pageHeight = max(0, height - chrome.keyboardOverlap)
        let pages = TabPagesStage(
            workspace: workspace,
            chrome: chrome,
            width: width,
            height: pageHeight,
            selectedTab: selectedTab,
            isScrubbing: isScrubbing
        )
        return TimelineView(.animation(minimumInterval: nil, paused: stripDriver == nil)) { context in
            let now = context.date.timeIntervalSinceReferenceDate
            let center = currentCenter(at: now, barWidth: barWidth)
            let finished = stripDriver?.sample(at: now).isFinished ?? true
            let progress = cellWidth > 0
                ? (center - cellWidth / 2) / cellWidth
                : CGFloat(TabSlide.index(of: selectedTab))
            let offset = TabSlide.contentOffset(
                progress: progress,
                pageWidth: width,
                isRightToLeft: layoutDirection == .rightToLeft
            )

            ZStack(alignment: .bottom) {
                pages
                .frame(width: width, height: height, alignment: .topLeading)
                .offset(x: offset)
                .frame(width: width, height: height, alignment: .topLeading)
                .clipped()
                if showsTabBar {
                    TabBar(
                        selected: selectedTab,
                        highlighted: stripHighlighted,
                        pendingQuestionCount: pendingQuestionCount,
                        barWidth: barWidth,
                        center: center,
                        onTap: { tab in
                            handleTabTap(tab)
                        },
                        onDragBegan: { startX, time in
                            let actualTime = time.timeIntervalSinceReferenceDate
                            let caught = currentCenter(at: actualTime, barWidth: barWidth)
                            let x = min(max(0, startX), barWidth)
                            let slide = TabSlide(
                                caughtCenter: caught,
                                barWidth: barWidth,
                                selected: selectedTab,
                                startX: x
                            )
                            stripSlide = slide
                            stripHighlighted = slide.hovered
                            stripCenter = caught
                            stripDriver = nil
                            lastTicks = slide.ticks
                            lastDragVelocity = 0
                        },
                        onDragChanged: { x, velocity, _ in
                            guard var slide = stripSlide else {
                                return
                            }
                            slide.move(to: x)
                            if slide.ticks > lastTicks {
                                PlatformFeedback.selectionTick()
                                lastTicks = slide.ticks
                            }
                            stripSlide = slide
                            stripHighlighted = slide.hovered
                            stripCenter = slide.center
                            lastDragVelocity = velocity
                        },
                        onDragEnded: { x, velocity, time in
                            guard var slide = stripSlide else {
                                return
                            }
                            slide.move(to: x)
                            stripSlide = nil
                            let target = slide.hovered
                            let actualTime = time.timeIntervalSinceReferenceDate
                            if target != selectedTab {
                                let action = workspace.router.tapTab(target)
                                handleTabTapAction(action: action, tab: target)
                            }
                            let centerNow = slide.center
                            stripCenter = centerNow
                            beginSettle(
                                from: centerNow,
                                velocity: velocity,
                                to: target,
                                at: actualTime
                            )
                        },
                        onDragCancelled: {
                            guard let slide = stripSlide else {
                                return
                            }
                            stripSlide = nil
                            let time = Date().timeIntervalSinceReferenceDate
                            let centerNow = stripDriver?.sample(at: time).position
                                ?? slide.center
                            beginSettle(
                                from: centerNow,
                                velocity: lastDragVelocity,
                                to: selectedTab,
                                at: time
                            )
                        }
                    )
                    .frame(width: max(0, width - GeometryTokens.containerEdge * 2))
                    .padding(.bottom, GeometryTokens.bottomBarInset(hasHomeIndicator: hasHomeIndicator))
                    .allowsHitTesting(!chrome.hasModalOverlay)
                    .accessibilityHidden(chrome.hasModalOverlay)
                }
            }
            .frame(width: width, height: height, alignment: .bottom)
            .background(style.canvas.color)
            .onChange(of: finished) { _, isFinished in
                if isFinished, stripDriver != nil {
                    stripCenter = stripDriver?.target ?? targetCenter
                    stripDriver = nil
                }
            }
        }
        .onAppear {
            guard !hasAppeared else {
                return
            }
            hasAppeared = true
            stripCenter = targetCenter
            stripHighlighted = selectedTab
        }
        .onChange(of: width) { oldWidth, newWidth in
            let time = Date().timeIntervalSinceReferenceDate
            let oldBarWidth = max(0, oldWidth - GeometryTokens.containerEdge * 2)
            let newBarWidth = max(0, newWidth - GeometryTokens.containerEdge * 2)
            let oldCell = oldBarWidth / CGFloat(RootTab.allCases.count)
            let previousCenter = currentCenter(at: time, barWidth: oldBarWidth)
            let progress = oldCell > 0
                ? previousCenter / oldCell - 0.5
                : CGFloat(TabSlide.index(of: selectedTab))
            let newCell = newBarWidth / CGFloat(RootTab.allCases.count)
            let newCenter = (progress + 0.5) * newCell
            stripSlide = nil
            stripDriver = nil
            stripCenter = newCenter
            let centerForTarget = TabSlide.centerX(
                for: selectedTab,
                barWidth: newBarWidth
            )
            let targetWidth = newBarWidth
            if abs(newCenter - centerForTarget) > 0.5 {
                let target = centerForTarget
                if abs(newCenter - target) < 0.0001 {
                    stripCenter = target
                    stripHighlighted = selectedTab
                } else {
                    stripCenter = newCenter
                    stripDriver = TabStripSettle.driver(
                        from: newCenter,
                        velocity: 0,
                        to: selectedTab,
                        barWidth: targetWidth,
                        at: time,
                        reduceMotion: reduceMotion
                    )
                    stripHighlighted = selectedTab
                }
            } else {
                stripCenter = centerForTarget
                stripHighlighted = selectedTab
            }
        }
        .onChange(of: selectedTab) { _, newTab in
            guard hasAppeared, stripSlide == nil else {
                return
            }
            let time = Date().timeIntervalSinceReferenceDate
            if let active = stripDriver,
               active.target == TabSlide.centerX(for: newTab, barWidth: barWidth) {
                stripHighlighted = newTab
                return
            }
            let current = currentCenter(at: time, barWidth: barWidth)
            beginSettle(from: current, velocity: 0, to: newTab, at: time)
            stripHighlighted = newTab
        }
        .onDisappear {
            if stripSlide != nil || stripDriver != nil {
                stripSlide = nil
                stripDriver = nil
            }
        }
    }
}

private struct TabPagesStage: View {
    let workspace: Workspace
    let chrome: WorkspaceChrome
    let width: CGFloat
    let height: CGFloat
    let selectedTab: RootTab
    let isScrubbing: Bool

    var body: some View {
        HStack(spacing: 0) {
            ForEach(RootTab.allCases) { tab in
                tabPage(tab: tab)
                    .frame(width: width, height: height)
                    .allowsHitTesting(tab == selectedTab && !isScrubbing)
                    .accessibilityHidden(tab != selectedTab || isScrubbing)
            }
        }
        .frame(width: width * CGFloat(RootTab.allCases.count), alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func tabPage(tab: RootTab) -> some View {
        let tokens = workspace.router.routeTokens(for: tab)
        return StackHost(
            path: tokens,
            root: {
                ScreenRouteBuilder.root(for: tab, workspace: workspace)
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
    }

    private func canBeginPop(at point: CGPoint) -> Bool {
        guard !workspace.router.hasSheet else {
            return false
        }
        return true
    }
}
