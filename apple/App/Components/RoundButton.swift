import TapsCore
import SwiftUI

struct RoundButton: View {
    let systemName: String
    let label: String
    let size: CGFloat
    let hitSize: CGFloat
    let fill: Color
    let iconColor: Color
    let isEnabled: Bool
    let action: () -> Void

    init(
        systemName: String,
        label: String,
        size: CGFloat = 40,
        hitSize: CGFloat = Metrics.roundButton,
        fill: Color = Palette.surfaceRaised.color,
        iconColor: Color = Palette.textPrimary.color,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) {
        self.systemName = systemName
        self.label = label
        self.size = size
        self.hitSize = hitSize
        self.fill = fill
        self.iconColor = iconColor
        self.isEnabled = isEnabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: size, height: size)
                .background(fill, in: Circle())
                .frame(width: hitSize, height: hitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
        .accessibilityLabel(label)
    }
}
