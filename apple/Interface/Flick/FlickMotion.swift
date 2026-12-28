import CoreGraphics
import Foundation

struct FlickPose: Equatable, Sendable {
    var gaze: CGFloat
    var gazeY: CGFloat
    var perk: CGFloat
    var tilt: CGFloat
    var blink: CGFloat
    var happy: CGFloat
    var scaleX: CGFloat
    var scaleY: CGFloat
    var lift: CGFloat
    var earBlend: CGFloat

    init(
        gaze: CGFloat = 0,
        gazeY: CGFloat = 0,
        perk: CGFloat = 0,
        tilt: CGFloat = 0,
        blink: CGFloat = 0,
        happy: CGFloat = 0,
        scaleX: CGFloat = 1,
        scaleY: CGFloat = 1,
        lift: CGFloat = 0,
        earBlend: CGFloat = 0
    ) {
        self.gaze = gaze
        self.gazeY = gazeY
        self.perk = perk
        self.tilt = tilt
        self.blink = blink
        self.happy = happy
        self.scaleX = scaleX
        self.scaleY = scaleY
        self.lift = lift
        self.earBlend = earBlend
    }

    static let still = FlickPose()

    static func target(for state: FlickState) -> FlickPose {
        switch state {
        case .idle:
            return FlickPose()
        case .listening:
            return FlickPose(gaze: 1, gazeY: -1, perk: 1)
        case .thinking:
            return FlickPose(gaze: -4, gazeY: -2, tilt: -7)
        case .working:
            return FlickPose(tilt: -4)
        case .done:
            return FlickPose(happy: 1)
        case .needsInput:
            return FlickPose(tilt: 9)
        case .offline:
            return FlickPose(tilt: -8)
        case .away:
            return FlickPose(tilt: 6, earBlend: 1)
        }
    }
}

enum FlickEventKind: Equatable, Sendable {
    case state(FlickState)
    case glance
    case blink
    case squish
}

struct FlickEvent: Equatable, Sendable {
    let time: TimeInterval
    let kind: FlickEventKind

    init(time: TimeInterval, kind: FlickEventKind) {
        self.time = time
        self.kind = kind
    }
}

struct FlickMotionSample: Equatable, Sendable {
    let pose: FlickPose
    let isStill: Bool
    let velocity: FlickPose

    init(pose: FlickPose, isStill: Bool, velocity: FlickPose = .still) {
        self.pose = pose
        self.isStill = isStill
        self.velocity = velocity
    }
}

enum FlickField: CaseIterable, Equatable, Sendable {
    case gaze
    case gazeY
    case perk
    case tilt
    case blink
    case happy
    case scaleX
    case scaleY
    case lift
    case earBlend
}

private struct FlickSpringSegment: Equatable, Sendable {
    let start: TimeInterval
    let duration: TimeInterval
    let from: CGFloat
    let initialVelocity: CGFloat
    let to: CGFloat

    func value(at time: TimeInterval) -> CGFloat {
        if time <= start {
            return from
        }
        if duration <= 0 || time >= start + duration {
            return to
        }
        return SettleSpring.position(
            from: from,
            to: to,
            initialVelocity: initialVelocity,
            at: time - start,
            duration: duration
        )
    }

    func velocity(at time: TimeInterval) -> CGFloat {
        if time <= start {
            return initialVelocity
        }
        if duration <= 0 || time >= start + duration {
            return 0
        }
        return SettleSpring.velocity(
            from: from,
            to: to,
            initialVelocity: initialVelocity,
            at: time - start,
            duration: duration
        )
    }
}

private struct FlickTrack: Equatable, Sendable {
    var held: CGFloat
    var segments: [FlickSpringSegment]

    init(initial: CGFloat) {
        self.held = initial
        self.segments = []
    }

    func sample(at time: TimeInterval) -> (value: CGFloat, velocity: CGFloat) {
        guard let active = segments.last(where: { $0.start <= time }) else {
            return (held, 0)
        }
        return (active.value(at: time), active.velocity(at: time))
    }

    func isStill(at time: TimeInterval) -> Bool {
        if segments.contains(where: { $0.start > time }) {
            return false
        }
        guard let active = segments.last(where: { $0.start <= time }) else {
            return true
        }
        if active.duration <= 0 || time >= active.start + active.duration {
            return true
        }
        if active.from == active.to && active.initialVelocity == 0 {
            return true
        }
        return false
    }

    mutating func prune(at time: TimeInterval) {
        while let first = segments.first,
              first.start + first.duration <= time {
            held = first.to
            segments.removeFirst()
        }
    }

    mutating func clearFuture(at time: TimeInterval) {
        segments.removeAll { $0.start >= time }
    }

    mutating func retarget(
        to target: CGFloat,
        at time: TimeInterval,
        duration: TimeInterval
    ) {
        let current = sample(at: time)
        clearFuture(at: time)
        if current.value == target && current.velocity == 0 {
            return
        }
        segments.append(
            FlickSpringSegment(
                start: time,
                duration: max(0, duration),
                from: current.value,
                initialVelocity: current.velocity,
                to: target
            )
        )
    }

