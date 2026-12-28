import CoreGraphics
import SwiftUI

private enum FlickEyeMood: Equatable, Sendable {
    case open
    case curious
    case happy
    case wink
    case rest
    case working
    case needsInput
    case offline
}

struct FlickView: View {
    let look: FlickLook
    var state: FlickState = .idle
    let width: CGFloat
    var monochrome = false
    var tinted = false
    var tint: StyleChannels? = nil
    var isInteractive = false
    var accessibilityText: String? = nil
    var externalEvent: FlickEventKind? = nil
    var externalEventToken = 0

    @Environment(\.style) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var performer = FlickPerformer()
    @State private var isAnimating = false
    @State private var hasAppeared = false
    @State private var lastState: FlickState
    @State private var lastReduceMotion: Bool
    @State private var earTransition: FlickEarTransition?
    @State private var plushEars: FlickEars

    init(
        look: FlickLook,
        state: FlickState = .idle,
        width: CGFloat,
        monochrome: Bool = false,
        tinted: Bool = false,
        tint: StyleChannels? = nil,
        isInteractive: Bool = false,
        accessibilityText: String? = nil,
        externalEvent: FlickEventKind? = nil,
        externalEventToken: Int = 0
    ) {
        self.look = look
        self.state = state
        self.width = width
        self.monochrome = monochrome
        self.tinted = tinted
        self.tint = tint
        self.isInteractive = isInteractive
        self.accessibilityText = accessibilityText
        self.externalEvent = externalEvent
        self.externalEventToken = externalEventToken
        self._lastState = State(initialValue: state)
        self._lastReduceMotion = State(initialValue: false)
        self._plushEars = State(initialValue: state == .idle
            ? look.ears
            : (state == .away ? .flop : .out))
    }

    private var targetEars: FlickEars {
        if state == .idle {
            return look.ears
        }
        return state == .away ? .flop : .out
    }

    private var eyeMood: FlickEyeMood {
        switch look.expression(for: state) {
        case .personal(let mood, _):
            switch mood {
            case .open:
                return .open
            case .curious:
                return .curious
            case .happy:
                return .happy
            case .wink:
                return .wink
            case .rest:
                return .rest
            }
        case .live(let liveState):
            switch liveState {
            case .idle, .listening, .thinking, .done:
                return .open
            case .working:
                return .working
            case .needsInput:
                return .needsInput
            case .offline:
                return .offline
            case .away:
                return .rest
            }
        }
    }

    private var plan: FlickRenderPlan {
        look.renderPlan(
            width: width,
            monochrome: monochrome,
            tinted: tinted
        )
    }

    private var bodyColor: StyleChannels {
        if plan.isMonochrome {
            return tint ?? style.ink
        }
        return FlickPalette.bodyFill(
            for: look.color,
            scheme: style.scheme
        )
    }

    private var prefetchKey: PlushKey? {
        guard plan.texture == .plush, !plan.isMonochrome else {
            return nil
        }
        return PlushKey(
            color: look.color,
            scheme: style.scheme,
            ears: targetEars,
            pixelSize: PlushKey.pixelSize(
                width: width,
                displayScale: style.displayScale
            )
        )
    }

