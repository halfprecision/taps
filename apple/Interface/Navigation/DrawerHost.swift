import SwiftUI
import TapsCore

struct DrawerHost<Drawer: View, Content: View>: View {
    let workspace: Workspace
    let chrome: WorkspaceChrome
    var hasPresentation = false
    var isInnerPage = false
    var tabBarBlockedFrame: CGRect? = nil
    let drawer: () -> Drawer
    let content: () -> Content

    @Environment(\.style) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @AccessibilityFocusState private var drawerFocused: Bool
    @State private var position: CGFloat = 0
    @State private var driver: SettleDriver?
    @State private var dragBase: CGFloat = 0
    @State private var isDragging = false

    init(
        workspace: Workspace,
        chrome: WorkspaceChrome,
        hasPresentation: Bool = false,
        isInnerPage: Bool = false,
        tabBarBlockedFrame: CGRect? = nil,
        @ViewBuilder drawer: @escaping () -> Drawer,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.workspace = workspace
        self.chrome = chrome
        self.hasPresentation = hasPresentation
        self.isInnerPage = isInnerPage
        self.tabBarBlockedFrame = tabBarBlockedFrame
        self.drawer = drawer
        self.content = content
    }

    private func clamped(_ value: CGFloat, width: CGFloat) -> CGFloat {
        min(max(0, value), width)
    }

    private func currentPosition(at time: TimeInterval, width: CGFloat) -> CGFloat {
        if let driver {
            return clamped(driver.sample(at: time).position, width: width)
        }
        return clamped(position, width: width)
    }

    private var isRightToLeft: Bool {
        layoutDirection == .rightToLeft
    }

    private var cornerDirection: InterfaceLayoutDirection {
        isRightToLeft ? .rightToLeft : .leftToRight
    }