    mutating func scheduleFuture(
        to target: CGFloat,
        at time: TimeInterval,
        duration: TimeInterval
    ) {
        let current = sample(at: time)
        segments.removeAll { $0.start >= time }
        if current.value == target && current.velocity == 0 {
            return
        }
        segments.append(
            FlickSpringSegment(
                start: time,
                duration: max(0, duration),
                from: current.value,
                initialVelocity: current.velocity,
                to: target
            )
        )
    }
}

struct FlickPerformer: Equatable, Sendable {
    private(set) var reduceMotion: Bool
    private var tracks: [FlickField: FlickTrack]
    private var finalPose: FlickPose

    init(reduceMotion: Bool = false) {
        self.reduceMotion = reduceMotion
        self.tracks = Self.emptyTracks()
        self.finalPose = .still
    }

    private static func emptyTracks() -> [FlickField: FlickTrack] {
        var result: [FlickField: FlickTrack] = [:]
        for field in FlickField.allCases {
            result[field] = FlickTrack(initial: initialValue(for: field))
        }
        return result
    }

    private static func initialValue(for field: FlickField) -> CGFloat {
        switch field {
        case .scaleX, .scaleY:
            return 1
        default:
            return 0
        }
    }

    private static func value(of pose: FlickPose, for field: FlickField) -> CGFloat {
        switch field {
        case .gaze: return pose.gaze
        case .gazeY: return pose.gazeY
        case .perk: return pose.perk
        case .tilt: return pose.tilt
        case .blink: return pose.blink
        case .happy: return pose.happy
        case .scaleX: return pose.scaleX
        case .scaleY: return pose.scaleY
        case .lift: return pose.lift
        case .earBlend: return pose.earBlend
        }
    }

    private static func pose(from values: [FlickField: CGFloat]) -> FlickPose {
        FlickPose(
            gaze: values[.gaze] ?? 0,
            gazeY: values[.gazeY] ?? 0,
            perk: values[.perk] ?? 0,
            tilt: values[.tilt] ?? 0,
            blink: values[.blink] ?? 0,
            happy: values[.happy] ?? 0,
            scaleX: values[.scaleX] ?? 1,
            scaleY: values[.scaleY] ?? 1,
            lift: values[.lift] ?? 0,
            earBlend: values[.earBlend] ?? 0
        )
    }

    func sample(at time: TimeInterval) -> FlickMotionSample {
        if reduceMotion {
            return FlickMotionSample(pose: finalPose, isStill: true)
        }
        var values: [FlickField: CGFloat] = [:]
        var velocities: [FlickField: CGFloat] = [:]
        var still = true
        for field in FlickField.allCases {
            let track = tracks[field] ?? FlickTrack(initial: Self.initialValue(for: field))
            let sampled = track.sample(at: time)
            values[field] = sampled.value
            velocities[field] = sampled.velocity
            if !track.isStill(at: time) {
                still = false
            }
        }
        return FlickMotionSample(
            pose: Self.pose(from: values),
            isStill: still,
            velocity: Self.pose(from: velocities)
        )
    }

    func isStill(at time: TimeInterval) -> Bool {
        sample(at: time).isStill
    }

    var retainedSegmentCount: Int {
        tracks.values.reduce(0) { $0 + $1.segments.count }
    }

    mutating func setInitialState(_ state: FlickState) {
        let target = FlickPose.target(for: state)
        finalPose = target
        tracks = Self.emptyTracks()
        for field in FlickField.allCases {
            tracks[field] = FlickTrack(initial: Self.value(of: target, for: field))
        }
    }

    mutating func prune(at time: TimeInterval) {
        for field in FlickField.allCases {
            tracks[field]?.prune(at: time)
        }
    }

    mutating func cancelPendingReturns(at time: TimeInterval) {
        clearAllFuture(at: time)
    }

    mutating func setReduceMotion(_ value: Bool, at time: TimeInterval = 0) {
        guard value != reduceMotion else {
            return
        }
        if value {
            reduceMotion = true
            tracks = Self.emptyTracks()
            for field in FlickField.allCases {
                tracks[field] = FlickTrack(initial: Self.value(of: finalPose, for: field))
            }
        } else {
            reduceMotion = false
            tracks = Self.emptyTracks()
            for field in FlickField.allCases {
                tracks[field] = FlickTrack(initial: Self.value(of: finalPose, for: field))
            }
        }
    }

    mutating func receive(_ event: FlickEvent) {
        let time = event.time
        prune(at: time)
        switch event.kind {
        case .state(let state):
            receiveState(state, at: time)
        case .glance:
            receiveGlance(at: time)
        case .blink:
            receiveBlink(at: time)
        case .squish:
            receiveSquish(at: time)
        }
    }

