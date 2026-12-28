import CoreGraphics
import Foundation

enum Spacing {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let sm: CGFloat = 12
    static let md: CGFloat = 16
    static let lg: CGFloat = 20
    static let xl: CGFloat = 32
    static let steps: [CGFloat] = [4, 8, 12, 16, 20, 32]
}

enum Radius {
    static let row: CGFloat = 12
    static let card: CGFloat = 20
    static let field: CGFloat = 26
    static let drawerPage: CGFloat = 55
    static let drawerPageCompact: CGFloat = 12
    static let logo: CGFloat = 12
    static let tabBar: CGFloat = 24
    static let tabSelection: CGFloat = 20
    static let fieldButton: CGFloat = 20
}

enum Insets {
    static let tabSelection: CGFloat = 4
    static let fieldButton: CGFloat = 6
}

enum GeometryTokens {
    static let textEdge: CGFloat = 20
    static let containerEdge: CGFloat = 16
    static let rowFlatTextStart: CGFloat = 20
    static let rowIconTextStart: CGFloat = 56
    static let rowLogoTextStart: CGFloat = 72
    static let iconSize: CGFloat = 20
    static let rowIconSize: CGFloat = 20
    static let rowIconSlot: CGFloat = 24
    static let rowLogoSize: CGFloat = 40
    static let iconToText: CGFloat = 12
    static let titleToSecond: CGFloat = 4
    static let groupLabelTop: CGFloat = 32
    static let groupLabelBottom: CGFloat = 8
    static let minimumTouch: CGFloat = 44
    static let roundButtonVisible: CGFloat = 40
    static let roundButtonTouch: CGFloat = 44
    static let rowOneLine: CGFloat = 52
    static let rowTwoLines: CGFloat = 72
    static let buttonMinimum: CGFloat = 48
    static let headerButton: CGFloat = 44
    static let bottomFieldHeight: CGFloat = 52
    static let tabBarHeight: CGFloat = 48
    static let headerHeight: CGFloat = 52
    static let headerFadeHeight: CGFloat = 16
    static let bottomFadeHeight: CGFloat = 16
    static let tabIcon: CGFloat = 18
    static let tabIconGap: CGFloat = 8
    static let tabDot: CGFloat = 7
    static let roundIcon: CGFloat = 17
    static let arrowIcon: CGFloat = 13
    static let workRingSlot: CGFloat = 24
    static let workRing: CGFloat = 16
    static let workRingStroke: CGFloat = 2
    static let ownMessageMaxWidthFactor: CGFloat = 0.8
    static let readingMaxWidth: CGFloat = 640
    static let pictureSingleMaxHeight: CGFloat = 240
    static let pictureTile: CGFloat = 96
    static let pictureGap: CGFloat = 8
    static let attachmentTile: CGFloat = 64
    static let attachmentRemoveArea: CGFloat = 44
    static let followThreshold: CGFloat = 48
    static let newestButtonEdge: CGFloat = 16
    static let drawerWidthFactor: CGFloat = 0.82
    static let drawerMaxWidth: CGFloat = 340
    static let sideEdgeGesture: CGFloat = 30
    static let tabSlideGive: CGFloat = 20
    static let tabSlideDeadband: CGFloat = 8
    static let wideLayoutThreshold: CGFloat = 820
    static let splitThreshold: CGFloat = 760
    static let iPadSidebarWidth: CGFloat = 260
    static let macSidebarWidth: CGFloat = 236
    static let listColumnWidth: CGFloat = 300
    static let macMinimumWidth: CGFloat = 720
    static let macMinimumHeight: CGFloat = 520
    static let macRowHeight: CGFloat = 30
    static let focusRingWidth: CGFloat = 2
    static let undoDuration: TimeInterval = 10
    static let questionSheetMinimumHeight: CGFloat = 320

    static func drawerWidth(windowWidth: CGFloat) -> CGFloat {
        min(max(0, windowWidth) * drawerWidthFactor, drawerMaxWidth)
    }

