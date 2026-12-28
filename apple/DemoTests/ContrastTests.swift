import Foundation
import Testing

@Suite("Contrast and tokens")
@MainActor
struct ContrastTests {
    private func linear(_ channel: Double) -> Double {
        channel <= 0.04045
            ? channel / 12.92
            : pow((channel + 0.055) / 1.055, 2.4)
    }

    private func luminance(_ color: StyleChannels) -> Double {
        0.2126 * linear(color.red)
            + 0.7152 * linear(color.green)
            + 0.0722 * linear(color.blue)
    }

    private func ratio(_ first: StyleChannels, _ second: StyleChannels) -> Double {
        let a = luminance(first)
        let b = luminance(second)
        let lighter = max(a, b)
        let darker = min(a, b)
        return (lighter + 0.05) / (darker + 0.05)
    }

    @Test func pairedTokensHaveBothModes() {
        let pairs: [PairedColor] = [
            InterfaceTokens.canvas,
            InterfaceTokens.plane,
            InterfaceTokens.group,
            InterfaceTokens.field,
            InterfaceTokens.selected,
            InterfaceTokens.ink,
            InterfaceTokens.quiet,
            InterfaceTokens.link,
            InterfaceTokens.waiting,
            InterfaceTokens.danger,
            InterfaceTokens.on,
        ]
        for pair in pairs {
            #expect(pair.dark.alpha > 0)
            #expect(pair.light.alpha > 0)
        }
        #expect(InterfaceTokens.canvas.dark.alpha == 1)
        #expect(InterfaceTokens.group.dark == InterfaceTokens.field.dark)
        #expect(InterfaceTokens.group.light != InterfaceTokens.field.light)
        #expect(InterfaceTokens.on.dark == InterfaceTokens.on.light)
        #expect(InterfaceTokens.ink.dark != InterfaceTokens.ink.light)
        #expect(InterfaceTokens.selected.dark != InterfaceTokens.plane.dark)
        let logo = InterfaceTokens.logoBackground
        #expect(abs(logo.red - 246.0 / 255.0) < 0.0001)
        #expect(abs(logo.green - 246.0 / 255.0) < 0.0001)
        #expect(abs(logo.blue - 246.0 / 255.0) < 0.0001)
        #expect(InterfaceTokens.knob.red == 1)
        #expect(InterfaceTokens.knob.green == 1)
        #expect(InterfaceTokens.knob.blue == 1)
        #expect(InterfaceTokens.scrimBlack.red == 0)
        #expect(InterfaceTokens.scrim.dark.alpha == 0.45)
        #expect(InterfaceTokens.scrim.light.alpha == 0.25)
    }

    @Test func everyTextPairReachesFourPointFive() {
        var lowest = Double.greatestFiniteMagnitude
        var lowestDescription = ""
        for surface in InterfaceSurface.allCases {
            for foreground in InterfaceForeground.allCases {
                for scheme in InterfaceColorScheme.allCases {
                    let background = InterfaceTokens.pair(for: surface).color(for: scheme)
                    let text = InterfaceTokens.pair(for: foreground).color(for: scheme)
                    let value = ratio(text, background)
                    let style = InterfaceStyle(scheme: scheme)
                    let styleValue = InterfaceStyle.contrastRatio(
                        style.foreground(foreground),
                        style.surface(surface)
                    )
                    #expect(abs(value - styleValue) < 0.0000001)
                    #expect(value >= 4.5)
                    if value < lowest {
                        lowest = value
                        lowestDescription = "\(foreground.rawValue)/\(surface.rawValue)/\(scheme.rawValue)"
                    }
                }
            }
        }
        #expect(lowestDescription == "danger/selected/light")
        #expect(abs(lowest - 4.9936) < 0.001)
    }

    @Test func checkedMinimumsAndOtherPairs() {
        let light = InterfaceStyle(scheme: .light)
        let dark = InterfaceStyle(scheme: .dark)
        let dangerOnSelected = ratio(light.danger, light.selected)
        #expect(abs(dangerOnSelected - 4.9936) < 0.001)
        let onDarkGroup = ratio(dark.on, dark.group)
        #expect(abs(onDarkGroup - 3.3712) < 0.001)
        #expect(onDarkGroup >= 3)
        #expect(ratio(light.on, light.group) >= 3)
        #expect(abs(ratio(light.on, light.group) - 4.7636) < 0.001)
        #expect(abs(ratio(dark.knob, dark.on) - 4.7636) < 0.001)
        #expect(ratio(light.knob, light.on) >= 3)
        #expect(ratio(light.canvas, light.ink) >= 4.5)
        #expect(ratio(dark.canvas, dark.ink) >= 4.5)
        #expect(ratio(dark.canvas, dark.danger) >= 4.5)
        #expect(ratio(light.canvas, light.danger) >= 4.5)
        #expect(abs(ratio(dark.canvas, dark.ink) - 19.29) < 0.01)
        #expect(abs(ratio(light.canvas, light.ink) - 17.56) < 0.01)
        #expect(ratio(dark.quiet, dark.field) >= 4.5)
    }

