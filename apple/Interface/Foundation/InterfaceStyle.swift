import CoreGraphics
import Foundation
import SwiftUI

struct StyleChannels: Equatable, Hashable, Sendable {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init(red: UInt8, green: UInt8, blue: UInt8, alpha: Double = 1) {
        self.red = Double(red) / 255
        self.green = Double(green) / 255
        self.blue = Double(blue) / 255
        self.alpha = alpha
    }

    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            red: UInt8((hex >> 16) & 0xFF),
            green: UInt8((hex >> 8) & 0xFF),
            blue: UInt8(hex & 0xFF),
            alpha: alpha
        )
    }

    func composited(over background: StyleChannels) -> StyleChannels {
        guard alpha < 1 else {
            return self
        }
        let inverse = 1 - alpha
        return StyleChannels(
            red: red * alpha + background.red * inverse,
            green: green * alpha + background.green * inverse,
            blue: blue * alpha + background.blue * inverse,
            alpha: 1
        )
    }
}

enum InterfaceColorScheme: String, CaseIterable, Equatable, Sendable {
    case dark
    case light
}

enum AppearanceChoice: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
    case system
    case light
    case dark

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .system:
            return "System"
        case .light:
            return "Light"
        case .dark:
            return "Dark"
        }
    }

    var preferredScheme: InterfaceColorScheme? {
        switch self {
        case .system:
            return nil
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }
}

struct PairedColor: Equatable, Hashable, Sendable {
    let dark: StyleChannels
    let light: StyleChannels

    init(dark: StyleChannels, light: StyleChannels) {
        self.dark = dark
        self.light = light
    }

    init(dark: UInt32, light: UInt32, alpha: Double = 1) {
        self.dark = StyleChannels(hex: dark, alpha: alpha)
        self.light = StyleChannels(hex: light, alpha: alpha)
    }

    func color(for scheme: InterfaceColorScheme) -> StyleChannels {
        switch scheme {
        case .dark:
            return dark
        case .light:
            return light
        }
    }
}

enum InterfaceSurface: String, CaseIterable, Equatable, Sendable, Codable {
    case canvas
    case plane
    case group
    case field
    case selected
}

enum InterfaceForeground: String, CaseIterable, Equatable, Sendable, Codable {
    case ink
    case quiet
    case link
    case waiting
    case danger
}

enum InterfaceTokens {
    static let canvas = PairedColor(dark: 0x000000, light: 0xFFFFFF)
    static let plane = PairedColor(dark: 0x151517, light: 0xF5F5F7)
    static let group = PairedColor(dark: 0x212124, light: 0xFFFFFF)
    static let field = PairedColor(dark: 0x212124, light: 0xECECF0)
    static let selected = PairedColor(dark: 0x303034, light: 0xD9D9DF)

    static let ink = PairedColor(dark: 0xF5F5F7, light: 0x19191B)
    static let quiet = PairedColor(dark: 0xB8B8C0, light: 0x55555D)
    static let link = PairedColor(dark: 0x79B8FF, light: 0x004FAE)
    static let waiting = PairedColor(dark: 0xFFC461, light: 0x804900)
    static let danger = PairedColor(dark: 0xFF918B, light: 0xAD1D2E)
    static let on = PairedColor(dark: 0x1F6FE0, light: 0x1F6FE0)

    static let line = PairedColor(
        dark: StyleChannels(hex: 0xF5F5F7, alpha: 0.14),
        light: StyleChannels(hex: 0x19191B, alpha: 0.14)
    )
    static let scrim = PairedColor(
        dark: StyleChannels(hex: 0x000000, alpha: 0.45),
        light: StyleChannels(hex: 0x000000, alpha: 0.25)
    )

    static let logoBackground = StyleChannels(hex: 0xF6F6F6)
    static let logoInk = StyleChannels(hex: 0x19191B)
    static let logoQuiet = StyleChannels(hex: 0x55555D)
    static let knob = StyleChannels(hex: 0xFFFFFF)
    static let scrimBlack = StyleChannels(hex: 0x000000)

    static func pair(for surface: InterfaceSurface) -> PairedColor {
        switch surface {
        case .canvas:
            return canvas
        case .plane:
            return plane
        case .group:
            return group
        case .field:
            return field
        case .selected:
            return selected
        }
    }

    static func pair(for foreground: InterfaceForeground) -> PairedColor {
        switch foreground {
        case .ink:
            return ink
        case .quiet:
            return quiet
        case .link:
            return link
        case .waiting:
            return waiting
        case .danger:
            return danger
        }
    }
}

struct InterfaceStyle: Equatable, Sendable {
    let scheme: InterfaceColorScheme
    let increasedContrast: Bool
    let displayScale: Double

    init(
        scheme: InterfaceColorScheme,
        increasedContrast: Bool = false,
        displayScale: Double = 2
    ) {
        self.scheme = scheme
        self.increasedContrast = increasedContrast
        self.displayScale = max(1, displayScale)
    }

