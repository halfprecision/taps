import SwiftUI
import TapsCore

struct SwipeDeleteRow<Content: View>: View {
    let isEnabled: Bool
    let onDelete: () -> Void
    private let content: Content

    @State private var offset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let revealWidth: CGFloat = 88

    init(
        isEnabled: Bool = true,
        onDelete: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.isEnabled = isEnabled
        self.onDelete = onDelete
        self.content = content()
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            if offset < -1 && isEnabled {
                Button(action: performDelete) {
                    Text("Delete")
                        .font(TypeToken.body.font.weight(.semibold))
                        .foregroundStyle(Palette.primaryText.color)
                        .frame(width: revealWidth)
                        .frame(maxHeight: .infinity)
                        .background(Palette.destructive.color)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete")
            }
            content
                .offset(x: offset)
                .simultaneousGesture(swipeGesture)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
        .contextMenu {
            if isEnabled {
                Button(role: .destructive) {
                    performDelete()
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
        .accessibilityAction(named: Text("Delete")) {
            if isEnabled {
                performDelete()
            }
        }
    }

    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard isEnabled else {
                    return
                }
                guard abs(value.translation.width) > abs(value.translation.height) else {
                    return
                }
                offset = min(0, max(-revealWidth - 12, value.translation.width))
            }
            .onEnded { value in
                guard isEnabled else {
                    offset = 0
                    return
                }
                if abs(value.translation.width) > abs(value.translation.height) {
                    let shouldOpen = value.translation.width < -revealWidth / 2
                        || value.predictedEndTranslation.width < -revealWidth
                    withAnimation(Motion.pillLeadingEdge.animation(reduceMotion: reduceMotion)) {
                        offset = shouldOpen ? -revealWidth : 0
                    }
                } else {
                    withAnimation(Motion.pillLeadingEdge.animation(reduceMotion: reduceMotion)) {
                        offset = 0
                    }
                }
            }
    }

    private func performDelete() {
        guard isEnabled else {
            return
        }
        withAnimation(Motion.pillLeadingEdge.animation(reduceMotion: reduceMotion)) {
            offset = 0
        }
        onDelete()
    }
}

struct ConfirmationOverlay: View {
    enum ConfirmStyle {
        case primary
        case destructive
    }

    let title: String
    let message: String?
    let cancelTitle: String
    let confirmTitle: String
    let confirmStyle: ConfirmStyle
    let isWorking: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    init(
        title: String,
        message: String? = nil,
        cancelTitle: String,
        confirmTitle: String,
        confirmStyle: ConfirmStyle,
        isWorking: Bool = false,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping () -> Void
    ) {
        self.title = title
        self.message = message
        self.cancelTitle = cancelTitle
        self.confirmTitle = confirmTitle
        self.confirmStyle = confirmStyle
        self.isWorking = isWorking
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    private var confirmBackground: Color {
        switch confirmStyle {
        case .primary:
            return Palette.primaryFill.color
        case .destructive:
            return Palette.destructive.color
        }
    }

    private var confirmForeground: Color {
        switch confirmStyle {
        case .primary:
            return Palette.primaryText.color
        case .destructive:
            return Palette.primaryText.color
        }
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    if !isWorking {
                        onCancel()
                    }
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 14) {
                Text(title)
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                if let message, !message.isEmpty {
                    Text(message)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 10) {
                    Button(action: onConfirm) {
                        HStack(spacing: 8) {
                            if isWorking {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(confirmForeground)
                            }
                            Text(confirmTitle)
                                .font(TypeToken.body.font.weight(.semibold))
                                .foregroundStyle(confirmForeground)
                        }
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(
                            confirmBackground,
                            in: Capsule()
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isWorking)
                    Button(action: onCancel) {
                        Text(cancelTitle)
                            .font(TypeToken.body.font.weight(.semibold))
                            .foregroundStyle(Palette.textPrimary.color)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(Palette.surface.color, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isWorking)
                }
            }
            .padding(20)
            .frame(maxWidth: 360)
            .background(
                Palette.surfaceRaised.color,
                in: RoundedRectangle(cornerRadius: 24, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Palette.selection.color, lineWidth: 1)
            }
            .padding(.horizontal, Metrics.controlMargin)
        }
        .accessibilityElement(children: .contain)
    }
}
