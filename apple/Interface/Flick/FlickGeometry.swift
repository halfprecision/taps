import CoreGraphics
import Foundation

struct FlickCubic: Equatable, Sendable {
    var from: CGPoint
    var control1: CGPoint
    var control2: CGPoint
    var to: CGPoint

    static func + (lhs: FlickCubic, rhs: FlickCubic) -> FlickCubic {
        FlickCubic(
            from: lhs.from + rhs.from,
            control1: lhs.control1 + rhs.control1,
            control2: lhs.control2 + rhs.control2,
            to: lhs.to + rhs.to
        )
    }

    static func * (lhs: FlickCubic, rhs: CGFloat) -> FlickCubic {
        FlickCubic(
            from: lhs.from * rhs,
            control1: lhs.control1 * rhs,
            control2: lhs.control2 * rhs,
            to: lhs.to * rhs
        )
    }
}

extension CGPoint {
    static func + (lhs: CGPoint, rhs: CGPoint) -> CGPoint {
        CGPoint(x: lhs.x + rhs.x, y: lhs.y + rhs.y)
    }

    static func - (lhs: CGPoint, rhs: CGPoint) -> CGPoint {
        CGPoint(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
    }

    static func * (lhs: CGPoint, rhs: CGFloat) -> CGPoint {
        CGPoint(x: lhs.x * rhs, y: lhs.y * rhs)
    }

    func distance(to other: CGPoint) -> CGFloat {
        hypot(x - other.x, y - other.y)
    }
}


struct FlickEarTransition: Equatable, Sendable {
    let from: [FlickCubic]
    let to: [FlickCubic]
    let startTime: TimeInterval
    let duration: TimeInterval
    let reduceMotion: Bool

    init(
        from: [FlickCubic],
        to: [FlickCubic],
        startTime: TimeInterval,
        duration: TimeInterval = InteractionMotion.settle.duration,
        reduceMotion: Bool = false
    ) {
        self.from = from
        self.to = to
        self.startTime = startTime
        self.duration = max(0, duration)
        self.reduceMotion = reduceMotion
    }

    func cubics(at time: TimeInterval) -> [FlickCubic] {
        if reduceMotion || duration <= 0 || time >= startTime + duration {
            return to
        }
        if time <= startTime {
            return from
        }
        let raw = SettleSpring.position(
            from: 0,
            to: 1,
            initialVelocity: 0,
            at: time - startTime,
            duration: duration
        )
        let progress = min(1, max(0, raw))
        return FlickGeometry.interpolated(
            from: from,
            to: to,
            progress: progress
        )
    }

    func isStill(at time: TimeInterval) -> Bool {
        reduceMotion || duration <= 0 || time >= startTime + duration
    }

    func progress(at time: TimeInterval) -> CGFloat {
        if reduceMotion || duration <= 0 || time >= startTime + duration {
            return 1
        }
        if time <= startTime {
            return 0
        }
        let raw = SettleSpring.position(
            from: 0,
            to: 1,
            initialVelocity: 0,
            at: time - startTime,
            duration: duration
        )
        return min(1, max(0, raw))
    }
}

struct FlickEyeShape: Equatable, Sendable {
    let center: CGPoint
    let size: CGSize
    let rotation: CGFloat
}

struct FlickAccessoryCircle: Equatable, Sendable {
    let center: CGPoint
    let diameter: CGFloat
}

struct FlickLineSegment: Equatable, Sendable {
    let start: CGPoint
    let end: CGPoint
}

enum FlickGeometry {
    static let canvas: CGFloat = 100
    static let baseRotation: CGFloat = 8
    static let bodyPivot = CGPoint(x: 50, y: 52)
    static let footPivot = CGPoint(x: 50, y: 87)
    static let eyeGroupCenter = CGPoint(x: 42, y: 59)
    static let eyeGroupScale: CGFloat = 1.26
    static let eyeGroupRotation: CGFloat = -1 * .pi / 180
    static let eyeLocalXs: [CGFloat] = [-6.25, 7.25]
    static let eyeBaseSize = CGSize(width: 7.5, height: 12)
    static let glanceDistance: CGFloat = 100 * 56 / 815

