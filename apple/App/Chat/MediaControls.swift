import SwiftUI
import TapsCore

struct MediaButton: View {
    let systemName: String
    let label: String
    var size: CGFloat = Metrics.mediaControlSize
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Palette.userBubbleText.color)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size, height: size)
                .background(Palette.background.color.opacity(0.45), in: Circle())
                .glassEffect(.regular.interactive(), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(minWidth: Metrics.mediaControlSize, minHeight: Metrics.mediaControlSize)
        .accessibilityLabel(label)
    }
}

struct SettingsCapsuleButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Open Settings")
                .font(TypeToken.body.font.weight(.semibold))
                .foregroundStyle(Palette.primaryText.color)
                .padding(.horizontal, 24)
                .frame(height: 44)
                .background(Palette.primaryFill.color, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .accessibilityLabel("Open Settings")
    }
}