    var body: some View {
        TimelineView(
            .animation(
                minimumInterval: nil,
                paused: !isAnimating || reduceMotion
            )
        ) { context in
            let now = context.date.timeIntervalSinceReferenceDate
            let sample = performer.sample(at: now)
            let earStill = earTransition?.isStill(at: now) ?? true
            let overallStill = sample.isStill && earStill
            FlickDrawing(
                look: look,
                mood: eyeMood,
                pose: sample.pose,
                plan: plan,
                width: width,
                bodyColor: bodyColor,
                baseEarCubics: currentEarCubics(at: now),
                plushEars: plushEars,
                accessoryEars: plan.texture == .plush ? plushEars : targetEars
            )
            .onChange(of: overallStill) { _, still in
                if still {
                    let time = Date().timeIntervalSinceReferenceDate
                    performer.prune(at: time)
                    if isAnimating {
                        isAnimating = false
                    }
                }
            }
            .onChange(of: earStill) { _, still in
                if still, earTransition != nil {
                    earTransition = nil
                    plushEars = targetEars
                    let time = Date().timeIntervalSinceReferenceDate
                    let current = performer.sample(at: time)
                    isAnimating = !current.isStill && !reduceMotion
                }
            }
        }
        .frame(width: width, height: width, alignment: .topLeading)
        .contentShape(Rectangle())
        .onTapGesture {
            guard isInteractive else {
                return
            }
            receive(.squish)
        }
        .onAppear {
            configureIfNeeded()
        }
        .onChange(of: state) { _, newValue in
            guard newValue != lastState else {
                return
            }
            lastState = newValue
            receive(.state(newValue))
        }
        .onChange(of: targetEars) { oldEars, newEars in
            guard hasAppeared else {
                return
            }
            let now = Date().timeIntervalSinceReferenceDate
            if reduceMotion {
                earTransition = nil
                plushEars = newEars
                let sample = performer.sample(at: now)
                isAnimating = !sample.isStill && !reduceMotion
                return
            }
            let from = earTransition?.cubics(at: now)
                ?? FlickGeometry.outline(for: oldEars)
            let to = FlickGeometry.outline(for: newEars)
            earTransition = FlickEarTransition(
                from: from,
                to: to,
                startTime: now,
                duration: InteractionMotion.settle.duration,
                reduceMotion: false
            )
            isAnimating = true
        }
        .onChange(of: reduceMotion) { _, newValue in
            guard newValue != lastReduceMotion else {
                return
            }
            lastReduceMotion = newValue
            let now = Date().timeIntervalSinceReferenceDate
            performer.setReduceMotion(newValue, at: now)
            if newValue {
                earTransition = nil
                plushEars = targetEars
                isAnimating = false
            } else {
                let sample = performer.sample(at: now)
                isAnimating = !sample.isStill
            }
        }
        .onChange(of: externalEventToken) { _, _ in
            guard let externalEvent else {
                return
            }
            receive(externalEvent)
        }
        .task(id: prefetchKey) {
            await prefetchPlushIfNeeded()
        }
        .onDisappear {
            let now = Date().timeIntervalSinceReferenceDate
            performer.cancelPendingReturns(at: now)
            earTransition = nil
            isAnimating = false
            hasAppeared = false
        }
        .modifier(FlickAccessibilityModifier(
            text: accessibilityText,
            interactive: isInteractive
        ))
    }

    private func currentEarCubics(at time: TimeInterval) -> [FlickCubic] {
        if plan.texture == .plush {
            return FlickGeometry.outline(for: plushEars)
        }
        if let earTransition {
            return earTransition.cubics(at: time)
        }
        return FlickGeometry.outline(for: targetEars)
    }

    @MainActor
    private func prefetchPlushIfNeeded() async {
        guard let prefetchKey else {
            return
        }
        await PlushCache.shared.load(prefetchKey)
    }

    private func configureIfNeeded() {
        guard !hasAppeared else {
            return
        }
        hasAppeared = true
        lastReduceMotion = reduceMotion
        lastState = state
        performer = FlickPerformer(reduceMotion: reduceMotion)
        performer.setInitialState(state)
        let ears = targetEars
        plushEars = ears
        earTransition = nil
        isAnimating = false
    }

    private func receive(_ kind: FlickEventKind) {
        let now = Date().timeIntervalSinceReferenceDate
        performer.receive(kind, at: now)
        let sample = performer.sample(at: now)
        isAnimating = !sample.isStill && !reduceMotion
    }
}

private struct FlickAccessibilityModifier: ViewModifier {
    let text: String?
    let interactive: Bool

    func body(content: Content) -> some View {
        if let text {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(text)
                .accessibilityAddTraits(interactive ? [.isButton, .isImage] : .isImage)
        } else {
            content
                .accessibilityHidden(true)
        }
    }
}

