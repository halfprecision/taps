import SwiftUI

struct RowLabel: View {
    let title: String
    var second: String? = nil
    var time: String? = nil
    var icon: IconSymbol? = nil
    var showsArrow = false
    var waitingDot = false

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .center, spacing: GeometryTokens.iconToText) {
            if let icon {
                ZStack(alignment: .topTrailing) {
                    Icon(symbol: icon, size: GeometryTokens.rowIconSize)
                        .foregroundStyle(style.quiet.color)
                    if waitingDot {
                        Circle()
                            .fill(style.waiting.color)
                            .frame(
                                width: GeometryTokens.tabDot,
                                height: GeometryTokens.tabDot
                            )
                            .offset(x: 4, y: -3)
                    }
                }
                .frame(minWidth: GeometryTokens.rowIconSlot, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: GeometryTokens.titleToSecond) {
                Text(title)
                    .font(TypeStyle.body)
                    .foregroundStyle(style.ink.color)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.leading)
                if let second, !second.isEmpty {
                    Text(second)
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: Spacing.xs)
            if let time, !time.isEmpty {
                Text(time)
                    .font(TypeStyle.fixedDigits(TypeStyle.meta))
                    .foregroundStyle(style.quiet.color)
                    .lineLimit(1)
            }
            if showsArrow {
                Icon(
                    symbol: .forward,
                    size: GeometryTokens.arrowIcon,
                    weight: .semibold,
                    scalesWithText: false
                )
                .foregroundStyle(style.quiet.color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct DisclosureChevron: View {
    let isExpanded: Bool

    @Environment(\.style) private var style
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        Icon(
            symbol: .forward,
            size: GeometryTokens.arrowIcon,
            weight: .semibold,
            scalesWithText: false
        )
        .rotationEffect(
            .degrees(
                isExpanded
                    ? (layoutDirection == .rightToLeft ? -90 : 90)
                    : 0
            )
        )
        .foregroundStyle(style.quiet.color)
    }
}

struct GroupLabel: View {
    let title: String

    @Environment(\.style) private var style

    var body: some View {
        Text(title)
            .font(TypeStyle.label)
            .foregroundStyle(style.quiet.color)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, GeometryTokens.groupLabelTop)
            .padding(.bottom, GeometryTokens.groupLabelBottom)
            .accessibilityAddTraits(.isHeader)
    }
}

struct SettingsGroup<Content: View>: View {
    let content: () -> Content

    @Environment(\.style) private var style

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        VStack(spacing: 0) {
            content()
        }
        .background(style.group.color, in: TokenShape(spec: .card()))
        .overlay {
            if style.increasedContrast {
                TokenShape(spec: .card())
                    .stroke(style.line.color, lineWidth: style.hairlineWidth)
            }
        }
    }
}

struct SettingsRow<Content: View>: View {
    var showsDivider = false
    var dividerLeading: CGFloat = GeometryTokens.rowFlatTextStart
    let content: () -> Content

    @Environment(\.style) private var style
    @State private var isHovering = false

    init(
        showsDivider: Bool = false,
        dividerLeading: CGFloat = GeometryTokens.rowFlatTextStart,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.showsDivider = showsDivider
        self.dividerLeading = dividerLeading
        self.content = content
    }

    private var supportsHover: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    var body: some View {
        content()
            .padding(.horizontal, Spacing.md)
            .background(
                isHovering && supportsHover ? style.selected.color : Color.clear
            )
            .onHover { hovering in
                if supportsHover {
                    isHovering = hovering
                }
            }
            .overlay(alignment: .bottom) {
                if showsDivider {
                    Rectangle()
                        .fill(style.line.color)
                        .frame(height: style.hairlineWidth)
                        .padding(.leading, max(0, dividerLeading - Spacing.md))
                }
            }
    }
}

struct BrowseButtonStyle: ButtonStyle {
    let style: InterfaceStyle
    let reduceMotion: Bool
    let isHovered: Bool
    let shape: ContinuousShapeSpec

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                isHovered || configuration.isPressed
                    ? style.selected.color
                    : Color.clear,
                in: TokenShape(spec: shape)
            )
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.985 : 1)
            .animation(
                InteractionMotion.animation(for: InteractionMotion.press, reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
            .modifier(FocusRingModifier(shape: .row))
    }
}

struct BrowseRow<Content: View>: View {
    var twoLines = false
    var showsArrow = false
    let action: () -> Void
    let content: () -> Content

    @Environment(\.style) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    init(
        twoLines: Bool = false,
        showsArrow: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.twoLines = twoLines
        self.showsArrow = showsArrow
        self.action = action
        self.content = content
    }

    private var minimumHeight: CGFloat {
        #if os(macOS)
        return twoLines ? 56 : GeometryTokens.macRowHeight
        #else
        return twoLines ? GeometryTokens.rowTwoLines : GeometryTokens.rowOneLine
        #endif
    }

    var body: some View {
        Button(action: action) {
            content()
                .frame(maxWidth: .infinity, minHeight: minimumHeight, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(
            BrowseButtonStyle(
                style: style,
                reduceMotion: reduceMotion,
                isHovered: isHovering,
                shape: ContinuousShapeSpec(radius: Radius.row)
            )
        )
        .onHover { hovering in
            isHovering = hovering
        }
    }
}
