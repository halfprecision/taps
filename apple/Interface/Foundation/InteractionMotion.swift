import CoreGraphics
import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#endif
#if os(macOS)
import AppKit
#endif

struct MotionToken: Equatable, Sendable {
    let duration: TimeInterval
    let bounce: Double

    init(duration: TimeInterval, bounce: Double = 0) {
        self.duration = duration
        self.bounce = bounce
    }
}

enum InteractionMotion {
    static let settle = MotionToken(duration: 0.34, bounce: 0)
    static let swap = MotionToken(duration: 0.24, bounce: 0)
    static let press = MotionToken(duration: 0.15, bounce: 0)
    static let reducedMotionFade: TimeInterval = 0.15
    static let track: MotionToken? = nil
    static let settleDuration: TimeInterval = 0.34
}

struct ReducedMotionFade: Equatable, Sendable {
    let startTime: TimeInterval
    let duration: TimeInterval

    init(
        startTime: TimeInterval,
        duration: TimeInterval = InteractionMotion.reducedMotionFade
    ) {
        self.startTime = startTime
        self.duration = max(0, duration)
    }

    func progress(at time: TimeInterval) -> Double {
        guard duration > 0 else {
            return time >= startTime ? 1 : 0
        }
        let raw = (time - startTime) / duration
        return min(1, max(0, raw))
    }
}

struct SettleSample: Equatable, Sendable {
    let position: CGFloat
    let velocity: CGFloat
    let progress: Double
    let isFinished: Bool

    init(
        position: CGFloat,
        velocity: CGFloat,
        progress: Double,
        isFinished: Bool
    ) {
        self.position = position
        self.velocity = velocity
        self.progress = progress
        self.isFinished = isFinished
    }
}

enum SettleSpring {
    static func angularFrequency(duration: TimeInterval) -> Double {
        guard duration > 0 else {
            return 1
        }
        return 2 * Double.pi / duration
    }

    static func position(
        from: CGFloat,
        to: CGFloat,
        initialVelocity: CGFloat,
        at time: TimeInterval,
        duration: TimeInterval = InteractionMotion.settleDuration
    ) -> CGFloat {
        if time <= 0 {
            return from
        }
        if time >= duration {
            return to
        }
        let omega = angularFrequency(duration: duration)
        let offset = Double(from - to)
        let velocity = Double(initialVelocity)
        let coefficient = velocity + omega * offset
        let decay = exp(-omega * time)
        return to + CGFloat((offset + coefficient * time) * decay)
    }

    static func velocity(
        from: CGFloat,
        to: CGFloat,
        initialVelocity: CGFloat,
        at time: TimeInterval,
        duration: TimeInterval = InteractionMotion.settleDuration
    ) -> CGFloat {
        if time <= 0 {
            return initialVelocity
        }
        if time >= duration {
            return 0
        }
        let omega = angularFrequency(duration: duration)
        let offset = Double(from - to)
        let velocity = Double(initialVelocity)
        let coefficient = velocity + omega * offset
        let decay = exp(-omega * time)
        let value = velocity - omega * coefficient * time
        return CGFloat(value * decay)
    }
}

struct SettleDriver: Equatable, Sendable {
    let from: CGFloat
    let to: CGFloat
    let initialVelocity: CGFloat
    let startTime: TimeInterval
    let duration: TimeInterval
    let reduceMotion: Bool

    init(
        from: CGFloat,
        to: CGFloat,
        initialVelocity: CGFloat = 0,
        startTime: TimeInterval,
        duration: TimeInterval = InteractionMotion.settleDuration,
        reduceMotion: Bool = false
    ) {
        self.from = from
        self.to = to
        self.initialVelocity = initialVelocity
        self.startTime = startTime
        self.duration = max(0, duration)
        self.reduceMotion = reduceMotion
    }

    var target: CGFloat {
        to
    }

