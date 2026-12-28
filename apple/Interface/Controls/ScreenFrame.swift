import SwiftUI

struct ScreenHeader<Leading: View, Trailing: View>: View {
    let title: String
    var surface: InterfaceSurface = .canvas
    var showsBottomFade = true
    let leading: () -> Leading
    let trailing: () -> Trailing

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        title: String,
        surface: InterfaceSurface = .canvas,
        showsBottomFade: Bool = true,
        @ViewBuilder leading: @escaping () -> Leading,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.surface = surface
        self.showsBottomFade = showsBottomFade
        self.leading = leading
        self.trailing = trailing
    }

    var body: some View {
        ZStack {
            Text(title)
                .font(TypeStyle.title)
                .foregroundStyle(style.ink.color)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
                .truncationMode(.tail)
                .padding(.horizontal, 88)
            HStack {
                leading()
                    .frame(minWidth: GeometryTokens.headerButton, minHeight: GeometryTokens.headerButton)
                Spacer()
                trailing()
                    .frame(minWidth: GeometryTokens.headerButton, minHeight: GeometryTokens.headerButton)
            }
            .padding(.horizontal, Spacing.xs)
        }
        .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? Spacing.xs : 0)
        .frame(minHeight: GeometryTokens.headerHeight)
        .frame(maxWidth: .infinity)
        .background(style.surface(surface).color)
        .overlay(alignment: .bottom) {
            if showsBottomFade {
                EdgeFade(side: .top, surface: surface)
                    .frame(height: GeometryTokens.headerFadeHeight)
                    .offset(y: GeometryTokens.headerFadeHeight)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .background(style.surface(surface).color.ignoresSafeArea(edges: .top))
        .zIndex(1)
    }
}

extension ScreenHeader where Leading == EmptyView, Trailing == EmptyView {
    init(title: String, surface: InterfaceSurface = .canvas) {
        self.init(
            title: title,
            surface: surface,
            leading: { EmptyView() },
            trailing: { EmptyView() }
        )
    }
}

extension ScreenHeader where Leading == EmptyView {
    init(
        title: String,
        surface: InterfaceSurface = .canvas,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.init(
            title: title,
            surface: surface,
            leading: { EmptyView() },
            trailing: trailing
        )
    }
}

extension ScreenHeader where Trailing == EmptyView {
    init(
        title: String,
        surface: InterfaceSurface = .canvas,
        @ViewBuilder leading: @escaping () -> Leading
    ) {
        self.init(
            title: title,
            surface: surface,
            leading: leading,
            trailing: { EmptyView() }
        )
    }
}

struct ScreenFrame<Content: View>: View {
    let title: String
    var surface: InterfaceSurface = .canvas
    var headerSurface: InterfaceSurface? = nil
    var leading: AnyView? = nil
    var trailing: AnyView? = nil
    var showsTopFade = false
    let content: () -> Content

    @Environment(\.style) private var style

    init(
        title: String,
        surface: InterfaceSurface = .canvas,
        headerSurface: InterfaceSurface? = nil,
        leading: AnyView? = nil,
        trailing: AnyView? = nil,
        showsTopFade: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.surface = surface
        self.headerSurface = headerSurface
        self.leading = leading
        self.trailing = trailing
        self.showsTopFade = showsTopFade
        self.content = content
    }

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(
                title: title,
                surface: headerSurface ?? surface,
                leading: { leading },
                trailing: { trailing }
            )
            style.surface(surface).color
                .overlay {
                    content()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay(alignment: .top) {
                            if showsTopFade {
                                EdgeFade(side: .top, surface: surface)
                            }
                        }
                }
        }
        .background(style.surface(surface).color.ignoresSafeArea())
        .safeAreaPadding(.bottom, 0)
    }
}

/// The Menu button. The wide layout has a sidebar instead of a drawer, so it shows nothing there.
struct DrawerButton: View {
    let workspace: Workspace
    var tab: RootTab
    var isEnabled = true

    @AccessibilityFocusState private var menuFocused: Bool

    private var shouldFocusMenu: Bool {
        let chrome = workspace.chrome
        return chrome?.wideDestination == nil
            && !workspace.router.hasSheet
            && workspace.router.selectedTab == tab
            && !workspace.router.isInnerPage
    }

    var body: some View {
        if workspace.router.layout.kind == .compact {
            RoundAction(symbol: .menu, label: "Menu", surface: .canvas, isEnabled: isEnabled) {
                workspace.chrome?.isDrawerOpen = true
            }
            .accessibilityFocused($menuFocused)
            .onChange(of: workspace.chrome?.menuFocusRequest) { old, new in
                guard old != nil, new != nil, old != new, shouldFocusMenu else {
                    return
                }
                menuFocused = true
            }
        }
    }
}
