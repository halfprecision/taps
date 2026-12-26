import Foundation
import TapsCore
import SwiftUI

struct MessageField: View {
    @Bindable var model: ChatModel
    var onAddPicture: (() -> Void)? = nil
    var onPlusFrame: ((CGRect) -> Void)? = nil

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            leadingButton
            field
            trailingButton
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        .frame(minHeight: Metrics.messageFieldHeight)
        .background(
            Palette.surface.color,
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
    }

    @ViewBuilder
    private var leadingButton: some View {
        #if os(iOS)
        if let onAddPicture {
            RoundButton(
                systemName: "plus",
                label: "Add a picture",
                size: 40,
                hitSize: 44,
                fill: Palette.surfaceRaised.color,
                action: onAddPicture
            )
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { newFrame in
                onPlusFrame?(newFrame)
            }
        }
        #endif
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
            if hasText {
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

    private func submit() {
        if model.canSend {
            model.send()
        }
    }
}