    var canvas: StyleChannels {
        InterfaceTokens.canvas.color(for: scheme)
    }

    var plane: StyleChannels {
        InterfaceTokens.plane.color(for: scheme)
    }

    var group: StyleChannels {
        InterfaceTokens.group.color(for: scheme)
    }

    var field: StyleChannels {
        InterfaceTokens.field.color(for: scheme)
    }

    var selected: StyleChannels {
        InterfaceTokens.selected.color(for: scheme)
    }

    var ink: StyleChannels {
        InterfaceTokens.ink.color(for: scheme)
    }

    var quiet: StyleChannels {
        if increasedContrast {
            return ink
        }
        return InterfaceTokens.quiet.color(for: scheme)
    }

    var quietBeforeContrast: StyleChannels {
        InterfaceTokens.quiet.color(for: scheme)
    }

    var link: StyleChannels {
        InterfaceTokens.link.color(for: scheme)
    }

    var waiting: StyleChannels {
        InterfaceTokens.waiting.color(for: scheme)
    }

    var danger: StyleChannels {
        InterfaceTokens.danger.color(for: scheme)
    }

    var on: StyleChannels {
        InterfaceTokens.on.color(for: scheme)
    }

    var line: StyleChannels {
        if increasedContrast {
            return quietBeforeContrast
        }
        return InterfaceTokens.line.color(for: scheme)
    }

    var scrim: StyleChannels {
        InterfaceTokens.scrim.color(for: scheme)
    }

    var logoBackground: StyleChannels {
        InterfaceTokens.logoBackground
    }

    var logoInk: StyleChannels {
        InterfaceTokens.logoInk
    }

    var logoQuiet: StyleChannels {
        InterfaceTokens.logoQuiet
    }

    var knob: StyleChannels {
        InterfaceTokens.knob
    }

    var hairlineWidth: Double {
        1 / displayScale
    }

    func hairlineWidth(displayScale: Double) -> Double {
        1 / max(1, displayScale)
    }

    func surface(_ surface: InterfaceSurface) -> StyleChannels {
        InterfaceTokens.pair(for: surface).color(for: scheme)
    }

    func foreground(_ foreground: InterfaceForeground) -> StyleChannels {
        if foreground == .quiet && increasedContrast {
            return ink
        }
        return InterfaceTokens.pair(for: foreground).color(for: scheme)
    }

    static func linearized(_ channel: Double) -> Double {
        if channel <= 0.04045 {
            return channel / 12.92
        }
        return pow((channel + 0.055) / 1.055, 2.4)
    }

    static func relativeLuminance(_ color: StyleChannels) -> Double {
        0.2126 * linearized(color.red)
            + 0.7152 * linearized(color.green)
            + 0.0722 * linearized(color.blue)
    }

    static func contrastRatio(
        _ first: StyleChannels,
        _ second: StyleChannels
    ) -> Double {
        let firstColor = first.alpha < 1 ? first.composited(over: second) : first
        let secondColor = second.alpha < 1 ? second.composited(over: first) : second
        let firstLuminance = relativeLuminance(firstColor)
        let secondLuminance = relativeLuminance(secondColor)
        let lighter = max(firstLuminance, secondLuminance)
        let darker = min(firstLuminance, secondLuminance)
        return (lighter + 0.05) / (darker + 0.05)
    }
}

enum FlickPalette {
    private static let honeyStops = [
        StyleChannels(hex: 0xFFF394),
        StyleChannels(hex: 0xFFCF33),
        StyleChannels(hex: 0xFFAB0C),
        StyleChannels(hex: 0xF57B0B),
    ]
    private static let sorbetStops = [
        StyleChannels(hex: 0xFFAF92),
        StyleChannels(hex: 0xFF735A),
        StyleChannels(hex: 0xFA493B),
        StyleChannels(hex: 0xCE3228),
    ]
    private static let petalStops = [
        StyleChannels(hex: 0xFFE0F4),
        StyleChannels(hex: 0xFFADD6),
        StyleChannels(hex: 0xFA80B3),
        StyleChannels(hex: 0xE4538E),
    ]
    private static let irisStops = [
        StyleChannels(hex: 0xDECEFF),
        StyleChannels(hex: 0xC6A9FF),
        StyleChannels(hex: 0xA88AFF),
        StyleChannels(hex: 0x916BE3),
    ]
    private static let lagoonStops = [
        StyleChannels(hex: 0x89CEFF),
        StyleChannels(hex: 0x4C8AFF),
        StyleChannels(hex: 0x255CE9),
        StyleChannels(hex: 0x203EC0),
    ]
    private static let poolStops = [
        StyleChannels(hex: 0xADFFF2),
        StyleChannels(hex: 0x52E5D4),
        StyleChannels(hex: 0x10CEBF),
        StyleChannels(hex: 0x00A593),
    ]
    private static let fernStops = [
        StyleChannels(hex: 0xC1FFBB),
        StyleChannels(hex: 0x65EC99),
        StyleChannels(hex: 0x36CF80),
        StyleChannels(hex: 0x1CA57A),
    ]
    private static let inkStops = [
        StyleChannels(hex: 0x515155),
        StyleChannels(hex: 0x26262B),
        StyleChannels(hex: 0x15151B),
        StyleChannels(hex: 0x0C0C10),
    ]
    private static let milkStops = [
        StyleChannels(hex: 0xFFFFFF),
        StyleChannels(hex: 0xFFFDF4),
        StyleChannels(hex: 0xFFF4D8),
        StyleChannels(hex: 0xE3CDA9),
    ]