private struct FlickCubicShape: Shape {
    let cubics: [FlickCubic]

    nonisolated func path(in rect: CGRect) -> Path {
        FlickPathBuilder.bodyPath(cubics)
    }
}

private struct FlickPaperShape: Shape {
    let cubics: [FlickCubic]
    let eyes: [FlickEyeLayout]

    nonisolated func path(in rect: CGRect) -> Path {
        var path = FlickPathBuilder.bodyPath(cubics)
        for eye in eyes {
            if eye.isCurve {
                path.addPath(
                    FlickEyePath.strokedArc(eye)
                )
            } else {
                let capsuleRect = CGRect(
                    x: -eye.size.width / 2,
                    y: -eye.size.height / 2,
                    width: eye.size.width,
                    height: eye.size.height
                )
                let capsule = Path(
                    roundedRect: capsuleRect,
                    cornerRadius: min(eye.size.width, eye.size.height) / 2,
                    style: .circular
                )
                path.addPath(
                    capsule.applying(FlickEyePath.transform(for: eye))
                )
            }
        }
        return path
    }
}

private enum FlickPathBuilder {
    static func bodyPath(_ cubics: [FlickCubic]) -> Path {
        var path = Path()
        guard let first = cubics.first else {
            return path
        }
        path.move(to: first.from)
        for cubic in cubics {
            path.addCurve(
                to: cubic.to,
                control1: cubic.control1,
                control2: cubic.control2
            )
        }
        path.closeSubpath()
        return path
    }

    static func straightCubic(from start: CGPoint, to end: CGPoint) -> FlickCubic {
        FlickGeometry.straightCubic(from: start, to: end)
    }
}

private struct FlickEyeLayout: Equatable, Sendable {
    let center: CGPoint
    let size: CGSize
    let rotation: Angle
    let isCurve: Bool
    let curveBend: CGFloat
    let localX: CGFloat
    let localY: CGFloat
    let groupOrigin: CGPoint
}

private enum FlickEyePath {
    static func transform(for eye: FlickEyeLayout) -> CGAffineTransform {
        let angle = CGFloat(eye.rotation.radians)
        let cosine = cos(angle)
        let sine = sin(angle)
        return CGAffineTransform(
            a: cosine,
            b: sine,
            c: -sine,
            d: cosine,
            tx: eye.center.x,
            ty: eye.center.y
        )
    }

    static func arc(_ layout: FlickEyeLayout) -> Path {
        let scale = FlickGeometry.eyeGroupScale
        let angle = FlickGeometry.eyeGroupRotation
        let half: CGFloat = 4.5
        let bend = layout.curveBend
        let origin = layout.groupOrigin
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let sx = x * scale
            let sy = y * scale
            return CGPoint(
                x: origin.x + sx * cos(angle) - sy * sin(angle),
                y: origin.y + sx * sin(angle) + sy * cos(angle)
            )
        }
        let start = point(layout.localX - half, layout.localY + bend)
        let control = point(layout.localX, layout.localY - 7 * bend)
        let end = point(layout.localX + half, layout.localY + bend)
        return Path { path in
            path.move(to: start)
            path.addQuadCurve(to: end, control: control)
        }
    }

    static func strokedArc(_ layout: FlickEyeLayout) -> Path {
        arc(layout).strokedPath(
            StrokeStyle(
                lineWidth: 3.4 * FlickGeometry.eyeGroupScale,
                lineCap: .round,
                lineJoin: .round
            )
        )
    }
}

private struct FlickDrawing: View {
    let look: FlickLook
    let mood: FlickEyeMood
    let pose: FlickPose
    let plan: FlickRenderPlan
    let width: CGFloat
    let bodyColor: StyleChannels
    let baseEarCubics: [FlickCubic]
    let plushEars: FlickEars
    let accessoryEars: FlickEars