    static let outlines: [[FlickCubic]] = [
        outlineZero(),
        outlineOne(),
        outlineTwo(),
    ]

    private static func outlineZero() -> [FlickCubic] {
        [
            FlickCubic(from: CGPoint(x: 14, y: 60), control1: CGPoint(x: 14, y: 50), control2: CGPoint(x: 19, y: 43), to: CGPoint(x: 27, y: 37)),
            FlickCubic(from: CGPoint(x: 27, y: 37), control1: CGPoint(x: 19, y: 22), control2: CGPoint(x: 20, y: 10), to: CGPoint(x: 30, y: 9)),
            FlickCubic(from: CGPoint(x: 30, y: 9), control1: CGPoint(x: 41, y: 8), control2: CGPoint(x: 45, y: 19), to: CGPoint(x: 47, y: 32)),
            FlickCubic(from: CGPoint(x: 47, y: 32), control1: CGPoint(x: 51, y: 32), control2: CGPoint(x: 163.0 / 3.0, y: 97.0 / 3.0), to: CGPoint(x: 57, y: 33)),
            FlickCubic(from: CGPoint(x: 57, y: 33), control1: CGPoint(x: 69, y: 17), control2: CGPoint(x: 86, y: 15), to: CGPoint(x: 88, y: 25)),
            FlickCubic(from: CGPoint(x: 88, y: 25), control1: CGPoint(x: 90, y: 36), control2: CGPoint(x: 78, y: 39), to: CGPoint(x: 72, y: 42)),
            FlickCubic(from: CGPoint(x: 72, y: 42), control1: CGPoint(x: 78, y: 47), control2: CGPoint(x: 82, y: 54), to: CGPoint(x: 82, y: 64)),
            FlickCubic(from: CGPoint(x: 82, y: 64), control1: CGPoint(x: 82, y: 80), control2: CGPoint(x: 69, y: 87), to: CGPoint(x: 47, y: 87)),
            FlickCubic(from: CGPoint(x: 47, y: 87), control1: CGPoint(x: 23, y: 87), control2: CGPoint(x: 14, y: 77), to: CGPoint(x: 14, y: 60)),
        ]
    }

    private static func outlineOne() -> [FlickCubic] {
        [
            FlickCubic(from: CGPoint(x: 16, y: 60), control1: CGPoint(x: 16, y: 50), control2: CGPoint(x: 20, y: 43), to: CGPoint(x: 29, y: 37)),
            FlickCubic(from: CGPoint(x: 29, y: 37), control1: CGPoint(x: 24, y: 20), control2: CGPoint(x: 28, y: 9), to: CGPoint(x: 37, y: 10)),
            FlickCubic(from: CGPoint(x: 37, y: 10), control1: CGPoint(x: 47, y: 11), control2: CGPoint(x: 47, y: 23), to: CGPoint(x: 47, y: 32)),
            FlickCubic(from: CGPoint(x: 47, y: 32), control1: CGPoint(x: 51, y: 32), control2: CGPoint(x: 163.0 / 3.0, y: 97.0 / 3.0), to: CGPoint(x: 57, y: 33)),
            FlickCubic(from: CGPoint(x: 57, y: 33), control1: CGPoint(x: 67, y: 23), control2: CGPoint(x: 82, y: 22), to: CGPoint(x: 85, y: 31)),
            FlickCubic(from: CGPoint(x: 85, y: 31), control1: CGPoint(x: 87, y: 113.0 / 3.0), control2: CGPoint(x: 248.0 / 3.0, y: 125.0 / 3.0), to: CGPoint(x: 72, y: 43)),
            FlickCubic(from: CGPoint(x: 72, y: 43), control1: CGPoint(x: 80, y: 50), control2: CGPoint(x: 84, y: 55), to: CGPoint(x: 84, y: 64)),
            FlickCubic(from: CGPoint(x: 84, y: 64), control1: CGPoint(x: 84, y: 80), control2: CGPoint(x: 71, y: 87), to: CGPoint(x: 49, y: 87)),
            FlickCubic(from: CGPoint(x: 49, y: 87), control1: CGPoint(x: 25, y: 87), control2: CGPoint(x: 16, y: 77), to: CGPoint(x: 16, y: 60)),
        ]
    }

