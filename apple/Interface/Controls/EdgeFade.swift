import SwiftUI

enum EdgeFadeSide: Equatable, Sendable {
    case top
    case bottom
}

struct EdgeFade: View {
    let side: EdgeFadeSide
    let surface: InterfaceSurface

    @Environment(\.style) private var style

    private var height: CGFloat {
        side == .top
            ? GeometryTokens.headerFadeHeight
            : GeometryTokens.bottomFadeHeight
    }

    private var colors: [Color] {
        let base = style.surface(surface).color
        switch side {
        case .top:
            return [base, base.opacity(0)]
        case .bottom:
            return [base.opacity(0), base]
        }
    }

    var body: some View {
        LinearGradient(
            colors: colors,
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