    @Environment(\.style) private var style
    @State private var plushVersion = 0

    private var cubics: [FlickCubic] {
        FlickGeometry.outline(base: baseEarCubics, pose: pose)
    }

    private var eyeLayouts: [FlickEyeLayout] {
        Self.makeEyeLayouts(mood: mood, pose: pose)
    }

    private var eyeColor: StyleChannels {
        FlickPalette.eye(for: look.color, scheme: style.scheme)
    }

    private var accessoryColor: StyleChannels {
        FlickPalette.accessory(for: look.color, scheme: style.scheme)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            bodyLayer
            if plan.showsAccessory {
                accessoryLayer
            }
            if plan.texture != .paper {
                eyeLayer
            }
        }
        .frame(width: 100, height: 100, alignment: .topLeading)
        .scaleEffect(
            x: pose.scaleX,
            y: pose.scaleY,
            anchor: UnitPoint(x: FlickGeometry.footPivot.x / 100, y: FlickGeometry.footPivot.y / 100)
        )
        .offset(y: pose.lift)
        .rotationEffect(
            .degrees(Double(FlickGeometry.baseRotation + pose.tilt)),
            anchor: UnitPoint(
                x: FlickGeometry.bodyPivot.x / 100,
                y: FlickGeometry.bodyPivot.y / 100
            )
        )
        .scaleEffect(max(width, 1) / 100, anchor: .topLeading)
        .frame(width: width, height: width, alignment: .topLeading)
        .clipped()
    }

    @ViewBuilder
    private var bodyLayer: some View {
        switch plan.texture {
        case .paper:
            FlickPaperShape(cubics: cubics, eyes: eyeLayouts)
                .fill(bodyColor.color, style: FillStyle(eoFill: true))
        case .matte:
            matteBody
        case .plush:
            plushBody
        }
    }

    private var matteBody: some View {
        let stops = FlickPalette.stops(for: look.color, scheme: style.scheme)
        let gradient = Gradient(stops: [
            Gradient.Stop(color: stops[0].color, location: 0),
            Gradient.Stop(color: stops[1].color, location: 0.46),
            Gradient.Stop(color: stops[2].color, location: 0.82),
            Gradient.Stop(color: stops[3].color, location: 1),
        ])
        let shape = FlickCubicShape(cubics: cubics)
        return ZStack(alignment: .topLeading) {
            shape.fill(
                RadialGradient(
                    gradient: gradient,
                    center: UnitPoint(x: 0.39, y: 0.07),
                    startRadius: 0,
                    endRadius: 90
                )
            )
            shape
                .stroke(FlickPalette.rim.color(for: style.scheme).color, lineWidth: 1.6)
                .clipShape(FlickCubicShape(cubics: cubics))
        }
        .frame(width: 100, height: 100, alignment: .topLeading)
    }

    private var plushKey: PlushKey {
        PlushKey(
            color: look.color,
            scheme: style.scheme,
            ears: plushEars,
            pixelSize: PlushKey.pixelSize(
                width: width,
                displayScale: style.displayScale
            )
        )
    }

    @ViewBuilder
    private var plushBody: some View {
        let key = plushKey
        let _ = plushVersion
        if let layers = PlushCache.shared.layers(for: key) {
            PlushLayersView(
                layers: layers,
                pose: pose
            )
            .frame(width: 100, height: 100, alignment: .topLeading)
        } else {
            matteBody
                .task(id: key) {
                    await PlushCache.shared.load(key)
                    guard !Task.isCancelled else {
                        return
                    }
                    await MainActor.run {
                        plushVersion += 1
                    }
                }
        }
    }

    @ViewBuilder
    private var accessoryLayer: some View {
        switch plan.detail {
        case .bare:
            EmptyView()
        case .dots:
            ZStack(alignment: .topLeading) {
                ForEach(FlickGeometry.dotCircles().indices, id: \.self) { index in
                    let circle = FlickGeometry.dotCircles()[index]
                    Circle()
                        .fill(accessoryColor.color)
                        .frame(width: circle.diameter, height: circle.diameter)
                        .position(circle.center)
                }
            }
            .frame(width: 100, height: 100, alignment: .topLeading)
        case .clips:
            ZStack(alignment: .topLeading) {
                Path { path in
                    for segment in FlickGeometry.clipSegments(for: accessoryEars) {
                        path.move(to: segment.start)
                        path.addLine(to: segment.end)
                    }
                }
                .stroke(
                    accessoryColor.color,
                    style: StrokeStyle(lineWidth: 3.3, lineCap: .round)
                )
            }
            .frame(width: 100, height: 100, alignment: .topLeading)
        case .dip:
            FlickCubicShape(cubics: FlickGeometry.dipOutline)
                .fill(accessoryColor.color.opacity(0.79))
                .clipShape(FlickCubicShape(cubics: cubics))
                .frame(width: 100, height: 100, alignment: .topLeading)
        }
    }

    private var eyeLayer: some View {
        let layouts = eyeLayouts
        return ZStack(alignment: .topLeading) {
            ForEach(layouts.indices, id: \.self) { index in
                let layout = layouts[index]
                if layout.isCurve {
                    arcView(layout)
                } else {
                    ZStack {
                        if plan.texture == .plush && width >= 96 && !plan.isMonochrome {
                            Capsule()
                                .fill(FlickPalette.eyeShade.color(for: style.scheme).color)
                                .frame(
                                    width: layout.size.width + 0.9 * FlickGeometry.eyeGroupScale,
                                    height: layout.size.height + 1.0 * FlickGeometry.eyeGroupScale
                                )
                                .offset(y: 0.4 * FlickGeometry.eyeGroupScale)
                        }
                        Capsule()
                            .fill(eyeColor.color)
                            .frame(width: layout.size.width, height: layout.size.height)
                    }
                    .rotationEffect(layout.rotation)
                    .position(layout.center)
                }
            }
        }
        .frame(width: 100, height: 100, alignment: .topLeading)
    }

    private func arcView(_ layout: FlickEyeLayout) -> some View {
        FlickEyePath.arc(layout)
            .stroke(
                eyeColor.color,
                style: StrokeStyle(
                    lineWidth: 3.4 * FlickGeometry.eyeGroupScale,
                    lineCap: .round,
                    lineJoin: .round
                )
            )
            .frame(width: 100, height: 100, alignment: .topLeading)
    }

    private static func makeEyeLayouts(
        mood: FlickEyeMood,
        pose: FlickPose
    ) -> [FlickEyeLayout] {
        let origin = CGPoint(
            x: FlickGeometry.eyeGroupCenter.x + pose.gaze,
            y: FlickGeometry.eyeGroupCenter.y + pose.gazeY
        )
        let scale = FlickGeometry.eyeGroupScale
        let angle = FlickGeometry.eyeGroupRotation
        var result: [FlickEyeLayout] = []
        for eyeIndex in 0..<2 {
            var x: CGFloat = eyeIndex == 0 ? -6.25 : 7.25
            var y: CGFloat = 0
            var w: CGFloat = 7.5
            var h: CGFloat = 12
            switch mood {
            case .curious:
                x = eyeIndex == 0 ? -7 : 7
                w = 8.6
                h = 8.6
            case .needsInput:
                y = eyeIndex == 0 ? 1 : -2
                h = eyeIndex == 0 ? 8 : 13
            case .offline:
                w = 8.5
                h = 3.25
                y = 2
            case .working:
                h = 8.5
                y = -0.4
            case .wink:
                if eyeIndex == 1 {
                    h = 3.4
                    w = 11
                    x = 8
                }
            case .open, .happy, .rest:
                break
            }
            let rawBend: CGFloat
            switch mood {
            case .happy:
                rawBend = 1
            case .rest:
                rawBend = -1
            case .open, .curious, .wink, .working, .needsInput, .offline:
                rawBend = pose.happy
            }
            var curveBend: CGFloat? = nil
            let hasFixedCurve = mood == .happy || mood == .rest
            if abs(rawBend) > 0.001 {
                let magnitude = min(1, abs(rawBend))
                if !hasFixedCurve && magnitude < 0.48 {
                    let phase = magnitude / 0.48
                    w += 4.9 * phase
                    h = 12 - 8.6 * phase
                } else {
                    let adjusted = hasFixedCurve
                        ? magnitude
                        : (magnitude - 0.48) / 0.52
                    curveBend = (rawBend < 0 ? -1 : 1) * adjusted
                }
            }
            if curveBend == nil {
                let blink = min(1, max(0, pose.blink))
                h = h + (2.4 - h) * blink
            }
            let localX = x * scale
            let localY = y * scale
            let rx = localX * cos(angle) - localY * sin(angle)
            let ry = localX * sin(angle) + localY * cos(angle)
            result.append(
                FlickEyeLayout(
                    center: CGPoint(x: origin.x + rx, y: origin.y + ry),
                    size: CGSize(width: w * scale, height: h * scale),
                    rotation: Angle.radians(Double(angle)),
                    isCurve: curveBend != nil,
                    curveBend: curveBend ?? 0,
                    localX: x,
                    localY: y,
                    groupOrigin: origin
                )
            )
        }
        return result
    }
}