    private static func outlineTwo() -> [FlickCubic] {
        [
            FlickCubic(from: CGPoint(x: 16, y: 60), control1: CGPoint(x: 16, y: 50), control2: CGPoint(x: 20, y: 43), to: CGPoint(x: 29, y: 37)),
            FlickCubic(from: CGPoint(x: 29, y: 37), control1: CGPoint(x: 15, y: 27), control2: CGPoint(x: 16, y: 18), to: CGPoint(x: 23, y: 15)),
            FlickCubic(from: CGPoint(x: 23, y: 15), control1: CGPoint(x: 31, y: 12), control2: CGPoint(x: 40, y: 20), to: CGPoint(x: 46, y: 32)),
            FlickCubic(from: CGPoint(x: 46, y: 32), control1: CGPoint(x: 50, y: 32), control2: CGPoint(x: 160.0 / 3.0, y: 97.0 / 3.0), to: CGPoint(x: 56, y: 33)),
            FlickCubic(from: CGPoint(x: 56, y: 33), control1: CGPoint(x: 57, y: 20), control2: CGPoint(x: 61, y: 8), to: CGPoint(x: 70, y: 10)),
            FlickCubic(from: CGPoint(x: 70, y: 10), control1: CGPoint(x: 81, y: 12), control2: CGPoint(x: 78, y: 29), to: CGPoint(x: 70, y: 41)),
            FlickCubic(from: CGPoint(x: 70, y: 41), control1: CGPoint(x: 79, y: 47), control2: CGPoint(x: 84, y: 54), to: CGPoint(x: 84, y: 64)),
            FlickCubic(from: CGPoint(x: 84, y: 64), control1: CGPoint(x: 84, y: 80), control2: CGPoint(x: 71, y: 87), to: CGPoint(x: 49, y: 87)),
            FlickCubic(from: CGPoint(x: 49, y: 87), control1: CGPoint(x: 25, y: 87), control2: CGPoint(x: 16, y: 77), to: CGPoint(x: 16, y: 60)),
        ]
    }

    static func outline(for ears: FlickEars) -> [FlickCubic] {
        outlines[ears.outlineIndex]
    }

    static func interpolated(
        from first: [FlickCubic],
        to second: [FlickCubic],
        progress: CGFloat
    ) -> [FlickCubic] {
        let t = min(1, max(0, progress))
        guard first.count == second.count else {
            return t < 0.5 ? first : second
        }
        return zip(first, second).map { left, right in
            FlickCubic(
                from: left.from + (right.from - left.from) * t,
                control1: left.control1 + (right.control1 - left.control1) * t,
                control2: left.control2 + (right.control2 - left.control2) * t,
                to: left.to + (right.to - left.to) * t
            )
        }
    }

    static func interpolated(
        ears first: FlickEars,
        to second: FlickEars,
        progress: CGFloat
    ) -> [FlickCubic] {
        interpolated(from: outline(for: first), to: outline(for: second), progress: progress)
    }