    var body: some View {
        GeometryReader { proxy in
            let width = min(
                GeometryTokens.drawerWidth(windowWidth: proxy.size.width),
                proxy.size.width
            )
            let hasHomeIndicator = proxy.safeAreaInsets.bottom > 0
                || chrome.bottomSafeInset > 0
            let drawerContent = drawer()
            let pageContent = content()

            TimelineView(.animation(minimumInterval: nil, paused: driver == nil)) { context in
                let now = context.date.timeIntervalSinceReferenceDate
                drawerSurface(
                    proxy: proxy,
                    width: width,
                    hasHomeIndicator: hasHomeIndicator,
                    now: now,
                    drawerContent: drawerContent,
                    pageContent: pageContent
                )
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .background(style.canvas.color)
            #if os(iOS)
            .gesture(
                GestureBridge(
                    isEnabled: !hasPresentation,
                    hasPresentation: hasPresentation,
                    hasOpenRow: chrome.hasOpenRow,
                    isInnerPage: isInnerPage,
                    isDrawerOpen: chrome.isDrawerOpen,
                    isRightToLeft: isRightToLeft,
                    tabBarBlockedFrame: tabBarBlockedFrame,
                    onBegan: {
                        let time = Date().timeIntervalSinceReferenceDate
                        if let active = driver {
                            position = clamped(
                                active.sample(at: time).position,
                                width: width
                            )
                            driver = nil
                        }
                        dragBase = clamped(position, width: width)
                        isDragging = true
                    },
                    onChanged: { translation, _ in
                        guard isDragging else {
                            return
                        }
                        position = clamped(dragBase + translation, width: width)
                    },
                    onEnded: { _, velocity in
                        guard isDragging else {
                            return true
                        }
                        isDragging = false
                        let committed = chrome.isDrawerOpen
                        let relative = clamped(position, width: width)
                            - (committed ? width : 0)
                        let open = SidebarDrag.endsOpen(
                            isOpen: committed,
                            translation: relative,
                            velocity: velocity,
                            width: width
                        )
                        let target = open ? width : 0
                        let time = Date().timeIntervalSinceReferenceDate
                        driver = DrawerSettle.retarget(
                            currentPosition: clamped(position, width: width),
                            currentVelocity: velocity,
                            to: target,
                            at: time,
                            reduceMotion: reduceMotion
                        )
                        chrome.isDrawerOpen = open
                        return !open
                    },
                    onCancelled: {
                        guard isDragging else {
                            return true
                        }
                        isDragging = false
                        let target = chrome.isDrawerOpen ? width : 0
                        let time = Date().timeIntervalSinceReferenceDate
                        driver = DrawerSettle.retarget(
                            currentPosition: clamped(position, width: width),
                            currentVelocity: 0,
                            to: target,
                            at: time,
                            reduceMotion: reduceMotion
                        )
                        return !chrome.isDrawerOpen
                    },
                    onKeyboardChange: { visible, overlap in
                        chrome.softwareKeyboardVisible = visible
                        chrome.keyboardOverlap = overlap
                    }
                )
            )
            #endif
            .onChange(of: chrome.isDrawerOpen) { _, open in
                let now = Date().timeIntervalSinceReferenceDate
                let target = open ? width : 0
                if let active = driver {
                    if active.target != target {
                        driver = DrawerSettle.retarget(
                            from: active,
                            sampledAt: now,
                            to: target,
                            reduceMotion: reduceMotion
                        )
                        position = clamped(
                            active.sample(at: now).position,
                            width: width
                        )
                    }
                } else {
                    let from = currentPosition(at: now, width: width)
                    position = from
                    driver = DrawerSettle.retarget(
                        currentPosition: from,
                        currentVelocity: 0,
                        to: target,
                        at: now,
                        reduceMotion: reduceMotion
                    )
                }
                if open {
                    drawerFocused = true
                } else {
                    drawerFocused = false
                    chrome.menuFocusRequest += 1
                }
            }
            .onChange(of: width) { _, newWidth in
                isDragging = false
                driver = nil
                position = chrome.isDrawerOpen ? newWidth : 0
            }
            .onKeyPress(.escape) {
                guard chrome.isDrawerOpen else {
                    return .ignored
                }
                chrome.isDrawerOpen = false
                return .handled
            }
            .accessibilityAction(.escape) {
                if chrome.isDrawerOpen {
                    chrome.isDrawerOpen = false
                }
            }
        }
    }

    private func drawerSurface(
        proxy: GeometryProxy,
        width: CGFloat,
        hasHomeIndicator: Bool,
        now: TimeInterval,
        drawerContent: Drawer,
        pageContent: Content
    ) -> some View {
        let current = currentPosition(at: now, width: width)
        let finished = driver?.sample(at: now).isFinished ?? true
        let radius = current > 0.001
            ? GeometryTokens.drawerCornerRadius(hasHomeIndicator: hasHomeIndicator)
            : 0
        let ratio = width > 0 ? min(1, max(0, current / width)) : 0
        let cornerSpec = ContinuousShapeSpec(
            radii: .leading(radius, direction: cornerDirection)
        )
        return ZStack(alignment: isRightToLeft ? .trailing : .leading) {
            drawerContent
                .frame(width: width, height: proxy.size.height, alignment: .topLeading)
                .frame(
                    maxWidth: .infinity,
                    maxHeight: .infinity,
                    alignment: isRightToLeft ? .trailing : .leading
                )
                .accessibilityElement(children: .contain)
                .accessibilityHidden(!chrome.isDrawerOpen)
                .accessibilityFocused($drawerFocused)
            pageContent
                .frame(width: proxy.size.width, height: proxy.size.height)
                .overlay {
                    if ratio > 0 {
                        style.scrim.color
                            .opacity(ratio)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .overlay {
                    if chrome.isDrawerOpen {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                chrome.isDrawerOpen = false
                            }
                            .accessibilityHidden(true)
                    }
                }
                .clipShape(TokenShape(spec: cornerSpec))
                .overlay {
                    if current > 0.001 {
                        TokenShape(spec: cornerSpec)
                            .stroke(style.line.color, lineWidth: style.hairlineWidth)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .offset(x: isRightToLeft ? -current : current)
                .accessibilityHidden(chrome.isDrawerOpen)
        }
        .frame(width: proxy.size.width, height: proxy.size.height)
        .onChange(of: finished) { _, isFinished in
            if isFinished, driver != nil {
                position = driver?.target ?? position
                driver = nil
            }
        }
    }
}