private struct PlushLayersView: View {
    let layers: PlushLayers
    let pose: FlickPose

    var body: some View {
        ZStack(alignment: .topLeading) {
            Image(decorative: layers.body.image, scale: 1, orientation: .up)
                .resizable()
                .interpolation(.high)
                .frame(width: 100, height: 100, alignment: .topLeading)
            Image(decorative: layers.ear.image, scale: 1, orientation: .up)
                .resizable()
                .interpolation(.high)
                .frame(width: 100, height: 100, alignment: .topLeading)
                .rotationEffect(
                    .degrees(-9 * Double(pose.perk)),
                    anchor: UnitPoint(
                        x: layers.earRoot.x / 100,
                        y: layers.earRoot.y / 100
                    )
                )
        }
        .frame(width: 100, height: 100, alignment: .topLeading)
    }
}

private struct PlushKey: Hashable, Sendable {
    let color: FlickColor
    let scheme: InterfaceColorScheme
    let ears: FlickEars
    let pixelSize: Int

    static func pixelSize(width: CGFloat, displayScale: CGFloat) -> Int {
        min(800, max(64, Int((width * max(1, displayScale)).rounded())))
    }
}

private struct PlushBitmap: Sendable {
    let width: Int
    let height: Int
    let data: Data

    func makeImage() -> PlushImage? {
        let pixelData = data
        let space = CGColorSpaceCreateDeviceRGB()
        return pixelData.withUnsafeBytes { raw -> PlushImage? in
            guard let context = CGContext(
                data: UnsafeMutableRawPointer(mutating: raw.baseAddress),
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ), let image = context.makeImage() else {
                return nil
            }
            return PlushImage(image: image, data: pixelData)
        }
    }
}

