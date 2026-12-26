import TapsCore
#if os(iOS)
import SwiftUI
import UIKit

struct AttachPanel: View {
    enum Page: Equatable {
        case menu
        case camera
        case photos
    }

    @Binding var isPresented: Bool
    let buttonFrame: CGRect
    let openConnectors: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page: Page = .menu
    @State private var shapeRect: CGRect = .zero
    @State private var shapeRadius: CGFloat = 20
    @State private var panelGlobalFrame: CGRect = .zero
    @State private var menuContentHeight: CGFloat = 232
    @State private var isClosing = false
    @AccessibilityFocusState private var panelFocused: Bool

    var body: some View {
        GeometryReader { geometry in
            let displayedRect = effectiveRect
            let displayedRadius = effectiveRadius
            ZStack(alignment: .topLeading) {
                Palette.background.color
                    .opacity(0.22)
                    .ignoresSafeArea()
                    .onTapGesture {
                        close()
                    }
                    .accessibilityHidden(true)
                RoundedRectangle(cornerRadius: displayedRadius, style: .continuous)
                    .fill(Palette.surfaceRaised.color)
                    .frame(width: displayedRect.width, height: displayedRect.height)
                    .position(x: displayedRect.midX, y: displayedRect.midY)
                content(size: geometry.size)
                    .frame(
                        width: displayedRect.width,
                        height: displayedRect.height,
                        alignment: .topLeading
                    )
                    .clipShape(
                        RoundedRectangle(cornerRadius: displayedRadius, style: .continuous)
                    )
                    .position(x: displayedRect.midX, y: displayedRect.midY)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .onAppear {
                open(in: geometry.size)
            }
            .onChange(of: menuContentHeight) { _, _ in
                guard page == .menu, !isClosing else {
                    return
                }
                withAnimation(Motion.attachMenu.animation(reduceMotion: reduceMotion)) {
                    shapeRect = menuRect(in: geometry.size)
                    shapeRadius = Metrics.attachMenuRadius
                }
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
            close()
        }
        .onKeyPress(.escape) {
            close()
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

    private func menuRect(in size: CGSize) -> CGRect {
        let closed = closedRect
        let maxHeight = max(120, closed.maxY - 60)
        let height = min(max(menuContentHeight, 64), maxHeight)
        return CGRect(
            x: closed.minX,
            y: closed.maxY - height,
            width: Metrics.attachMenuWidth,
            height: height
        )
    }

    private func mediaRect(in size: CGSize) -> CGRect {
        let inset: CGFloat = Metrics.mediaPanelInset
        let maxWidth: CGFloat = size.width > 600 ? min(480, size.width - inset * 2) : size.width - inset * 2
        let height = min(
            Metrics.mediaPanelHeight,
            max(120, size.height - 60 - inset)
        )
        let x = (size.width - maxWidth) / 2
        let y = size.height - inset - height
        return CGRect(x: x, y: y, width: max(0, maxWidth), height: max(0, height))
    }

    private func open(in size: CGSize) {
        panelFocused = true
        if shapeRect == .zero {
            shapeRect = closedRect
            shapeRadius = 20
        }
        let target = menuRect(in: size)
        if reduceMotion {
            page = .menu
            shapeRect = target
            shapeRadius = Metrics.attachMenuRadius
        } else {
            withAnimation(Motion.attachMenu.animation(reduceMotion: false)) {
                page = .menu
                shapeRect = target
                shapeRadius = Metrics.attachMenuRadius
            }
        }
    }

    private func show(_ newPage: Page, in size: CGSize) {
        guard !isClosing else {
            return
        }
        let target: CGRect
        let radius: CGFloat
        if newPage == .menu {
            target = menuRect(in: size)
            radius = Metrics.attachMenuRadius
        } else {
            // The panel sits at the bottom, where the keyboard would cover it.
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder),
                to: nil,
                from: nil,
                for: nil
            )
            target = mediaRect(in: size)
            radius = Metrics.mediaPanelRadius
        }
        if reduceMotion {
            page = newPage
            shapeRect = target
            shapeRadius = radius
        } else {
            withAnimation(Motion.menuToCamera.animation(reduceMotion: false)) {
                page = newPage
                shapeRect = target
                shapeRadius = radius
            }
        }
    }

    private func close(completion: (() -> Void)? = nil) {
        guard !isClosing else {
            return
        }
        isClosing = true
        if reduceMotion {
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
        } completion: {
            isPresented = false
            completion?()
        }
    }

    @ViewBuilder
    private func content(size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            if page == .menu {
                menuContent(size: size)
                    .transition(.opacity)
            } else {
                mediaContent(page: page, size: size)
                    .transition(.opacity)
            }
        }
    }

    private func menuContent(size: CGSize) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                menuRow(symbol: "camera", title: "Camera") {
                    show(.camera, in: size)
                }
                menuRow(symbol: "photo.on.rectangle", title: "Photos") {
                    show(.photos, in: size)
                }
                menuRow(symbol: "powerplug", title: "Connectors") {
                    close(completion: {
                        openConnectors()
                    })
                }
            }
            .padding(.vertical, 20)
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
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(Palette.textPrimary.color)
                    .frame(width: 44, height: 44)
                    .background(Palette.selection.color, in: Circle())
                Text(title)
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 64)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func mediaContent(page: Page, size: CGSize) -> some View {
        let symbolName = page == .camera ? "camera" : "photo.on.rectangle"
        return ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    RoundButton(
                        systemName: "chevron.left",
                        label: "Back",
                        fill: Palette.surface.color,
                        action: {
                            show(.menu, in: size)
                        }
                    )
                    Spacer(minLength: 0)
                    RoundButton(
                        systemName: "xmark",
                        label: "Close",
                        fill: Palette.surface.color,
                        action: {
                            close()
                        }
                    )
                }
                Image(systemName: symbolName)
                    .font(.system(size: 44, weight: .regular))
                    .foregroundStyle(Palette.textPrimary.color)
                    .frame(minHeight: 56)
                Text("Pictures aren't ready yet")
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text("This server only accepts text, so Taps can't take a picture along. What you typed is still in the field.")
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
#endif
