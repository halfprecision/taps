import SwiftUI
import TapsCore

struct ShellHeader<Leading: View, Trailing: View>: View {
    let title: String
    private let leading: Leading
    private let trailing: Trailing

    init(
        title: String,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.leading = leading()
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 8) {
            leading
            Spacer(minLength: 4)
            Text(title)
                .font(TypeToken.body.font.weight(.semibold))
                .foregroundStyle(Palette.textPrimary.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 14)
                .frame(minHeight: 32)
                .background(Palette.control.color, in: Capsule())
                .layoutPriority(1)
            Spacer(minLength: 4)
            trailing
        }
        .padding(.horizontal, Metrics.controlMargin)
    }
}
