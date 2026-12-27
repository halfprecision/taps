#if os(iOS)
@preconcurrency import AVFoundation
import Foundation
import SwiftUI
import TapsCore
import UIKit

struct CameraPage: View {
    let isActive: Bool
    let onBack: () -> Void
    let onCapture: (Result<AttachmentDraft, AttachmentProblem>) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var model = CameraModel()
    @State private var showsOptions = false

    var body: some View {
        ZStack {
            Palette.surface.color
            preview
            formatMask
            if showsFallback {
                fallbackContent
            }
        }
        .clipped()
        .overlay(alignment: .bottomLeading) {
            backButton
        }
        .overlay(alignment: .bottom) {
            if showsCameraControls {
                shutterButton
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if showsCameraControls {
                optionsStack
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if showsCameraControls {
                optionsToggleButton
            }
        }
        .onChange(of: isActive, initial: true) { _, active in
            if active {
                model.start()
            } else {
                model.stop()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            handleScenePhase(phase)
        }
        .onChange(of: model.state) { _, state in
            if state == .denied || state == .unavailable || state == .failed {
                showsOptions = false
            }
        }
        .onDisappear {
            model.stop()
        }
    }

    private var showsCameraControls: Bool {
        model.state == .idle || model.state == .starting || model.state == .running
    }

    private var showsFallback: Bool {
        model.state == .denied || model.state == .unavailable || model.state == .failed
    }

    private var preview: some View {
        CameraPreview(
            session: model.session.session,
            position: model.position,
            isRunning: model.state == .running
        )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(model.state == .running ? 1 : 0)
            .animation(.easeInOut(duration: 0.2), value: model.state)
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private var formatMask: some View {
        if model.state == .running && model.format != .fourThree {
            GeometryReader { geometry in
                let frame = model.format.cropRect(
                    width: geometry.size.width,
                    height: geometry.size.height
                )
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: geometry.size))
                    path.addRect(frame)
                }
                .fill(
                    Palette.background.color.opacity(0.5),
                    style: FillStyle(eoFill: true)
                )
            }
            .allowsHitTesting(false)
        }
    }

    private var controlBottomInset: CGFloat {
        Metrics.mediaControlBottom - Metrics.mediaControlSize / 2
    }

    private var optionSpacing: CGFloat {
        Metrics.cameraOptionPitch - Metrics.mediaControlSize
    }

    private var backButton: some View {
        MediaButton(systemName: "chevron.left", label: "Back") {
            onBack()
        }
        .padding(.leading, Metrics.mediaControlInset)
        .padding(.bottom, controlBottomInset)
    }

    private var shutterButton: some View {
        Button {
            takePicture()
        } label: {
            ZStack {
                Circle()
                    .fill(Palette.background.color.opacity(0.35))
                    .frame(
                        width: Metrics.mediaShutterSize,
                        height: Metrics.mediaShutterSize
                    )
                    .glassEffect(.regular, in: Circle())
                    .overlay {
                        Circle()
                            .stroke(
                                Palette.userBubbleText.color.opacity(0.35),
                                lineWidth: 1
                            )
                            .frame(
                                width: Metrics.mediaShutterSize,
                                height: Metrics.mediaShutterSize
                            )
                    }
                Circle()
                    .fill(Palette.userBubbleText.color)
                    .frame(
                        width: Metrics.mediaShutterInner,
                        height: Metrics.mediaShutterInner
                    )
            }
            .frame(width: Metrics.mediaShutterSize, height: Metrics.mediaShutterSize)
            .contentShape(Circle())
        }
        .buttonStyle(ShutterButtonStyle(reduceMotion: reduceMotion))
        .disabled(model.state != .running || model.isCapturing)
        .accessibilityLabel("Take picture")
        .padding(.bottom, Metrics.mediaShutterBottom - Metrics.mediaShutterSize / 2)
    }

    private var optionsToggleButton: some View {
        MediaButton(
            systemName: showsOptions ? "xmark" : "ellipsis",
            label: showsOptions ? "Close camera options" : "Camera options"
        ) {
            toggleOptions()
        }
        .padding(.trailing, Metrics.mediaControlInset)
        .padding(.bottom, controlBottomInset)
    }

    private var optionsStack: some View {
        VStack(spacing: optionSpacing) {
            optionButton(
                systemName: "aspectratio",
                label: "Format \(model.format.title)",
                hiddenOffset: model.hasFlash
                    ? Metrics.cameraOptionPitch * 3
                    : Metrics.cameraOptionPitch * 2
            ) {
                model.cycleFormat()
            }
            if model.hasFlash {
                optionButton(
                    systemName: model.flash.symbolName,
                    label: model.flash.label,
                    hiddenOffset: Metrics.cameraOptionPitch * 2
                ) {
                    model.cycleFlash()
                }
            }
            optionButton(
                systemName: "arrow.triangle.2.circlepath",
                label: "Flip camera",
                hiddenOffset: Metrics.cameraOptionPitch
            ) {
                model.flipCamera()
            }
        }
        .padding(.trailing, Metrics.mediaControlInset)
        .padding(.bottom, controlBottomInset + Metrics.mediaControlSize + optionSpacing)
    }

    private func optionButton(
        systemName: String,
        label: String,
        hiddenOffset: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        MediaButton(systemName: systemName, label: label, action: action)
            .scaleEffect(showsOptions ? 1 : 0.4)
            .opacity(showsOptions ? 1 : 0)
            .blur(radius: showsOptions ? 0 : 8)
            .offset(y: showsOptions ? 0 : hiddenOffset)
            .allowsHitTesting(showsOptions)
            .accessibilityHidden(!showsOptions)
    }

    private var fallbackContent: some View {
        VStack(spacing: 12) {
            Text(cameraCopy.title)
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(cameraCopy.text)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textSecondary.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if model.state == .denied {
                SettingsCapsuleButton {
                    openSettings()
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var cameraCopy: (title: String, text: String) {
        if model.state == .unavailable {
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

    private func toggleOptions() {
        let opening = !showsOptions
        if reduceMotion {
            showsOptions = opening
            return
        }
        let token = opening ? Motion.cameraOptions : Motion.cameraOptionsClose
        withAnimation(token.animation) {
            showsOptions = opening
        }
    }

    private func takePicture() {
        guard model.state == .running, !model.isCapturing else {
            return
        }
        Task { @MainActor in
            guard let result = await model.capture() else {
                return
            }
            if case .success = result {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            onCapture(result)
        }
    }

    private func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            if isActive && model.state == .idle {
                model.start()
            }
        case .background:
            if isActive {
                model.stop()
            }
        default:
            break
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else {
            return
        }
        openURL(url)
    }
}

private struct ShutterButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(
                reduceMotion ? nil : .easeOut(duration: 0.12),
                value: configuration.isPressed
            )
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let position: CameraPosition
    /// The preview has no connection to rotate until the camera runs, so this must cause an update.
    let isRunning: Bool

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.configure(position: position)
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.previewLayer.session = session
        uiView.previewLayer.videoGravity = .resizeAspectFill
        uiView.configure(position: position)
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass {
            AVCaptureVideoPreviewLayer.self
        }

        var previewLayer: AVCaptureVideoPreviewLayer {
            layer as! AVCaptureVideoPreviewLayer
        }

        private var configuredPosition: CameraPosition?
        private var coordinator: AVCaptureDevice.RotationCoordinator?

        func configure(position: CameraPosition) {
            if configuredPosition == position, coordinator != nil {
                updateRotation()
                return
            }
            configuredPosition = position
            if let device = CameraSession.videoDevice(for: position) {
                coordinator = AVCaptureDevice.RotationCoordinator(
                    device: device,
                    previewLayer: previewLayer
                )
            } else {
                coordinator = nil
            }
            updateRotation()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            updateRotation()
        }

        private func updateRotation() {
            guard let coordinator, let connection = previewLayer.connection else {
                return
            }
            let angle = coordinator.videoRotationAngleForHorizonLevelPreview
            if connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }
    }
}
#endif
