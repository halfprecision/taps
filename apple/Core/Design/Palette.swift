import SwiftUI

public struct ColorToken: Hashable, Sendable {
    public let hex: UInt32

    public init(hex: UInt32) {
        self.hex = hex
    }

    public var red: Double {
        Double((hex >> 16) & 0xFF) / 255.0
    }

    public var green: Double {
        Double((hex >> 8) & 0xFF) / 255.0
    }

    public var blue: Double {
        Double(hex & 0xFF) / 255.0
    }

    public var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: 1)
    }
}

public enum Palette: Sendable {
    public static let background = ColorToken(hex: 0x000000)
    public static let surface = ColorToken(hex: 0x1C1C1C)
    public static let surfaceRaised = ColorToken(hex: 0x242424)
    public static let userBubble = ColorToken(hex: 0x242424)
    /// The active tab pill and the selected row.
    public static let selection = ColorToken(hex: 0x2A2A2A)
    public static let textPrimary = ColorToken(hex: 0xF0F0F0)
    public static let textSecondary = ColorToken(hex: 0x9A9A9A)
    public static let textHint = ColorToken(hex: 0x868686)
    public static let userBubbleText = ColorToken(hex: 0xFFFFFF)
    public static let tabLabelFill = ColorToken(hex: 0xF0F0F0)
    public static let tabLabelText = ColorToken(hex: 0x000000)
    /// New, and the action that says yes.
    public static let action = ColorToken(hex: 0x1F6FE0)
    /// Something needs the owner.
    public static let attention = ColorToken(hex: 0xE2B15A)
    /// Delete and remove actions.
    public static let destructive = ColorToken(hex: 0xF0746A)
    /// Matte header pill on iPhone.
    public static let control = ColorToken(hex: 0x202020)
    /// Matte sidebar on iPad and Mac.
    public static let sidebar = ColorToken(hex: 0x111111)
    /// The light tile behind service logos.
    public static let logoTile = ColorToken(hex: 0xF6F6F6)
    /// The main button in setup and provider screens; blue stays for approvals.
    public static let primaryFill = ColorToken(hex: 0xFFFFFF)
    public static let primaryText = ColorToken(hex: 0x000000)
}

/// The only places that may use glass surfaces.
public enum GlassSurface: CaseIterable, Sendable {
    case headerBlur
    case phoneSidebar
    case connectorSearch
    case searchAndSettings
    /// The menu that opens from the + button.
    case attachMenu
}
