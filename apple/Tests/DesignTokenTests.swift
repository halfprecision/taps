import SwiftUI
import Testing
@testable import TapsCore

struct DesignTokenTests {
    @Test func paletteHexValuesAreExact() {
        #expect(Palette.background.hex == 0x000000)
        #expect(Palette.surface.hex == 0x1C1C1C)
        #expect(Palette.surfaceRaised.hex == 0x242424)
        #expect(Palette.userBubble.hex == 0x242424)
        #expect(Palette.selection.hex == 0x2A2A2A)
        #expect(Palette.textPrimary.hex == 0xF0F0F0)
        #expect(Palette.textSecondary.hex == 0x9A9A9A)
        #expect(Palette.textHint.hex == 0x868686)
        #expect(Palette.userBubbleText.hex == 0xFFFFFF)
        #expect(Palette.tabLabelFill.hex == 0xF0F0F0)
        #expect(Palette.tabLabelText.hex == 0x000000)
        #expect(Palette.action.hex == 0x1F6FE0)
        #expect(Palette.attention.hex == 0xE2B15A)
        #expect(Palette.destructive.hex == 0xF0746A)
        #expect(Palette.primaryFill.hex == 0xFFFFFF)
        #expect(Palette.primaryText.hex == 0x000000)
    }

    @Test func colorComponentsMatchHex() {
        let token = Palette.action
        #expect(abs(token.red - Double(0x1F) / 255.0) < 0.000_001)
        #expect(abs(token.green - Double(0x6F) / 255.0) < 0.000_001)
        #expect(abs(token.blue - Double(0xE0) / 255.0) < 0.000_001)
        let custom = ColorToken(hex: 0x112233)
        #expect(abs(custom.red - Double(0x11) / 255.0) < 0.000_001)
        #expect(abs(custom.green - Double(0x22) / 255.0) < 0.000_001)
        #expect(abs(custom.blue - Double(0x33) / 255.0) < 0.000_001)
    }

    @Test func typeTokenDesigns() {
        for token in TypeToken.allCases {
            switch token {
            case .code:
                #expect(token.design == .monospaced)
            default:
                #expect(token.design == .default)
            }
        }
    }

    @Test func glassSurfacesAreTheFiveAllowedPlaces() {
        #expect(GlassSurface.allCases.count == 5)
    }

    @Test func motionTokens() {
        #expect(Motion.pillLeadingEdge == SpringToken(duration: 0.25, bounce: 0))
        #expect(Motion.pillTrailingEdge == SpringToken(duration: 0.34, bounce: 0))
        #expect(Motion.attachMenu == SpringToken(duration: 0.27, bounce: 0.12))
        #expect(Motion.menuToCamera == SpringToken(duration: 0.34, bounce: 0))
        #expect(Motion.cameraOptions == SpringToken(duration: 0.3, bounce: 0.2))
        #expect(Motion.cameraOptionsClose == SpringToken(duration: 0.2, bounce: 0))
        #expect(Motion.sheet == SpringToken(duration: 0.38, bounce: 0))
        #expect(Motion.sheetAfterFlick == SpringToken(duration: 0.38, bounce: 0.15))
        #expect(Motion.tabSettle == SpringToken(duration: 0.32, bounce: 0))
        #expect(Motion.tabLabelVisible == .seconds(1))
        #expect(Motion.pillLeadingEdge.animation(reduceMotion: true) == nil)
        #expect(Motion.pillLeadingEdge.animation(reduceMotion: false) != nil)
        let custom = SpringToken(duration: 0.3, bounce: 0.2)
        #expect(custom.duration == 0.3)
        #expect(custom.bounce == 0.2)
        #expect(custom.animation(reduceMotion: true) == nil)
        #expect(custom.animation(reduceMotion: false) != nil)
    }

    @Test func metricsValues() {
        #expect(Metrics.textMargin == 20)
        #expect(Metrics.controlMargin == 16)
        #expect(Metrics.roundButton == 44)
        #expect(Metrics.tabSpacing == 80)
        #expect(Metrics.tabPillWidth == 68)
        #expect(Metrics.tabPillHeight == 44)
        #expect(Metrics.tabLabelHeight == 32)
        #expect(Metrics.tabPageOverscroll == 44)
        #expect(Metrics.messageFieldHeight == 56)
        #expect(Metrics.messageFieldMaxHeight == 150)
        #expect(Metrics.attachMenuWidth == 280)
        #expect(Metrics.attachMenuHeight == 296)
        #expect(Metrics.attachMenuRadius == 48)
        #expect(Metrics.mediaPanelInset == 12)
        #expect(Metrics.mediaPanelHeight == 504)
        #expect(Metrics.mediaPanelRadius == 56)
        #expect(Metrics.decisionHeight == 84)
        #expect(Metrics.decisionRadius == 28)
        #expect(Metrics.decisionButtonHeight == 36)
        #expect(Metrics.cardInset == 8)
        #expect(Metrics.cardHeight == 402)
        #expect(Metrics.cardRadius == 48)
        #expect(Metrics.userBubbleRadius == 24)
        #expect(Metrics.columnWidthPad == 700)
        #expect(Metrics.columnWidthMac == 640)
        #expect(Metrics.longAnswerLineHeight == 1.47)
    }

    @Test func appSectionOrderAndTitles() {
        #expect(AppSection.allCases.map(\.rawValue) == ["chat", "tasks", "pages", "connectors"])
        #expect(AppSection.allCases.map(\.title) == ["Chat", "Tasks", "Pages", "Connectors"])
        #expect(AppSection.allCases.map(\.index) == [0, 1, 2, 3])
        #expect(AppSection.chat.index == 0)
        #expect(AppSection.tasks.index == 1)
        #expect(AppSection.pages.index == 2)
        #expect(AppSection.connectors.index == 3)
    }
}
