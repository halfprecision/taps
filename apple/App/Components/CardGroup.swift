import TapsCore
import SwiftUI

struct CardGroup<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surfaceRaised.color, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

struct CardSeparator: View {
    var body: some View {
        Rectangle()
            .fill(Palette.selection.color)
            .frame(height: 1)
    }
}