    @Test func increasedContrastSubstitutions() {
        for scheme in InterfaceColorScheme.allCases {
            let normal = InterfaceStyle(scheme: scheme, increasedContrast: false)
            let increased = InterfaceStyle(scheme: scheme, increasedContrast: true)
            #expect(normal.quiet == normal.quietBeforeContrast)
            #expect(increased.quiet == increased.ink)
            #expect(increased.quiet != normal.quiet)
            #expect(increased.line == normal.quietBeforeContrast)
            #expect(increased.line.alpha == 1)
            #expect(normal.line.alpha == 0.14)
            #expect(normal.line.red == normal.ink.red)
            #expect(normal.line.green == normal.ink.green)
            #expect(normal.line.blue == normal.ink.blue)
            #expect(normal.scrim == increased.scrim)
            #expect(normal.field == increased.field)
            #expect(normal.ink == increased.ink)
            #expect(normal.foreground(.quiet) != increased.foreground(.quiet))
            #expect(increased.foreground(.quiet) == increased.ink)
            let increasedLineContrast: Double = InterfaceStyle.contrastRatio(
                increased.line,
                increased.canvas
            )
            #expect(increasedLineContrast >= 4.5)
        }
    }

    @Test func everyUsedPairInBothModesAndContrast() {
        for scheme in InterfaceColorScheme.allCases {
            for increased in [false, true] {
                let style = InterfaceStyle(
                    scheme: scheme,
                    increasedContrast: increased
                )
                for surface in InterfaceSurface.allCases {
                    let background = style.surface(surface)
                    for foreground in InterfaceForeground.allCases {
                        let value = InterfaceStyle.contrastRatio(
                            style.foreground(foreground),
                            background
                        )
                        #expect(value >= 4.5)
                    }
                    if increased {
                        #expect(InterfaceStyle.contrastRatio(style.line, background) >= 4.5)
                    }
                }
                #expect(InterfaceStyle.contrastRatio(style.canvas, style.ink) >= 4.5)
                #expect(InterfaceStyle.contrastRatio(style.canvas, style.danger) >= 4.5)
                #expect(InterfaceStyle.contrastRatio(style.on, style.group) >= 3)
                #expect(InterfaceStyle.contrastRatio(style.on, style.field) >= 3)
                #expect(InterfaceStyle.contrastRatio(style.knob, style.on) >= 3)
                #expect(InterfaceStyle.contrastRatio(style.logoInk, style.logoBackground) >= 4.5)
                #expect(InterfaceStyle.contrastRatio(style.logoQuiet, style.logoBackground) >= 4.5)
                if increased {
                    #expect(style.foreground(.quiet) == style.ink)
                    #expect(style.line == style.quietBeforeContrast)
                } else {
                    #expect(style.foreground(.quiet) == style.quietBeforeContrast)
                }
                for color in FlickColor.allCases {
                    let eye = FlickPalette.eye(for: color, scheme: scheme)
                    let body = FlickPalette.bodyFill(for: color, scheme: scheme)
                    #expect(InterfaceStyle.contrastRatio(eye, body) >= 3)
                }
            }
        }
    }

    @Test func hairlinesUseDisplayScale() {
        let style = InterfaceStyle(scheme: .dark, displayScale: 3)
        #expect(abs(style.hairlineWidth - 1.0 / 3.0) < 0.0001)
        #expect(abs(style.hairlineWidth(displayScale: 2) - 0.5) < 0.0001)
        #expect(abs(style.hairlineWidth(displayScale: 0) - 1) < 0.0001)
        let appearance = AppearanceChoice.allCases
        #expect(appearance.map(\.title) == ["System", "Light", "Dark"])
        #expect(AppearanceChoice.system.preferredScheme == nil)
        #expect(AppearanceChoice.light.preferredScheme == .light)
        #expect(AppearanceChoice.dark.preferredScheme == .dark)
    }
}
