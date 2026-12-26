import TapsCore
import SwiftUI

struct EmptyNote: View {
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: 340)
        .padding(.horizontal, Metrics.textMargin)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
