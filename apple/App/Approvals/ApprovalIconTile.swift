import SwiftUI
import TapsCore

struct ApprovalIconTile: View {
    let approval: Approval
    let size: CGFloat
    let imageSize: CGFloat
    let cornerRadius: CGFloat

    init(
        approval: Approval,
        size: CGFloat = 44,
        imageSize: CGFloat = 26,
        cornerRadius: CGFloat = 12
    ) {
        self.approval = approval
        self.size = size
        self.imageSize = imageSize
        self.cornerRadius = cornerRadius
    }

    var body: some View {
        if approval.imageName == nil && approval.kind == .choice && approval.connectorId == nil && approval.connectorName == nil {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Palette.logoTile.color)
                .frame(width: size, height: size)
                .overlay {
                    Image(systemName: "hand.raised")
                        .font(.system(size: imageSize * 0.9, weight: .semibold))
                        .foregroundStyle(Palette.surface.color)
                }
                .accessibilityHidden(true)
        } else {
            ConnectorLogoTile(
                imageName: approval.imageName,
                size: size,
                imageSize: imageSize,
                cornerRadius: cornerRadius
            )
        }
    }
}
