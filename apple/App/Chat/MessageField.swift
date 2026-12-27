import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

private struct ThumbnailBox: @unchecked Sendable {
    let image: CGImage?
}

struct MessageField: View {
    @Bindable var model: ChatModel
    var onAddPicture: (() -> Void)? = nil
    var onPlusFrame: ((CGRect) -> Void)? = nil
    var isAttachOpen: Bool = false
    var isPasteEnabled: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var thumbnails: [UUID: CGImage] = [:]
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if !model.waitingAttachments.isEmpty {
                attachmentStrip
                    .transition(.opacity)
            }
            HStack(alignment: .bottom, spacing: 4) {
                leadingButton
                field
                trailingButton
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            .frame(minHeight: Metrics.messageFieldHeight)
        }
        .background(
            Palette.surface.color,
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
        .animation(
            Motion.sheet.animation(reduceMotion: reduceMotion),
            value: model.waitingAttachments.map(\.id)
        )
        #if os(macOS)
        .modifier(
            MacComposerPasteModifier(
                isFocused: isFocused,
                isEnabled: isPasteEnabled,
                onPastePayload: stagePastedPayload
            )
        )
        #endif
        .onAppear {
            serveFocusRequest()
        }
        .onChange(of: model.focusRequest) { _, _ in
            serveFocusRequest()
        }
    }

    private func serveFocusRequest() {
        guard model.takeFocusRequest() else {
            return
        }
        Task { @MainActor in
            isFocused = true
        }
    }