private struct PlushImage {
    let image: CGImage
    let data: Data
}

private struct PlushRasterResult: Sendable {
    let body: PlushBitmap
    let ear: PlushBitmap
    let earRoot: CGPoint
}

private struct PlushLayers {
    let body: PlushImage
    let ear: PlushImage
    let earRoot: CGPoint
}

private enum PlushRasterizer {
    static func render(key: PlushKey) -> PlushRasterResult? {
        let layers = FlickGeometry.plushLayerCubics(for: key.ears)
        let base = FlickPalette.bodyFill(for: key.color, scheme: key.scheme)
        let light = FlickPalette.fiberLight.color(for: key.scheme)
        let dark = FlickPalette.fiberDark.color(for: key.scheme)
        let rim = FlickPalette.rim.color(for: key.scheme)
        let colorIndex = FlickColor.allCases.firstIndex(of: key.color) ?? 0
        let seed = UInt64(colorIndex * 257 + 1)
            ^ UInt64(key.ears.outlineIndex * 7919)
            ^ UInt64(key.scheme == .dark ? 37 : 17)
        guard let body = renderLayer(
            cubics: layers.body,
            pixel: key.pixelSize,
            base: base,
            light: light,
            dark: dark,
            rim: rim,
            seed: seed
        ), let ear = renderLayer(
            cubics: layers.ear,
            pixel: key.pixelSize,
            base: base,
            light: light,
            dark: dark,
            rim: rim,
            seed: seed &+ 1013
        ) else {
            return nil
        }
        return PlushRasterResult(body: body, ear: ear, earRoot: layers.root)
    }

