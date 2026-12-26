import SwiftUI
import TapsCore

struct ActionButton: View {
    let title: String
    let isWorking: Bool
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isWorking {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Palette.userBubbleText.color)
                }
                Text(title)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.userBubbleText.color)
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 50)
            .frame(maxWidth: .infinity)
            .background(
                (isEnabled && !isWorking ? Palette.action : Palette.selection).color,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled || isWorking)
    }
}