    static func perked(_ outline: [FlickCubic], perk: CGFloat) -> [FlickCubic] {
        guard outline.count == 9, perk != 0 else {
            return outline
        }
        var result = outline
        let p = perk
        let segment4 = result[4]
        result[4] = FlickCubic(
            from: segment4.from,
            control1: CGPoint(
                x: segment4.control1.x - 10 * p,
                y: segment4.control1.y - 9 * p
            ),
            control2: CGPoint(
                x: segment4.control2.x - 10.5 * p,
                y: segment4.control2.y - 9 * p
            ),
            to: CGPoint(
                x: segment4.to.x - 7 * p,
                y: segment4.to.y - 8 * p
            )
        )
        let segment5 = result[5]
        result[5] = FlickCubic(
            from: result[4].to,
            control1: CGPoint(
                x: segment5.control1.x - 3.5 * p,
                y: segment5.control1.y - 7 * p
            ),
            control2: CGPoint(
                x: segment5.control2.x - 2 * p,
                y: segment5.control2.y - 5 * p
            ),
            to: segment5.to
        )
        return result
    }


    static func plushContextPoint(_ point: CGPoint, pixelSize: Int) -> CGPoint {
        let size = max(1, pixelSize)
        let scale = CGFloat(size) / canvas
        return CGPoint(
            x: point.x * scale,
            y: CGFloat(size) - point.y * scale
        )
    }

    static func plushLayerCubics(
        for ears: FlickEars
    ) -> (body: [FlickCubic], ear: [FlickCubic], root: CGPoint) {
        let outline = outline(for: ears)
        let body = Array(outline[0...3])
            + [straightCubic(from: outline[3].to, to: outline[6].from)]
            + Array(outline[6...8])
        let ear = Array(outline[4...5])
            + [straightCubic(from: outline[5].to, to: outline[4].from)]
        return (body, ear, outline[4].from)
    }

    static func straightCubic(from start: CGPoint, to end: CGPoint) -> FlickCubic {
        let c1 = CGPoint(
            x: start.x + (end.x - start.x) / 3,
            y: start.y + (end.y - start.y) / 3
        )
        let c2 = CGPoint(
            x: start.x + (end.x - start.x) * 2 / 3,
            y: start.y + (end.y - start.y) * 2 / 3
        )
        return FlickCubic(from: start, control1: c1, control2: c2, to: end)
    }

    static func outline(base: [FlickCubic], pose: FlickPose) -> [FlickCubic] {
        guard abs(pose.perk) > 0.0001 else {
            return base
        }
        let raisedBase = interpolated(
            from: base,
            to: outline(for: .out),
            progress: min(1, abs(pose.perk))
        )
        return perked(raisedBase, perk: pose.perk)
    }

    static func outline(for look: FlickLook, pose: FlickPose) -> [FlickCubic] {
        let chosen = outline(for: look.ears)
        let base = pose.earBlend > 0
            ? interpolated(from: chosen, to: outline(for: .flop), progress: pose.earBlend)
            : chosen
        guard abs(pose.perk) > 0.0001 else {
            return base
        }
        let raisedBase = interpolated(
            from: base,
            to: outline(for: .out),
            progress: min(1, abs(pose.perk))
        )
        return perked(raisedBase, perk: pose.perk)
    }

    static func eyeShapes(
        gaze: CGFloat,
        gazeY: CGFloat,
        blink: CGFloat
    ) -> [FlickEyeShape] {
        let center = CGPoint(
            x: eyeGroupCenter.x + gaze,
            y: eyeGroupCenter.y + gazeY
        )
        let height = eyeBaseSize.height + (2.4 - eyeBaseSize.height) * min(1, max(0, blink))
        let size = CGSize(
            width: eyeBaseSize.width * eyeGroupScale,
            height: height * eyeGroupScale
        )
        return eyeLocalXs.map { localX in
            let local = CGPoint(
                x: localX * eyeGroupScale,
                y: 0
            )
            let rotated = local.rotated(by: eyeGroupRotation)
            return FlickEyeShape(
                center: CGPoint(x: center.x + rotated.x, y: center.y + rotated.y),
                size: size,
                rotation: eyeGroupRotation
            )
        }
    }

