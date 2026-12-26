import TapsCore
import SwiftUI

struct HeaderBar: View {
    let title: String
    let isSideChat: Bool
    let onLeft: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            RoundButton(
                systemName: isSideChat ? "chevron.left" : "line.3.horizontal",
                label: isSideChat ? "Back to the main chat" : "Menu",
                size: Metrics.roundButton,
                hitSize: Metrics.roundButton,
                fill: Palette.surface.color,
                action: onLeft
            )
            Spacer(minLength: 0)
            Text(title)
                .font(TypeToken.body.font.weight(.semibold))
                .foregroundStyle(Palette.textPrimary.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 14)
                .frame(minHeight: 32)
                .background(Palette.control.color, in: Capsule())
                .layoutPriority(1)
            Spacer(minLength: 0)
            Color.clear
                .frame(width: Metrics.roundButton, height: Metrics.roundButton)
        }
        .padding(.horizontal, Metrics.controlMargin)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .background(alignment: .top) {
            Color.clear
                .tapsGlass(.headerBlur, cornerRadius: 0)
                .padding(.bottom, -12)
                .ignoresSafeArea(edges: .top)
        }
    }
}
