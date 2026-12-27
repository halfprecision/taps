import SwiftUI

public struct SpringToken: Hashable, Sendable {
    public let duration: Double
    public let bounce: Double

    public init(duration: Double, bounce: Double) {
        self.duration = duration
        self.bounce = bounce
    }

    public var animation: Animation {
        .spring(duration: duration, bounce: bounce)
    }

    /// Nil with Reduce Motion on, so that things change in place.
    public func animation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : self.animation
    }
}

public enum Motion: Sendable {
    public static let pillLeadingEdge = SpringToken(duration: 0.25, bounce: 0)
    public static let pillTrailingEdge = SpringToken(duration: 0.34, bounce: 0)
    public static let attachMenu = SpringToken(duration: 0.27, bounce: 0.12)
    public static let menuToCamera = SpringToken(duration: 0.34, bounce: 0)
    public static let cameraOptions = SpringToken(duration: 0.3, bounce: 0.2)
    public static let cameraOptionsClose = SpringToken(duration: 0.2, bounce: 0)
    public static let sheet = SpringToken(duration: 0.38, bounce: 0)
    public static let sheetAfterFlick = SpringToken(duration: 0.38, bounce: 0.15)
    public static let pillFollow = SpringToken(duration: 0.12, bounce: 0)
    public static let tabSettle = SpringToken(duration: 0.32, bounce: 0)
    public static let tabLabelVisible: Duration = .seconds(1)
}