    mutating func receive(_ kind: FlickEventKind, at time: TimeInterval) {
        receive(FlickEvent(time: time, kind: kind))
    }

    private mutating func receiveState(_ state: FlickState, at time: TimeInterval) {
        let target = FlickPose.target(for: state)
        finalPose = target
        if reduceMotion {
            tracks = Self.emptyTracks()
            for field in FlickField.allCases {
                tracks[field] = FlickTrack(initial: Self.value(of: target, for: field))
            }
            return
        }
        clearAllFuture(at: time)
        switch state {
        case .idle, .listening, .working, .needsInput, .offline, .away:
            applyTargets(target, at: time, defaultDuration: InteractionMotion.settle.duration)
        case .thinking:
            let current = sample(at: time).pose
            var initial = target
            initial.tilt = current.tilt
            applyTargets(initial, at: time, defaultDuration: InteractionMotion.settle.duration)
            tracks[.tilt]?.scheduleFuture(
                to: target.tilt,
                at: time + 0.08,
                duration: InteractionMotion.settle.duration
            )
        case .done:
            var initial = target
            initial.scaleY = target.scaleY * 0.935
            applyTargets(
                initial,
                at: time,
                durations: [
                    .happy: InteractionMotion.swap.duration,
                    .scaleY: InteractionMotion.press.duration,
                ],
                defaultDuration: InteractionMotion.swap.duration
            )
            let liftTime = time + InteractionMotion.press.duration
            let lift = target.lift - 4
            tracks[.lift]?.scheduleFuture(
                to: lift,
                at: liftTime,
                duration: InteractionMotion.swap.duration
            )
            tracks[.scaleY]?.scheduleFuture(
                to: target.scaleY,
                at: liftTime,
                duration: InteractionMotion.swap.duration
            )
            let landTime = liftTime + InteractionMotion.swap.duration
            tracks[.lift]?.scheduleFuture(
                to: target.lift,
                at: landTime,
                duration: InteractionMotion.settle.duration
            )
            let pressTime = time + 0.58
            tracks[.scaleY]?.scheduleFuture(
                to: target.scaleY * 0.972,
                at: pressTime,
                duration: InteractionMotion.press.duration
            )
            tracks[.scaleY]?.scheduleFuture(
                to: target.scaleY,
                at: pressTime + InteractionMotion.press.duration,
                duration: InteractionMotion.swap.duration
            )
        }
    }

    private mutating func receiveGlance(at time: TimeInterval) {
        if reduceMotion {
            return
        }
        clearAllFuture(at: time)
        var targets = finalPose
        targets.gaze = finalPose.gaze + FlickGeometry.glanceDistance
        applyTargets(
            targets,
            at: time,
            durations: [.gaze: 0.35],
            defaultDuration: InteractionMotion.settle.duration
        )
        tracks[.gaze]?.scheduleFuture(
            to: finalPose.gaze,
            at: time + 0.95,
            duration: 0.35
        )
    }

    private mutating func receiveBlink(at time: TimeInterval) {
        if reduceMotion {
            return
        }
        clearAllFuture(at: time)
        var targets = finalPose
        targets.blink = 1
        applyTargets(
            targets,
            at: time,
            durations: [.blink: InteractionMotion.press.duration],
            defaultDuration: InteractionMotion.swap.duration
        )
        tracks[.blink]?.scheduleFuture(
            to: finalPose.blink,
            at: time + InteractionMotion.press.duration,
            duration: InteractionMotion.press.duration
        )
    }

    private mutating func receiveSquish(at time: TimeInterval) {
        if reduceMotion {
            return
        }
        clearAllFuture(at: time)
        var targets = finalPose
        targets.scaleX = finalPose.scaleX * 1.065
        targets.scaleY = finalPose.scaleY * 0.885
        applyTargets(
            targets,
            at: time,
            durations: [
                .scaleX: InteractionMotion.press.duration,
                .scaleY: InteractionMotion.press.duration,
            ],
            defaultDuration: InteractionMotion.swap.duration
        )
        let releaseTime = time + InteractionMotion.press.duration
        tracks[.scaleX]?.scheduleFuture(
            to: finalPose.scaleX,
            at: releaseTime,
            duration: InteractionMotion.settle.duration
        )
        tracks[.scaleY]?.scheduleFuture(
            to: finalPose.scaleY,
            at: releaseTime,
            duration: InteractionMotion.settle.duration
        )
    }

    private mutating func clearAllFuture(at time: TimeInterval) {
        for field in FlickField.allCases {
            tracks[field]?.clearFuture(at: time)
        }
    }

    private mutating func applyTargets(
        _ targets: FlickPose,
        at time: TimeInterval,
        durations: [FlickField: TimeInterval] = [:],
        defaultDuration: TimeInterval
    ) {
        for field in FlickField.allCases {
            let duration = durations[field] ?? defaultDuration
            tracks[field]?.retarget(
                to: Self.value(of: targets, for: field),
                at: time,
                duration: duration
            )
        }
    }
}
