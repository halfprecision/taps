import SwiftUI

enum ActionSurface: Equatable, Sendable {
    case canvas
    case plane
}

enum TextActionRole: Equatable, Sendable {
    case normal
    case destructive

    var foreground: InterfaceForeground {
        self == .destructive ? .danger : .link
    }
}

enum CommitRole: Equatable, Sendable {
    case primary
    case secondary
    case destructive
}

extension PlaceNavigation {
    var actionSurface: ActionSurface {
        surface == .plane ? .plane : .canvas
    }
}

enum FocusRingShape: Equatable, Sendable {
    case row
    case circle
    case capsule
    case field
    case card
}

struct FocusRingModifier: ViewModifier {
    var shape: FocusRingShape = .row

    @Environment(\.style) private var style
    @Environment(\.isFocused) private var isFocused

    func body(content: Content) -> some View {
        content
            .focusEffectDisabled()
            .overlay {
                if isFocused {
                    FocusRing(shape: shape, color: style.link.color)
                }
            }
    }
}

struct ExplicitFocusRingModifier: ViewModifier {
    let isFocused: Bool
    var shape: FocusRingShape = .field

    @Environment(\.style) private var style

    private var showsRing: Bool {
        #if os(macOS)
        return isFocused
        #else
        return false
        #endif
    }

    func body(content: Content) -> some View {
        content
            .focusEffectDisabled()
            .overlay {
                if showsRing {
                    FocusRing(shape: shape, color: style.link.color)
                }
            }
    }
}

private struct FocusRing: View {
    let shape: FocusRingShape
    let color: Color

    var body: some View {
        Group {
            switch shape {
            case .row:
                TokenShape(spec: ContinuousShapeSpec(radius: Radius.row))
                    .stroke(color, lineWidth: GeometryTokens.focusRingWidth)
            case .circle:
                Circle()
                    .stroke(color, lineWidth: GeometryTokens.focusRingWidth)
            case .capsule:
                Capsule()
                    .stroke(color, lineWidth: GeometryTokens.focusRingWidth)
            case .field:
                TokenShape(spec: .field())
                    .stroke(color, lineWidth: GeometryTokens.focusRingWidth)
            case .card:
                TokenShape(spec: .card())
                    .stroke(color, lineWidth: GeometryTokens.focusRingWidth)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    func appFieldFocusRing(
        isFocused: Bool,
        shape: FocusRingShape = .field
    ) -> some View {
        modifier(
            ExplicitFocusRingModifier(
                isFocused: isFocused,
                shape: shape
            )
        )
    }
}

struct PressButtonStyle: ButtonStyle {
    let style: InterfaceStyle
    let reduceMotion: Bool
    var scale: CGFloat = 0.97
    var ringShape: FocusRingShape = .row

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduceMotion && configuration.isPressed ? scale : 1)
            .opacity(reduceMotion && configuration.isPressed ? 0.84 : 1)
            .animation(
                InteractionMotion.animation(for: InteractionMotion.press, reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
            .modifier(FocusRingModifier(shape: ringShape))
    }
}

struct PlainFocusButtonStyle: ButtonStyle {
    var shape: FocusRingShape = .row

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(PlainHoverModifier())
            .modifier(FocusRingModifier(shape: shape))
    }
}

private struct PlainHoverModifier: ViewModifier {
    @Environment(\.style) private var style
    @State private var isHovering = false

    private var supportsHover: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    func body(content: Content) -> some View {
        content
            .background(
                isHovering && supportsHover ? style.selected.color : Color.clear,
                in: TokenShape(spec: ContinuousShapeSpec(radius: Radius.row))
            )
            .onHover { hovering in
                if supportsHover {
                    isHovering = hovering
                }
            }
    }
}

struct RoundAction: View {
    let symbol: IconSymbol
    let label: String
    var surface: ActionSurface = .canvas
    var isEnabled = true
    let action: () -> Void

    @Environment(\.style) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fill: InterfaceSurface {
        surface == .plane ? .group : .field
    }

    private var showsEdge: Bool {
        surface == .plane || style.increasedContrast
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(style.surface(fill).color)
                if showsEdge {
                    Circle()
                        .stroke(style.line.color, lineWidth: style.hairlineWidth)
                }
                Icon(
                    symbol: symbol,
                    size: GeometryTokens.roundIcon,
                    weight: .semibold,
                    scalesWithText: false
                )
                .foregroundStyle(style.ink.color)
            }
            .frame(
                width: GeometryTokens.roundButtonVisible,
                height: GeometryTokens.roundButtonVisible
            )
            .frame(
                width: GeometryTokens.roundButtonTouch,
                height: GeometryTokens.roundButtonTouch
            )
            .contentShape(Circle())
        }
        .buttonStyle(PressButtonStyle(style: style, reduceMotion: reduceMotion, ringShape: .circle))
        .disabled(!isEnabled)
        .accessibilityLabel(label)
    }
}