    func sample(at time: TimeInterval) -> SettleSample {
        let elapsed = time - startTime
        if reduceMotion {
            return SettleSample(
                position: to,
                velocity: 0,
                progress: 1,
                isFinished: elapsed + 0.000001 >= InteractionMotion.reducedMotionFade
            )
        }
        let span = duration > 0 ? duration : InteractionMotion.settleDuration
        let progress = min(1, max(0, elapsed / span))
        let finished = elapsed + 0.000001 >= span
        if finished {
            return SettleSample(
                position: to,
                velocity: 0,
                progress: 1,
                isFinished: true
            )
        }
        return SettleSample(
            position: SettleSpring.position(
                from: from,
                to: to,
                initialVelocity: initialVelocity,
                at: elapsed,
                duration: span
            ),
            velocity: SettleSpring.velocity(
                from: from,
                to: to,
                initialVelocity: initialVelocity,
                at: elapsed,
                duration: span
            ),
            progress: progress,
            isFinished: false
        )
    }

    func position(at time: TimeInterval) -> CGFloat {
        sample(at: time).position
    }

    func velocity(at time: TimeInterval) -> CGFloat {
        sample(at: time).velocity
    }

    func fade(at time: TimeInterval) -> ReducedMotionFade? {
        guard reduceMotion else {
            return nil
        }
        return ReducedMotionFade(startTime: startTime)
    }
}

struct SettleContinuation: Equatable, Sendable {
    let position: CGFloat
    let velocity: CGFloat
    let time: TimeInterval

    init(driver: SettleDriver, sampledAt time: TimeInterval) {
        let sample = driver.sample(at: time)
        self.position = sample.position
        self.velocity = sample.velocity
        self.time = time
    }

    func catching(toward target: CGFloat) -> SettleDriver {
        SettleDriver(
            from: position,
            to: target,
            initialVelocity: velocity,
            startTime: time,
            duration: driverDuration,
            reduceMotion: false
        )
    }

    private var driverDuration: TimeInterval {
        InteractionMotion.settleDuration
    }
}


extension Animation {
    static func settle(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeOut(duration: InteractionMotion.reducedMotionFade)
            : .spring(duration: InteractionMotion.settle.duration, bounce: 0)
    }

    static func swap(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeOut(duration: InteractionMotion.reducedMotionFade)
            : .spring(duration: InteractionMotion.swap.duration, bounce: 0)
    }

    static func press(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeOut(duration: InteractionMotion.reducedMotionFade)
            : .spring(duration: InteractionMotion.press.duration, bounce: 0)
    }
}

extension InteractionMotion {
    static func animation(
        for token: MotionToken?,
        reduceMotion: Bool
    ) -> Animation? {
        guard let token else {
            return nil
        }
        if reduceMotion {
            return .easeOut(duration: reducedMotionFade)
        }
        return .spring(duration: token.duration, bounce: token.bounce)
    }
}

@MainActor
enum PlatformAnnouncement {
    static func post(_ text: String) {
        guard !text.isEmpty else {
            return
        }
        #if os(iOS)
        UIAccessibility.post(notification: .announcement, argument: text)
        #elseif os(macOS)
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
        #endif
    }
}

@MainActor
enum PlatformFeedback {
    static func selectionTick() {
        #if os(iOS)
        let generator = UISelectionFeedbackGenerator()
        generator.selectionChanged()
        #endif
    }

}


enum DrawerSettle {
    static func retarget(
        currentPosition: CGFloat,
        currentVelocity: CGFloat,
        to target: CGFloat,
        at time: TimeInterval,
        reduceMotion: Bool
    ) -> SettleDriver {
        SettleDriver(
            from: currentPosition,
            to: target,
            initialVelocity: currentVelocity,
            startTime: time,
            duration: reduceMotion ? 0 : InteractionMotion.settleDuration,
            reduceMotion: reduceMotion
        )
    }

    static func retarget(
        from driver: SettleDriver,
        sampledAt time: TimeInterval,
        to target: CGFloat,
        reduceMotion: Bool
    ) -> SettleDriver {
        let sample = driver.sample(at: time)
        return retarget(
            currentPosition: sample.position,
            currentVelocity: sample.velocity,
            to: target,
            at: time,
            reduceMotion: reduceMotion
        )
    }
}

enum TabStripSettle {
    static func driver(
        from currentCenter: CGFloat,
        velocity: CGFloat,
        to target: RootTab,
        barWidth: CGFloat,
        at time: TimeInterval,
        reduceMotion: Bool
    ) -> SettleDriver {
        SettleDriver(
            from: currentCenter,
            to: TabSlide.centerX(for: target, barWidth: barWidth),
            initialVelocity: velocity,
            startTime: time,
            duration: InteractionMotion.settleDuration,
            reduceMotion: reduceMotion
        )
    }
}
