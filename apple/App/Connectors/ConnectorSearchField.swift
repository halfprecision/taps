import TapsCore
import SwiftUI

struct ConnectorSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(Palette.textSecondary.color)
            TextField(
                "Search connectors",
                text: $text,
                prompt: Text("Search connectors")
                    .foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.body.font)
            .foregroundStyle(Palette.textPrimary.color)
            .tint(Palette.action.color)
            .textFieldStyle(.plain)
            .accessibilityLabel("Search connectors")
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
        .tapsGlass(.connectorSearch, cornerRadius: 24)
    }
}

struct ConnectorLogoTile: View {
    let imageName: String?
    let name: String?
    let size: CGFloat
    let imageSize: CGFloat
    let cornerRadius: CGFloat

    init(
        imageName: String?,
        name: String? = nil,
        size: CGFloat = 44,
        imageSize: CGFloat = 26,
        cornerRadius: CGFloat = 12
    ) {
        self.imageName = imageName
        self.name = name
        self.size = size
        self.imageSize = imageSize
        self.cornerRadius = cornerRadius
    }

    private var initial: String {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else {
            return "?"
        }
        return String(first).uppercased()
    }

    var body: some View {
        Group {
            if let imageName {
                Image(imageName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: imageSize, height: imageSize)
            } else {
                Text(initial)
                    .font(.system(size: imageSize * 0.55, weight: .semibold))
                    .foregroundStyle(Palette.primaryText.color)
                    .frame(width: imageSize, height: imageSize)
            }
        }
        .frame(width: size, height: size)
        .background(
            Palette.logoTile.color,
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        )
        .accessibilityHidden(true)
    }
}
