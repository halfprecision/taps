import CoreGraphics

/// Sizes in points.
public enum Metrics: Sendable {
    public static let textMargin: CGFloat = 20
    public static let controlMargin: CGFloat = 16
    public static let roundButton: CGFloat = 44
    public static let tabSpacing: CGFloat = 80
    public static let tabPillWidth: CGFloat = 68
    public static let tabPillHeight: CGFloat = 44
    public static let tabLabelHeight: CGFloat = 32
    public static let tabRubberBand: CGFloat = 24
    public static let bottomFadeHeight: CGFloat = 20
    public static let bottomContentGap: CGFloat = 16
    public static let bottomControlSpacing: CGFloat = 12
    public static let messageFieldHeight: CGFloat = 56
    public static let messageFieldMaxHeight: CGFloat = 150
    public static let attachMenuWidth: CGFloat = 280
    public static let attachMenuHeight: CGFloat = 296
    public static let attachMenuRadius: CGFloat = 48
    public static let mediaPanelInset: CGFloat = 12
    public static let mediaPanelHeight: CGFloat = 504
    public static let mediaPanelRadius: CGFloat = 56
    public static let decisionHeight: CGFloat = 84
    public static let decisionRadius: CGFloat = 28
    public static let decisionButtonHeight: CGFloat = 36
    public static let cardInset: CGFloat = 8
    public static let cardHeight: CGFloat = 402
    public static let cardRadius: CGFloat = 48
    public static let userBubbleRadius: CGFloat = 24
    public static let columnWidthPad: CGFloat = 700
    public static let columnWidthMac: CGFloat = 640
    public static let columnWidthTwo: CGFloat = 1000
    public static let sidebarWidthPad: CGFloat = 260
    public static let sidebarWidthMac: CGFloat = 236
    public static let connectCardWidth: CGFloat = 394
    public static let windowMinWidth: CGFloat = 720
    public static let windowMinHeight: CGFloat = 520
    /// A multiple of the type size, not points.
    public static let longAnswerLineHeight: CGFloat = 1.47
}