    static func dotCircles() -> [FlickAccessoryCircle] {
        [
            FlickAccessoryCircle(center: CGPoint(x: 62, y: 66), diameter: 4),
            FlickAccessoryCircle(center: CGPoint(x: 68, y: 71), diameter: 3.4),
            FlickAccessoryCircle(center: CGPoint(x: 70, y: 64), diameter: 3),
        ]
    }

    static func clipSegments(for ears: FlickEars) -> [FlickLineSegment] {
        let values: [(CGFloat, CGFloat, CGFloat)] = [
            (69, 32, -35),
            (69, 35, -20),
            (67, 29, -68),
        ]
        let entry = values[ears.outlineIndex]
        let angle = entry.2 * .pi / 180
        let dx = cos(angle) * 5
        let dy = sin(angle) * 5
        let offsets: [CGFloat] = [-3, 3]
        return offsets.map { offset in
            let normalX = -sin(angle) * offset
            let normalY = cos(angle) * offset
            let center = CGPoint(x: entry.0 + normalX, y: entry.1 + normalY)
            return FlickLineSegment(
                start: CGPoint(x: center.x - dx, y: center.y - dy),
                end: CGPoint(x: center.x + dx, y: center.y + dy)
            )
        }
    }

    static let dipOutline: [FlickCubic] = [
        FlickCubic(
            from: CGPoint(x: 6, y: 48),
            control1: CGPoint(x: 86.0 / 3.0, y: 48),
            control2: CGPoint(x: 44, y: 33),
            to: CGPoint(x: 52, y: 3)
        ),
        FlickCubic(
            from: CGPoint(x: 52, y: 3),
            control1: CGPoint(x: 52, y: 3),
            control2: CGPoint(x: 4, y: 3),
            to: CGPoint(x: 4, y: 3)
        ),
        FlickCubic(
            from: CGPoint(x: 4, y: 3),
            control1: CGPoint(x: 4, y: 3),
            control2: CGPoint(x: 6, y: 48),
            to: CGPoint(x: 6, y: 48)
        ),
    ]

    static func transformed(_ point: CGPoint, pose: FlickPose) -> CGPoint {
        let scaledX = footPivot.x + (point.x - footPivot.x) * pose.scaleX
        let scaledY = footPivot.y + pose.lift + (point.y - footPivot.y) * pose.scaleY
        let angle = (baseRotation + pose.tilt) * .pi / 180
        let dx = scaledX - bodyPivot.x
        let dy = scaledY - bodyPivot.y
        let rotatedX = bodyPivot.x + dx * cos(angle) - dy * sin(angle)
        let rotatedY = bodyPivot.y + dx * sin(angle) + dy * cos(angle)
        return CGPoint(x: rotatedX, y: rotatedY)
    }

    static func poseBounds(
        look: FlickLook,
        pose: FlickPose,
        includeAccessory: Bool = true
    ) -> CGRect {
        let outline = outline(for: look, pose: pose)
        var points: [CGPoint] = []
        for segment in outline {
            points.append(transformed(segment.from, pose: pose))
            points.append(transformed(segment.control1, pose: pose))
            points.append(transformed(segment.control2, pose: pose))
            points.append(transformed(segment.to, pose: pose))
        }
        if includeAccessory {
            switch look.detail {
            case .dots:
                for circle in dotCircles() {
                    points.append(transformed(circle.center, pose: pose))
                }
            case .clips:
                for segment in clipSegments(for: look.ears) {
                    points.append(transformed(segment.start, pose: pose))
                    points.append(transformed(segment.end, pose: pose))
                }
            case .dip, .bare:
                break
            }
        }
        let xs = points.map(\.x)
        let ys = points.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(),
              let minY = ys.min(), let maxY = ys.max() else {
            return .zero
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

private extension CGPoint {
    func rotated(by angle: CGFloat) -> CGPoint {
        CGPoint(
            x: x * cos(angle) - y * sin(angle),
            y: x * sin(angle) + y * cos(angle)
        )
    }
}
