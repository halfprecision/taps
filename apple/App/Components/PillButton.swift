import SwiftUI
import TapsCore

struct PillButton: View {
    enum Style {
        case primary
        case secondary
    }

    let title: String
    let style: Style
    let isWorking: Bool
    let isEnabled: Bool
    let action: () -> Void

    init(
        title: String,
        style: Style = .primary,
        isWorking: Bool = false,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.style = style
        self.isWorking = isWorking
        self.isEnabled = isEnabled
        self.action = action
    }

    private var isBlocked: Bool {
        !isEnabled && !isWorking
    }

    private var backgroundColor: Color {
        if isBlocked {
            return Palette.selection.color
        }
        switch style {
        case .primary:
            return Palette.primaryFill.color
        case .secondary:
            return Palette.surfaceRaised.color
        }
    }

    private var foregroundColor: Color {
        if isBlocked {
            return Palette.textHint.color
        }
        switch style {
        case .primary:
            return Palette.primaryText.color
        case .secondary:
            return Palette.textPrimary.color
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isWorking {
                    ProgressView()
                        .controlSize(.small)
                        .tint(foregroundColor)
                }
                Text(title)
                    .font(TypeToken.body.font.weight(.semibold))
                    .foregroundStyle(foregroundColor)
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(backgroundColor, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled || isWorking)
    }
}