    @ViewBuilder
    private var leadingButton: some View {
        if let onAddPicture {
            RoundButton(
                systemName: "plus",
                label: "Add an attachment",
                size: 40,
                hitSize: 44,
                fill: Palette.surfaceRaised.color,
                action: onAddPicture
            )
            #if os(iOS)
            .opacity(isAttachOpen ? 0 : 1)
            .accessibilityHidden(isAttachOpen)
            .animation(
                Motion.attachMenu.animation(reduceMotion: reduceMotion),
                value: isAttachOpen
            )
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { newFrame in
                onPlusFrame?(newFrame)
            }
            #endif
        }
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.waitingAttachments) { attachment in
                    attachmentItem(attachment)
                }
            }
            .padding(.top, 12)
            .padding(.leading, 12)
        }
    }

    private func attachmentItem(_ attachment: StagedAttachment) -> some View {
        let isImage = attachment.draft.mimeType.hasPrefix("image/")
        return ZStack(alignment: .topTrailing) {
            Group {
                if isImage {
                    thumbnailView(for: attachment)
                } else {
                    fileCard(for: attachment)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if case .failed = attachment.state {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Palette.attention.color)
                        .padding(6)
                        .accessibilityHidden(true)
                }
            }
            removeButton(for: attachment)
        }
        .frame(
            width: isImage ? Metrics.attachPreviewSize : Metrics.attachFileWidth,
            height: Metrics.attachPreviewSize
        )
        .task(id: attachment.id) {
            await loadThumbnailIfNeeded(attachment)
        }
    }

    @ViewBuilder
    private func thumbnailView(for attachment: StagedAttachment) -> some View {
        if let image = thumbnails[attachment.id] {
            Image(decorative: image, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(
                    width: Metrics.attachPreviewSize,
                    height: Metrics.attachPreviewSize
                )
                .clipShape(
                    RoundedRectangle(
                        cornerRadius: Metrics.attachPreviewRadius,
                        style: .continuous
                    )
                )
        } else {
            RoundedRectangle(
                cornerRadius: Metrics.attachPreviewRadius,
                style: .continuous
            )
            .fill(Palette.selection.color)
            .frame(
                width: Metrics.attachPreviewSize,
                height: Metrics.attachPreviewSize
            )
            .overlay {
                Image(systemName: "photo")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(Palette.textSecondary.color)
            }
        }
    }

    private func fileCard(for attachment: StagedAttachment) -> some View {
        let draft = attachment.draft
        let isPDF = draft.mimeType == "application/pdf"
        return HStack(alignment: .center, spacing: 8) {
            Image(systemName: "doc.text")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(Palette.textSecondary.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(draft.filename)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if isPDF {
                    Text("Taps can't read PDFs yet")
                        .font(TypeToken.tabLabel.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .frame(width: Metrics.attachFileWidth, height: Metrics.attachPreviewSize)
        .background(
            Palette.selection.color,
            in: RoundedRectangle(
                cornerRadius: Metrics.attachPreviewRadius,
                style: .continuous
            )
        )
    }

    private func removeButton(for attachment: StagedAttachment) -> some View {
        Button {
            model.removeAttachment(id: attachment.id)
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.userBubbleText.color)
                .frame(width: 24, height: 24)
                .background(Palette.background.color.opacity(0.7), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove \(attachment.draft.filename)")
    }

    @MainActor
    private func loadThumbnailIfNeeded(_ attachment: StagedAttachment) async {
        guard attachment.draft.mimeType.hasPrefix("image/"),
              thumbnails[attachment.id] == nil else {
            return
        }
        let data = attachment.draft.data
        let maxPixel = Int(Metrics.attachPreviewSize * 3)
        let box = await Task.detached(priority: .userInitiated) {
            ThumbnailBox(image: AttachmentThumbnail.make(data: data, maxPixel: maxPixel))
        }.value
        guard !Task.isCancelled else {
            return
        }
        if let image = box.image {
            thumbnails[attachment.id] = image
        }
    }

    private var baseField: some View {
        TextField(
            "Ask Taps",
            text: $model.draftText,
            prompt: Text("Ask Taps").foregroundStyle(Palette.textHint.color),
            axis: .vertical
        )
        .font(TypeToken.body.font)
        .foregroundStyle(Palette.textPrimary.color)
        .tint(Palette.action.color)
        .lineLimit(1...6)
        .textFieldStyle(.plain)
        .padding(.vertical, 12)
        .padding(.horizontal, 8)
        .frame(minHeight: 48)
        .accessibilityLabel("Message")
        .focused($isFocused)
    }

    @ViewBuilder
    private var field: some View {
        #if os(macOS)
        baseField
            .onSubmit {
                submit()
            }
        #else
        baseField
            .onKeyPress(.return, phases: .down) { press in
                if press.modifiers.contains(.command) {
                    submit()
                    return .handled
                }
                return .ignored
            }
        #endif
    }

    @ViewBuilder
    private var trailingButton: some View {
        switch model.activity {
        case .sending, .answering:
            RoundButton(
                systemName: "stop.fill",
                label: "Stop answer",
                size: 40,
                hitSize: 44,
                fill: Palette.surfaceRaised.color,
                action: {
                    model.stop()
                }
            )
        case .stopping:
            ProgressView()
                .controlSize(.small)
                .tint(Palette.textSecondary.color)
                .frame(width: Metrics.roundButton, height: Metrics.roundButton)
        case .idle:
            if hasContent {
                RoundButton(
                    systemName: "arrow.up",
                    label: "Send",
                    size: 40,
                    hitSize: 44,
                    fill: Palette.textPrimary.color,
                    iconColor: Palette.tabLabelText.color,
                    isEnabled: model.canSend,
                    action: {
                        model.send()
                    }
                )
            }
        }
    }

    private var hasText: Bool {
        !model.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasContent: Bool {
        hasText || !model.waitingAttachments.isEmpty
    }

    #if os(macOS)
    @MainActor
    private func stagePastedPayload(_ payload: AttachmentIntakePayload) {
        let model = model
        Task { @MainActor in
            let outcomes = await Task.detached(priority: .userInitiated) {
                AttachmentIntake.process(payload)
            }.value
            AttachmentIntake.stage(outcomes, into: model)
        }
    }
    #endif

    private func submit() {
        if model.canSend {
            model.send()
        }
    }
}
