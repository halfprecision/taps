import SwiftUI
import TapsCore

struct SetupGlow: View {
    let size: CGFloat

    var body: some View {
        RadialGradient(
            gradient: Gradient(colors: [
                Palette.textPrimary.color.opacity(0.17),
                Palette.textPrimary.color.opacity(0.055),
                Palette.textPrimary.color.opacity(0),
            ]),
            center: .center,
            startRadius: 0,
            endRadius: size / 2
        )
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