    static let rim = PairedColor(
        dark: StyleChannels(hex: 0xFFFFFF, alpha: 0.16),
        light: StyleChannels(hex: 0xFFFFFF, alpha: 0.25)
    )
    static let fiberLight = PairedColor(
        dark: StyleChannels(hex: 0xFFFFFF, alpha: 0.16),
        light: StyleChannels(hex: 0xFFFFFF, alpha: 0.32)
    )
    static let fiberDark = PairedColor(
        dark: StyleChannels(hex: 0x000000, alpha: 0.34),
        light: StyleChannels(hex: 0x000000, alpha: 0.2)
    )
    static let eyeShade = PairedColor(
        dark: StyleChannels(hex: 0x0C091E, alpha: 0.4),
        light: StyleChannels(hex: 0x0C091E, alpha: 0.4)
    )
    static let tile = PairedColor(dark: 0x242326, light: 0xE6DCFC)

    static func stops(for color: FlickColor, scheme: InterfaceColorScheme) -> [StyleChannels] {
        switch color {
        case .honey:
            return honeyStops
        case .sorbet:
            return sorbetStops
        case .petal:
            return petalStops
        case .iris:
            return irisStops
        case .lagoon:
            return lagoonStops
        case .pool:
            return poolStops
        case .fern:
            return fernStops
        case .ink:
            return scheme == .dark ? milkStops : inkStops
        }
    }

    static func bodyFill(for color: FlickColor, scheme: InterfaceColorScheme) -> StyleChannels {
        stops(for: color, scheme: scheme)[2]
    }

    static func eye(for color: FlickColor, scheme: InterfaceColorScheme) -> StyleChannels {
        switch color {
        case .honey:
            return StyleChannels(hex: 0x261C16)
        case .sorbet:
            return StyleChannels(hex: 0x331D18)
        case .petal:
            return StyleChannels(hex: 0x38192B)
        case .iris:
            return StyleChannels(hex: 0x291845)
        case .lagoon:
            return StyleChannels(hex: 0xFFFFFF)
        case .pool:
            return StyleChannels(hex: 0x142E32)
        case .fern:
            return StyleChannels(hex: 0x102E25)
        case .ink:
            return scheme == .dark
                ? StyleChannels(hex: 0x211E24)
                : StyleChannels(hex: 0xFFFAF2)
        }
    }

    static func accessory(for color: FlickColor, scheme: InterfaceColorScheme) -> StyleChannels {
        if color == .ink {
            return scheme == .dark
                ? StyleChannels(hex: 0xEF7F42)
                : StyleChannels(hex: 0xE4D8FF)
        }
        return StyleChannels(hex: 0xFFF9E6)
    }
}


extension StyleChannels {
    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }
}

extension InterfaceColorScheme {
    init(_ scheme: ColorScheme) {
        self = scheme == .dark ? .dark : .light
    }
}

extension InterfaceStyle {
    init(
        colorScheme: ColorScheme,
        contrast: ColorSchemeContrast,
        displayScale: CGFloat
    ) {
        self.init(
            scheme: InterfaceColorScheme(colorScheme),
            increasedContrast: contrast == .increased,
            displayScale: Double(displayScale)
        )
    }
}

private struct InterfaceStyleKey: EnvironmentKey {
    static let defaultValue = InterfaceStyle(scheme: .light)
}

extension EnvironmentValues {
    var style: InterfaceStyle {
        get { self[InterfaceStyleKey.self] }
        set { self[InterfaceStyleKey.self] = newValue }
    }
}

extension View {
    func interfaceStyle(_ style: InterfaceStyle) -> some View {
        environment(\.style, style)
    }
}


extension StyleChannels {
    func applyFill(to context: CGContext) {
        context.setFillColor(
            red: red,
            green: green,
            blue: blue,
            alpha: alpha
        )
    }

    func applyStroke(to context: CGContext, alpha override: Double? = nil) {
        context.setStrokeColor(
            red: red,
            green: green,
            blue: blue,
            alpha: override ?? alpha
        )
    }
}