    private static func renderLayer(
        cubics: [FlickCubic],
        pixel: Int,
        base: StyleChannels,
        light: StyleChannels,
        dark: StyleChannels,
        rim: StyleChannels,
        seed: UInt64
    ) -> PlushBitmap? {
        var bytes = [UInt8](repeating: 0, count: pixel * pixel * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let success = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: pixel,
                height: pixel,
                bitsPerComponent: 8,
                bytesPerRow: pixel * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            let scale = CGFloat(pixel) / 100
            context.translateBy(x: 0, y: CGFloat(pixel))
            context.scaleBy(x: scale, y: -scale)
            base.applyFill(to: context)
            addPath(cubics, to: context)
            context.fillPath()

            context.saveGState()
            addPath(cubics, to: context)
            context.clip()
            var random = LCG(seed: seed)
            let strandCount = max(90, pixel / 2)
            context.setLineCap(.round)
            for index in 0..<strandCount {
                let x = CGFloat(random.nextUnit()) * 110 - 5
                let y = CGFloat(random.nextUnit()) * 110 - 5
                let angle = CGFloat(random.nextUnit()) * .pi * 2
                let length = 1.5 + CGFloat(random.nextUnit()) * 5.5
                let curve = (CGFloat(random.nextUnit()) - 0.5) * length * 0.5
                let start = CGPoint(x: x, y: y)
                let end = CGPoint(
                    x: x + cos(angle) * length,
                    y: y + sin(angle) * length
                )
                let control = CGPoint(
                    x: x + cos(angle) * length * 0.5 - sin(angle) * curve,
                    y: y + sin(angle) * length * 0.5 + cos(angle) * curve
                )
                let useLight = index % 2 == 0
                let tone = useLight ? light : dark
                let alpha = tone.alpha * (0.35 + CGFloat(random.nextUnit()) * 0.65)
                tone.applyStroke(to: context, alpha: alpha)
                context.setLineWidth(0.28 + CGFloat(random.nextUnit()) * 0.62)
                context.move(to: start)
                context.addQuadCurve(to: end, control: control)
                context.strokePath()
            }
            rim.applyStroke(to: context)
            context.setLineWidth(1.1)
            addPath(cubics, to: context)
            context.strokePath()
            context.restoreGState()

            context.setLineCap(.round)
            let fringeCount = max(70, pixel / 3)
            for _ in 0..<fringeCount {
                let segmentIndex = Int(random.nextUnit() * 10) % cubics.count
                let t = CGFloat(random.nextUnit())
                let segment = cubics[segmentIndex]
                let point = Self.bezier(segment, t: t)
                let tangent = Self.bezierDerivative(segment, t: t)
                let length = sqrt(tangent.x * tangent.x + tangent.y * tangent.y)
                guard length > 0.001 else {
                    continue
                }
                var nx = -tangent.y / length
                var ny = tangent.x / length
                let awayX = point.x - 50
                let awayY = point.y - 52
                if nx * awayX + ny * awayY < 0 {
                    nx = -nx
                    ny = -ny
                }
                let tuftLength = 0.5 + CGFloat(random.nextUnit()) * 2.0
                let jitter = (CGFloat(random.nextUnit()) - 0.5) * 1.4
                let end = CGPoint(
                    x: point.x + nx * tuftLength + (-ny) * jitter,
                    y: point.y + ny * tuftLength + nx * jitter
                )
                let control = CGPoint(
                    x: point.x + nx * tuftLength * 0.5 + (-ny) * jitter * 0.3,
                    y: point.y + ny * tuftLength * 0.5 + nx * jitter * 0.3
                )
                let useLight = random.nextUnit() > 0.45
                let tone = useLight ? light : base
                tone.applyStroke(to: context, alpha: max(0.35, tone.alpha))
                context.setLineWidth(0.3 + CGFloat(random.nextUnit()) * 0.45)
                context.move(to: point)
                context.addQuadCurve(to: end, control: control)
                context.strokePath()
            }
            return true
        }
        guard success else {
            return nil
        }
        return PlushBitmap(
            width: pixel,
            height: pixel,
            data: Data(bytes)
        )
    }