struct TextAction: View {
    let title: String
    var role: TextActionRole = .normal
    var isEnabled = true
    let action: () -> Void

    @Environment(\.style) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(TypeStyle.title)
                .foregroundStyle(style.foreground(role.foreground).color)
                .padding(.horizontal, Spacing.sm)
                .frame(minWidth: GeometryTokens.minimumTouch, minHeight: GeometryTokens.minimumTouch)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle(style: style, reduceMotion: reduceMotion, ringShape: .capsule))
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.5)
    }
}

struct CommitAction: View {
    let title: String
    var role: CommitRole = .primary
    var isEnabled = true
    var isBusy = false
    var expands = true
    let action: () -> Void

    @Environment(\.style) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fill: StyleChannels {
        guard isEnabled else {
            return style.selected
        }
        switch role {
        case .primary:
            return style.ink
        case .secondary:
            return style.selected
        case .destructive:
            return style.danger
        }
    }

    private var textColor: StyleChannels {
        guard isEnabled else {
            return style.quiet
        }
        switch role {
        case .primary, .destructive:
            return style.canvas
        case .secondary:
            return style.ink
        }
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                Text(title)
                    .font(TypeStyle.title)
                    .foregroundStyle(textColor.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(isBusy ? 0 : 1)
                if isBusy {
                    WorkRing(tint: textColor)
                }
            }
            .padding(.horizontal, Spacing.lg)
            .frame(
                minWidth: role == .primary ? 96 : nil,
                maxWidth: expands ? .infinity : nil,
                minHeight: GeometryTokens.buttonMinimum
            )
            .background(fill.color, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressButtonStyle(style: style, reduceMotion: reduceMotion, ringShape: .capsule))
        .disabled(!isEnabled || isBusy)
        .accessibilityLabel(title)
    }
}

struct HeaderSave: View {
    var isEnabled = true
    var isBusy = false
    let action: () -> Void

    @Environment(\.style) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                Text("Save")
                    .font(TypeStyle.title)
                    .foregroundStyle((isEnabled ? style.canvas : style.quiet).color)
                    .opacity(isBusy ? 0 : 1)
                if isBusy {
                    WorkRing()
                }
            }
            .fixedSize()
            .padding(.horizontal, Spacing.md)
            .frame(minHeight: GeometryTokens.minimumTouch)
            .background((isEnabled && !isBusy ? style.ink : style.selected).color, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressButtonStyle(style: style, reduceMotion: reduceMotion, ringShape: .capsule))
        .disabled(!isEnabled || isBusy)
        .accessibilityLabel("Save")
    }
}

/// The one button at the right end of the message field: send or stop.
struct FieldAction: View {
    let symbol: IconSymbol
    let label: String
    var isEnabled = true
    let action: () -> Void

    @Environment(\.style) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Icon(
                symbol: symbol,
                size: GeometryTokens.roundIcon,
                weight: .semibold,
                scalesWithText: false
            )
            .foregroundStyle((isEnabled ? style.canvas : style.quiet).color)
            .frame(width: GeometryTokens.roundButtonVisible, height: GeometryTokens.roundButtonVisible)
            .background((isEnabled ? style.ink : style.selected).color, in: Circle())
            .frame(width: GeometryTokens.roundButtonTouch, height: GeometryTokens.roundButtonTouch)
            .contentShape(Circle())
        }
        .buttonStyle(PressButtonStyle(style: style, reduceMotion: reduceMotion, ringShape: .circle))
        .disabled(!isEnabled)
        .accessibilityLabel(label)
    }
}

struct GroupToggleStyle: ToggleStyle {
    let style: InterfaceStyle

    func makeBody(configuration: Configuration) -> some View {
        Toggle(isOn: configuration.$isOn) {
            configuration.label
                .font(TypeStyle.body)
                .foregroundStyle(style.ink.color)
        }
        .toggleStyle(SwitchToggleStyle(tint: style.on.color))
        .frame(minHeight: GeometryTokens.rowOneLine)
    }
}

struct RoundMenuLabel: View {
    let symbol: IconSymbol
    let label: String
    var surface: ActionSurface = .canvas

    @Environment(\.style) private var style

    private var fill: InterfaceSurface {
        surface == .plane ? .group : .field
    }

    private var showsEdge: Bool {
        surface == .plane || style.increasedContrast
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(style.surface(fill).color)
            if showsEdge {
                Circle()
                    .stroke(style.line.color, lineWidth: style.hairlineWidth)
            }
            Icon(
                symbol: symbol,
                size: GeometryTokens.roundIcon,
                weight: .semibold,
                scalesWithText: false
            )
            .foregroundStyle(style.ink.color)
        }
        .frame(
            width: GeometryTokens.roundButtonVisible,
            height: GeometryTokens.roundButtonVisible
        )
        .frame(
            width: GeometryTokens.roundButtonTouch,
            height: GeometryTokens.roundButtonTouch
        )
        .contentShape(Circle())
        .accessibilityLabel(label)
    }
}