    static func drawerCornerRadius(hasHomeIndicator: Bool) -> CGFloat {
        hasHomeIndicator ? Radius.drawerPage : Radius.drawerPageCompact
    }

    static func bottomBarInset(hasHomeIndicator: Bool) -> CGFloat {
        hasHomeIndicator ? 20 : 8
    }

    static func rowTextStart(hasIcon: Bool, hasLogo: Bool) -> CGFloat {
        if hasLogo {
            return rowLogoTextStart
        }
        if hasIcon {
            return rowIconTextStart
        }
        return rowFlatTextStart
    }

    static func nestedRadius(outer: CGFloat, inset: CGFloat) -> CGFloat {
        max(0, outer - inset)
    }
}

enum InterfaceLayoutDirection: Equatable, Sendable {
    case leftToRight
    case rightToLeft
}

struct CornerRadii: Equatable, Hashable, Sendable {
    let topLeading: CGFloat
    let bottomLeading: CGFloat
    let bottomTrailing: CGFloat
    let topTrailing: CGFloat

    init(
        topLeading: CGFloat,
        bottomLeading: CGFloat,
        bottomTrailing: CGFloat,
        topTrailing: CGFloat
    ) {
        self.topLeading = topLeading
        self.bottomLeading = bottomLeading
        self.bottomTrailing = bottomTrailing
        self.topTrailing = topTrailing
    }

    static func all(_ radius: CGFloat) -> CornerRadii {
        CornerRadii(
            topLeading: radius,
            bottomLeading: radius,
            bottomTrailing: radius,
            topTrailing: radius
        )
    }

    static func leading(
        _ radius: CGFloat,
        direction: InterfaceLayoutDirection
    ) -> CornerRadii {
        switch direction {
        case .leftToRight:
            return CornerRadii(
                topLeading: radius,
                bottomLeading: radius,
                bottomTrailing: 0,
                topTrailing: 0
            )
        case .rightToLeft:
            return CornerRadii(
                topLeading: 0,
                bottomLeading: 0,
                bottomTrailing: radius,
                topTrailing: radius
            )
        }
    }

    func inner(inset: CGFloat) -> CornerRadii {
        CornerRadii(
            topLeading: max(0, topLeading - inset),
            bottomLeading: max(0, bottomLeading - inset),
            bottomTrailing: max(0, bottomTrailing - inset),
            topTrailing: max(0, topTrailing - inset)
        )
    }
}

struct ContinuousShapeSpec: Equatable, Sendable {
    let radii: CornerRadii
    let continuous: Bool

    init(radii: CornerRadii, continuous: Bool = true) {
        self.radii = radii
        self.continuous = continuous
    }

    init(radius: CGFloat) {
        self.init(radii: .all(radius))
    }

    init(
        radius: CGFloat,
        direction: InterfaceLayoutDirection
    ) {
        self.init(radii: .leading(radius, direction: direction))
    }

    static func openDrawerPage(
        hasHomeIndicator: Bool,
        direction: InterfaceLayoutDirection = .leftToRight
    ) -> ContinuousShapeSpec {
        ContinuousShapeSpec(
            radii: .leading(
                GeometryTokens.drawerCornerRadius(hasHomeIndicator: hasHomeIndicator),
                direction: direction
            )
        )
    }
}

struct FieldSizingState: Equatable, Sendable {
    private(set) var isTall: Bool

    init(isTall: Bool = false) {
        self.isTall = isTall
    }

    @discardableResult
    mutating func update(
        text: String,
        fitsCompactWidth: Bool,
        hasAttachments: Bool,
        accessibilityTextSize: Bool
    ) -> Bool {
        if text.isEmpty && !hasAttachments {
            isTall = false
            return false
        }
        if isTall {
            return true
        }
        if hasAttachments
            || accessibilityTextSize
            || text.contains(where: { $0.isNewline })
            || !fitsCompactWidth {
            isTall = true
        }
        return isTall
    }
}