    private static func addPath(_ cubics: [FlickCubic], to context: CGContext) {
        guard let first = cubics.first else {
            return
        }
        context.move(to: first.from)
        for cubic in cubics {
            context.addCurve(
                to: cubic.to,
                control1: cubic.control1,
                control2: cubic.control2
            )
        }
        context.closePath()
    }

    private static func bezier(_ cubic: FlickCubic, t: CGFloat) -> CGPoint {
        let mt = 1 - t
        let a = mt * mt * mt
        let b = 3 * mt * mt * t
        let c = 3 * mt * t * t
        let d = t * t * t
        return CGPoint(
            x: a * cubic.from.x + b * cubic.control1.x + c * cubic.control2.x + d * cubic.to.x,
            y: a * cubic.from.y + b * cubic.control1.y + c * cubic.control2.y + d * cubic.to.y
        )
    }

    private static func bezierDerivative(_ cubic: FlickCubic, t: CGFloat) -> CGPoint {
        let mt = 1 - t
        let x = 3 * mt * mt * (cubic.control1.x - cubic.from.x)
            + 6 * mt * t * (cubic.control2.x - cubic.control1.x)
            + 3 * t * t * (cubic.to.x - cubic.control2.x)
        let y = 3 * mt * mt * (cubic.control1.y - cubic.from.y)
            + 6 * mt * t * (cubic.control2.y - cubic.control1.y)
            + 3 * t * t * (cubic.to.y - cubic.control2.y)
        return CGPoint(x: x, y: y)
    }
}

@MainActor
private final class PlushCache {
    static let shared = PlushCache()
    private var storage: [PlushKey: PlushLayers] = [:]
    private var order: [PlushKey] = []
    private var jobs: [PlushKey: Task<PlushRasterResult?, Never>] = [:]
    private let limit = 16

    func layers(for key: PlushKey) -> PlushLayers? {
        storage[key]
    }

    func load(_ key: PlushKey) async {
        if storage[key] != nil {
            return
        }
        let job: Task<PlushRasterResult?, Never>
        if let existing = jobs[key] {
            job = existing
        } else {
            let created = Task.detached(priority: .userInitiated) {
                PlushRasterizer.render(key: key)
            }
            jobs[key] = created
            job = created
        }
        let result = await job.value
        jobs[key] = nil
        guard !Task.isCancelled, storage[key] == nil else {
            return
        }
        guard let result,
              let body = result.body.makeImage(),
              let ear = result.ear.makeImage() else {
            return
        }
        storage[key] = PlushLayers(
            body: body,
            ear: ear,
            earRoot: result.earRoot
        )
        order.append(key)
        if order.count > limit {
            let oldest = order.removeFirst()
            storage.removeValue(forKey: oldest)
        }
    }
}

private struct LCG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed &+ 11_400_714_819_323_198_485
    }

    mutating func nextUnit() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double((state >> 11) & 9_007_199_254_740_991) / 9_007_199_254_740_992
    }
}
