import Foundation
import SwiftUI
import TapsCore
#if os(iOS)

struct AttachPanel: View {
    enum Page: Equatable {
        case menu
        case camera
        case photos
    }

    @Binding var isPresented: Bool
    let buttonFrame: CGRect
    let attachmentLimit: Int
    let onPick: (Result<AttachmentDraft, AttachmentProblem>) -> Void
    let onOpenFiles: () -> Void
    let openConnectors: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page: Page = .menu
    @State private var lastMediaPage: Page = .camera
    @State private var shapeRect: CGRect = .zero
    @State private var shapeRadius: CGFloat = 20
    @State private var menuVisibility: CGFloat = 0
    @State private var mediaVisibility: CGFloat = 0
    @State private var showsMediaContent = false
    @State private var panelGlobalFrame: CGRect = .zero
    @State private var containerSize: CGSize = .zero
    @State private var menuContentHeight: CGFloat = Metrics.attachMenuHeight
    @State private var isClosing = false
    @AccessibilityFocusState private var panelFocused: Bool

    var body: some View {
        GeometryReader { geometry in
            let displayedRect = effectiveRect
            let displayedRadius = effectiveRadius
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture {
                        close()
                    }
                    .accessibilityHidden(true)
                panelShape(rect: displayedRect, radius: displayedRadius)
                panelContent(
                    container: geometry.size,
                    rect: displayedRect,
                    radius: displayedRadius
                )
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .onAppear {
                containerSize = geometry.size
                open(in: geometry.size)
            }
            .onChange(of: geometry.size) { _, newSize in
                handleSizeChange(newSize)
            }
            .onChange(of: menuContentHeight) { _, _ in
                updateMenuShape(in: geometry.size, animated: true)
            }
        }
        .ignoresSafeArea()
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .global)
        } action: { newFrame in
            panelGlobalFrame = newFrame
        }
        .accessibilityElement(children: .contain)
        .accessibilityFocused($panelFocused)
        .accessibilityAction(.escape) {
            backOrClose()
        }
        .onKeyPress(.escape) {
            backOrClose()
            return .handled
        }
    }

    private var closedRect: CGRect {
        CGRect(
            x: buttonFrame.minX - panelGlobalFrame.minX,
            y: buttonFrame.minY - panelGlobalFrame.minY,
            width: buttonFrame.width,
            height: buttonFrame.height
        )
    }

    private var effectiveRect: CGRect {
        shapeRect == .zero ? closedRect : shapeRect
    }

    private var effectiveRadius: CGFloat {
        shapeRect == .zero ? 20 : shapeRadius
    }

    private var panelShapeOpacity: Double {
        if showsMediaContent {
            return 1
        }
        let value = Double(menuVisibility)
        return min(1, max(0, value / 0.33))
    }

    private var menuOpacity: Double {
        let value = Double(menuVisibility)
        if page == .menu {
            let fade = showsMediaContent ? 0.4 : 0.33
            return min(1, max(0, value / fade))
        }
        return min(1, max(0, (value - 0.6) / 0.4))
    }

    private var mediaOpacity: Double {
        let value = Double(mediaVisibility)
        if page == .menu {
            return min(1, max(0, (value - 0.6) / 0.4))
        }
        return min(1, max(0, value / 0.4))
    }

    private var menuBlur: CGFloat {
        (1 - menuVisibility) * 12
    }

    private var mediaBlur: CGFloat {
        (1 - mediaVisibility) * 12
    }

    private var currentMediaPage: Page {
        page == .menu ? lastMediaPage : page
    }

    private func panelShape(rect: CGRect, radius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Palette.surface.color.opacity(0.72))
            .frame(width: rect.width, height: rect.height)
            .tapsGlass(.attachMenu, cornerRadius: radius)
            .opacity(panelShapeOpacity)
            .position(x: rect.midX, y: rect.midY)
    }

    private func panelContent(
        container: CGSize,
        rect: CGRect,
        radius: CGFloat
    ) -> some View {
        ZStack(alignment: .topLeading) {
            menuLayer(container: container, rect: rect)
                .opacity(menuOpacity)
                .blur(radius: menuBlur)
                .allowsHitTesting(page == .menu && !isClosing)
                .accessibilityHidden(page != .menu || isClosing)
            if showsMediaContent {
                mediaLayer(container: container)
                    .frame(width: rect.width, height: rect.height, alignment: .topLeading)
                    .opacity(mediaOpacity)
                    .blur(radius: mediaBlur)
                    .allowsHitTesting(page != .menu && !isClosing)
                    .accessibilityHidden(page == .menu || isClosing)
            }
        }
        .frame(width: rect.width, height: rect.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .position(x: rect.midX, y: rect.midY)
    }

    private func menuLayer(container: CGSize, rect: CGRect) -> some View {
        let scale = max(0.01, rect.width / Metrics.attachMenuWidth)
        let layoutHeight = menuTargetHeight(container: container)
        return menuContent(container: container)
            .frame(
                width: Metrics.attachMenuWidth,
                height: layoutHeight,
                alignment: .topLeading
            )
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: rect.width, height: rect.height, alignment: .topLeading)
    }

    private func mediaLayer(container: CGSize) -> some View {
        Group {
            switch currentMediaPage {
            case .camera:
                CameraPage(
                    isActive: page == .camera && !isClosing,
                    onBack: {
                        show(.menu, in: container)
                    },
                    onCapture: { result in
                        close {
                            onPick(result)
                        }
                    }
                )
            case .photos:
                PhotosPage(
                    isActive: page == .photos && !isClosing,
                    attachmentLimit: attachmentLimit,
                    onBack: {
                        show(.menu, in: container)
                    },
                    onResults: { results in
                        close {
                            for result in results {
                                onPick(result)
                            }
                        }
                    }
                )
            case .menu:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func menuContent(container: CGSize) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                menuRow(symbol: "camera", title: "Camera") {
                    show(.camera, in: container)
                }
                menuRow(symbol: "photo", title: "Photos") {
                    show(.photos, in: container)
                }
                menuRow(symbol: "paperclip", title: "Files") {
                    close {
                        onOpenFiles()
                    }
                }
                menuRow(symbol: "powerplug", title: "Connectors") {
                    close {
                        openConnectors()
                    }
                }
            }
            .padding(.vertical, 12)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { newHeight in
                if newHeight > 0 {
                    menuContentHeight = newHeight
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func menuRow(
        symbol: String,
        title: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Palette.textPrimary.color)
                    .frame(
                        width: Metrics.attachMenuRowCircle,
                        height: Metrics.attachMenuRowCircle
                    )
                    .background(Palette.selection.color, in: Circle())
                Text(title)
                    .font(TypeToken.sectionTitle.font.weight(.regular))
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.leading, Metrics.attachMenuRowInset)
            .padding(.trailing, Metrics.attachMenuRowInset)
            .frame(minHeight: Metrics.attachMenuRowPitch)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func menuTargetHeight(container: CGSize) -> CGFloat {
        AttachPanelLayout.menuRect(
            button: closedRect,
            contentHeight: menuContentHeight,
            container: container
        )
        .height
    }

    private func open(in size: CGSize) {
        guard !isClosing else {
            return
        }
        panelFocused = true
        if shapeRect == .zero {
            shapeRect = closedRect
            shapeRadius = 20
            menuVisibility = 0
            mediaVisibility = 0
        }
        let target = AttachPanelLayout.menuRect(
            button: closedRect,
            contentHeight: menuContentHeight,
            container: size
        )
        if reduceMotion {
            page = .menu
            shapeRect = target
            shapeRadius = Metrics.attachMenuRadius
            menuVisibility = 1
            mediaVisibility = 0
        } else {
            withAnimation(Motion.attachMenu.animation) {
                page = .menu
                shapeRect = target
                shapeRadius = Metrics.attachMenuRadius
                menuVisibility = 1
                mediaVisibility = 0
            }
        }
    }

    private func show(_ newPage: Page, in size: CGSize) {
        guard !isClosing else {
            return
        }
        if newPage == .menu {
            showMenu(in: size)
            return
        }
        dismissKeyboard()
        let target = AttachPanelLayout.mediaRect(container: size)
        lastMediaPage = newPage
        showsMediaContent = true
        if reduceMotion {
            page = newPage
            shapeRect = target
            shapeRadius = Metrics.mediaPanelRadius
            menuVisibility = 0
            mediaVisibility = 1
        } else {
            withAnimation(Motion.menuToCamera.animation) {
                page = newPage
                shapeRect = target
                shapeRadius = Metrics.mediaPanelRadius
                menuVisibility = 0
                mediaVisibility = 1
            }
        }
    }

    private func showMenu(in size: CGSize) {
        let target = AttachPanelLayout.menuRect(
            button: closedRect,
            contentHeight: menuContentHeight,
            container: size
        )
        if reduceMotion {
            page = .menu
            shapeRect = target
            shapeRadius = Metrics.attachMenuRadius
            menuVisibility = 1
            mediaVisibility = 0
            showsMediaContent = false
            return
        }
        withAnimation(
            Motion.menuToCamera.animation,
            completionCriteria: .logicallyComplete
        ) {
            page = .menu
            shapeRect = target
            shapeRadius = Metrics.attachMenuRadius
            menuVisibility = 1
            mediaVisibility = 0
        } completion: {
            if page == .menu {
                showsMediaContent = false
            }
        }
    }

    private func close(completion: (() -> Void)? = nil) {
        guard !isClosing else {
            return
        }
        isClosing = true
        if reduceMotion {
            showsMediaContent = false
            isPresented = false
            completion?()
            return
        }
        let target = closedRect
        withAnimation(
            Motion.attachMenu.animation,
            completionCriteria: .logicallyComplete
        ) {
            shapeRect = target
            shapeRadius = 20
            menuVisibility = 0
            mediaVisibility = 0
        } completion: {
            showsMediaContent = false
            isPresented = false
            completion?()
        }
    }

    private func updateMenuShape(in size: CGSize, animated: Bool) {
        guard page == .menu, !isClosing, !showsMediaContent else {
            return
        }
        let target = AttachPanelLayout.menuRect(
            button: closedRect,
            contentHeight: menuContentHeight,
            container: size
        )
        guard target != shapeRect else {
            return
        }
        if animated && !reduceMotion {
            withAnimation(Motion.attachMenu.animation) {
                shapeRect = target
                shapeRadius = Metrics.attachMenuRadius
            }
        } else {
            shapeRect = target
            shapeRadius = Metrics.attachMenuRadius
        }
    }

    private func handleSizeChange(_ newSize: CGSize) {
        containerSize = newSize
        guard !isClosing else {
            return
        }
        if page == .menu && !showsMediaContent {
            updateMenuShape(in: newSize, animated: !reduceMotion)
        } else if page != .menu {
            shapeRect = AttachPanelLayout.mediaRect(container: newSize)
            shapeRadius = Metrics.mediaPanelRadius
        }
    }

    private func backOrClose() {
        guard !isClosing else {
            return
        }
        if page != .menu, containerSize.width > 0 {
            showMenu(in: containerSize)
        } else {
            close()
        }
    }
}
#endif