enum ChromeVisibility {
    static func tabBarVisible(
        isInnerPage: Bool,
        softwareKeyboardVisible: Bool
    ) -> Bool {
        !isInnerPage && !softwareKeyboardVisible
    }

    static func tabBarVisible(
        isInnerPage: Bool,
        softwareKeyboardOccludesWindow: Bool
    ) -> Bool {
        tabBarVisible(
            isInnerPage: isInnerPage,
            softwareKeyboardVisible: softwareKeyboardOccludesWindow
        )
    }
}


enum WideContentPlan: Equatable, Sendable {
    case full
    case split
    case pushed

    static func resolve(tab: RootTab, showsSplit: Bool) -> WideContentPlan {
        if tab == .chat {
            return .full
        }
        return showsSplit ? .split : .pushed
    }
}

enum WorkspaceLayoutKind: Equatable, Sendable {
    case compact
    case wide
}

struct WorkspaceLayout: Equatable, Sendable {
    let windowWidth: CGFloat
    let isMac: Bool
    let kind: WorkspaceLayoutKind
    let sidebarWidth: CGFloat
    let remainingWidth: CGFloat
    let showsSplit: Bool
    let listWidth: CGFloat
    let detailWidth: CGFloat
    let dividerWidth: CGFloat

    static func isWide(windowWidth: CGFloat, isMac: Bool = false) -> Bool {
        isMac || windowWidth >= GeometryTokens.wideLayoutThreshold
    }

    static func showsSplit(remainingWidth: CGFloat) -> Bool {
        remainingWidth >= GeometryTokens.splitThreshold
    }

    static func resolve(
        windowWidth: CGFloat,
        isMac: Bool = false
    ) -> WorkspaceLayout {
        let width = max(0, windowWidth)
        let wide = isWide(windowWidth: width, isMac: isMac)
        let sidebar: CGFloat
        if isMac {
            sidebar = GeometryTokens.macSidebarWidth
        } else if wide {
            sidebar = GeometryTokens.iPadSidebarWidth
        } else {
            sidebar = 0
        }
        let remaining = max(0, width - sidebar)
        let split = wide && showsSplit(remainingWidth: remaining)
        let divider: CGFloat = split ? 1 : 0
        let list = split ? GeometryTokens.listColumnWidth : remaining
        let detail = split
            ? max(0, remaining - GeometryTokens.listColumnWidth - divider)
            : remaining
        return WorkspaceLayout(
            windowWidth: width,
            isMac: isMac,
            kind: wide ? .wide : .compact,
            sidebarWidth: sidebar,
            remainingWidth: remaining,
            showsSplit: split,
            listWidth: list,
            detailWidth: detail,
            dividerWidth: divider
        )
    }
}

import SwiftUI

struct TokenShape: Shape {
    let spec: ContinuousShapeSpec

    func path(in rect: CGRect) -> Path {
        let radii = spec.radii
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: radii.topLeading,
            bottomLeadingRadius: radii.bottomLeading,
            bottomTrailingRadius: radii.bottomTrailing,
            topTrailingRadius: radii.topTrailing,
            style: spec.continuous ? .continuous : .circular
        )
        return shape.path(in: rect)
    }
}

extension ContinuousShapeSpec {
    static func row(direction: InterfaceLayoutDirection = .leftToRight) -> ContinuousShapeSpec {
        ContinuousShapeSpec(radii: .leading(Radius.row, direction: direction))
    }

    static func card() -> ContinuousShapeSpec {
        ContinuousShapeSpec(radius: Radius.card)
    }

    static func field() -> ContinuousShapeSpec {
        ContinuousShapeSpec(radius: Radius.field)
    }

    static func logo() -> ContinuousShapeSpec {
        ContinuousShapeSpec(radius: Radius.logo)
    }
}
