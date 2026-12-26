import TapsCore
#if os(iOS)
import AVFoundation
import PhotosUI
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
    let onPick: (Result<AttachmentDraft, AttachmentProblem>) -> Void
    let openConnectors: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page: Page = .menu
    @State private var shapeRect: CGRect = .zero
    @State private var shapeRadius: CGFloat = 20
    @State private var panelGlobalFrame: CGRect = .zero
    @State private var menuContentHeight: CGFloat = 232
    @State private var isClosing = false
    @State private var photoItem: PhotosPickerItem?
    @State private var isLoadingPhoto = false
    @State private var loadTask: Task<Void, Never>?
    @State private var showsCamera = false
    @State private var cameraResult: Result<AttachmentDraft, AttachmentProblem>?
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
        .fullScreenCover(isPresented: $showsCamera, onDismiss: finishCamera) {
            CameraPicker(
                onImage: { image in
                    cameraResult = cameraDraft(from: image)
                    showsCamera = false
                },
                onCancel: {
                    showsCamera = false
                }
            )
            .ignoresSafeArea()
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

    private var canUseCamera: Bool {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            return false
        }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        return status != .denied && status != .restricted
    }

    private var cameraCopy: (title: String, text: String) {
        if !UIImagePickerController.isSourceTypeAvailable(.camera) {
            return (
                "No camera here",
                "Taps can't find a camera on this device. You can still pick a picture from Photos."
            )
        }
        return (
            "Taps can't use the camera",
            "Allow the camera for Taps in the Settings app, or pick a picture from Photos."
        )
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
        guard !isClosing else {
            return
        }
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
        cancelPhotoLoad()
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
                    if canUseCamera {
                        showsCamera = true
                    } else {
                        show(.camera, in: size)
                    }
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

    @ViewBuilder
    private func mediaContent(page: Page, size: CGSize) -> some View {
        if page == .photos {
            photosContent(size: size)
        } else {
            cameraFallbackContent(size: size)
        }
    }

    private func panelHeader(size: CGSize, showsProgress: Bool) -> some View {
        HStack(spacing: 8) {
            RoundButton(
                systemName: "chevron.left",
                label: "Back",
                fill: Palette.surface.color,
                action: {
                    cancelPhotoLoad()
                    show(.menu, in: size)
                }
            )
            Spacer(minLength: 0)
            if showsProgress {
                ProgressView()
                    .controlSize(.small)
                    .tint(Palette.textSecondary.color)
                Spacer(minLength: 0)
            }
            RoundButton(
                systemName: "xmark",
                label: "Close",
                fill: Palette.surface.color,
                action: {
                    close()
                }
            )
        }
    }

    private func photosContent(size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            panelHeader(size: size, showsProgress: isLoadingPhoto)
            PhotosPicker(
                selection: $photoItem,
                matching: .images,
                preferredItemEncoding: .compatible
            ) {
                EmptyView()
            }
            .photosPickerStyle(.inline)
            .photosPickerDisabledCapabilities(.selectionActions)
            .disabled(isLoadingPhoto)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: photoItem) { _, item in
                guard let item else {
                    return
                }
                loadPhoto(item)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func cameraFallbackContent(size: CGSize) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                panelHeader(size: size, showsProgress: false)
                Image(systemName: "camera")
                    .font(.system(size: 44, weight: .regular))
                    .foregroundStyle(Palette.textPrimary.color)
                    .frame(minHeight: 56)
                Text(cameraCopy.title)
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text(cameraCopy.text)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func loadPhoto(_ item: PhotosPickerItem) {
        guard !isLoadingPhoto else {
            return
        }
        isLoadingPhoto = true
        loadTask?.cancel()
        loadTask = Task { @MainActor in
            var loaded: Data? = nil
            do {
                loaded = try await item.loadTransferable(type: Data.self)
            } catch {
                loaded = nil
            }
            if Task.isCancelled || isClosing {
                return
            }
            let result: Result<AttachmentDraft, AttachmentProblem>
            if let loaded {
                do {
                    let draft = try await Task.detached(priority: .userInitiated) {
                        try AttachmentDraft.picture(data: loaded)
                    }.value
                    result = .success(draft)
                } catch {
                    result = .failure(AttachmentProblem(error))
                }
            } else {
                result = .failure(.unreadable)
            }
            if Task.isCancelled || isClosing {
                return
            }
            close {
                onPick(result)
            }
        }
    }

    private func cancelPhotoLoad() {
        loadTask?.cancel()
        loadTask = nil
        photoItem = nil
        isLoadingPhoto = false
    }

    private func finishCamera() {
        guard let result = cameraResult else {
            return
        }
        cameraResult = nil
        close {
            onPick(result)
        }
    }

    private func cameraDraft(from image: UIImage) -> Result<AttachmentDraft, AttachmentProblem> {
        guard let data = image.jpegData(compressionQuality: 0.9) else {
            return .failure(.unreadable)
        }
        do {
            return .success(try AttachmentDraft.picture(data: data))
        } catch {
            return .failure(AttachmentProblem(error))
        }
    }
}
#endif
