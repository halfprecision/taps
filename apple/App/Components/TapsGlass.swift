import TapsCore
import SwiftUI

private struct TapsGlassModifier: ViewModifier {
    let surface: GlassSurface
    let cornerRadius: CGFloat

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        Group {
            switch surface {
            case .headerBlur:
                header(content)
            case .phoneSidebar:
                sidebar(content)
            case .connectorSearch, .searchAndSettings:
                glass(content, fallback: Palette.surface.color)
            case .attachMenu:
                glass(content, fallback: Palette.surfaceRaised.color)
            }
        }
    }

    @ViewBuilder
    private func header(_ content: Content) -> some View {
        if reduceTransparency {
            content.background(Palette.background.color)
        } else {
            content
                .background {
                    Rectangle()
                        .fill(.ultraThinMaterial)
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: Palette.background.color, location: 0),
                                    .init(color: Palette.background.color, location: 0.55),
                                    .init(color: Palette.background.color.opacity(0), location: 1),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func sidebar(_ content: Content) -> some View {
        if reduceTransparency {
            content.background(Palette.surface.color.ignoresSafeArea())
        } else {
            content
                .background {
                    ZStack {
                        Rectangle().fill(.ultraThinMaterial)
                        Palette.background.color.opacity(0.45)
                    }
                    .ignoresSafeArea()
                }
        }
    }

    @ViewBuilder
    private func glass(_ content: Content, fallback: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            content.background(fallback, in: shape)
        } else {
            content.glassEffect(.regular, in: shape)
        }
    }
}

extension View {
    func tapsGlass(_ surface: GlassSurface, cornerRadius: CGFloat) -> some View {
        modifier(TapsGlassModifier(surface: surface, cornerRadius: cornerRadius))
    }
}
