import Foundation
import SwiftUI
import TapsCore

enum Gaze: Equatable {
    case idle
    case scanning
    case connected
}

private func tapsMarkPoint(_ x: CGFloat, _ y: CGFloat, width: CGFloat) -> CGPoint {
    let scale = width / 815
    let angle = -10.0 * CGFloat.pi / 180
    let dx = x - 512
    let dy = y - 512
    let rotatedX = 512 + dx * cos(angle) - dy * sin(angle)
    let rotatedY = 512 + dx * sin(angle) + dy * cos(angle)
    let translatedX = rotatedX - 5
    let translatedY = rotatedY - 10
    return CGPoint(
        x: (translatedX - 107) * scale,
        y: (translatedY - 241) * scale
    )
}

private struct TapsMarkShape: Shape {
    let width: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: tapsMarkPoint(108, 535, width: width))
        path.addCurve(
            to: tapsMarkPoint(348, 262, width: width),
            control1: tapsMarkPoint(108, 364, width: width),
            control2: tapsMarkPoint(211, 262, width: width)
        )
        path.addCurve(
            to: tapsMarkPoint(490, 311, width: width),
            control1: tapsMarkPoint(415, 262, width: width),
            control2: tapsMarkPoint(465, 271, width: width)
        )
        path.addQuadCurve(
            to: tapsMarkPoint(490, 379, width: width),
            control: tapsMarkPoint(510, 343, width: width)
        )
        path.addCurve(
            to: tapsMarkPoint(460, 696, width: width),
            control1: tapsMarkPoint(431, 485, width: width),
            control2: tapsMarkPoint(415, 597, width: width)
        )
        path.addQuadCurve(
            to: tapsMarkPoint(400, 755, width: width),
            control: tapsMarkPoint(486, 755, width: width)
        )
        path.addLine(to: tapsMarkPoint(340, 755, width: width))
        path.addCurve(
            to: tapsMarkPoint(108, 535, width: width),
            control1: tapsMarkPoint(197, 755, width: width),
            control2: tapsMarkPoint(108, 677, width: width)
        )
        path.closeSubpath()

        path.move(to: tapsMarkPoint(506, 575, width: width))
        path.addCurve(
            to: tapsMarkPoint(751, 292, width: width),
            control1: tapsMarkPoint(506, 419, width: width),
            control2: tapsMarkPoint(622, 292, width: width)
        )
        path.addCurve(
            to: tapsMarkPoint(898, 522, width: width),
            control1: tapsMarkPoint(865, 292, width: width),
            control2: tapsMarkPoint(898, 397, width: width)
        )
        path.addLine(to: tapsMarkPoint(898, 699, width: width))
        path.addQuadCurve(
            to: tapsMarkPoint(832, 765, width: width),
            control: tapsMarkPoint(898, 765, width: width)
        )
        path.addLine(to: tapsMarkPoint(720, 765, width: width))
        path.addCurve(
            to: tapsMarkPoint(506, 575, width: width),
            control1: tapsMarkPoint(589, 765, width: width),
            control2: tapsMarkPoint(506, 703, width: width)
        )
        path.closeSubpath()
        return path
    }
}

struct TapsMark: View {
    let gaze: Gaze
    let width: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var eyeOffset = CGSize.zero
    @State private var blinkAmount: CGFloat = 1

    private var scale: CGFloat {
        width / 815
    }

    private var height: CGFloat {
        width * 536 / 815
    }

    var body: some View {
        ZStack {
            TapsMarkShape(width: width)
                .fill(Palette.primaryFill.color)
            eye(baseX: 362, baseY: 417)
            eye(baseX: 657, baseY: 462)
        }
        .frame(width: width, height: height)
        .clipped()
        .accessibilityHidden(true)
        .task(id: gaze) {
            await runAnimation()
        }
    }

    private func eye(baseX: CGFloat, baseY: CGFloat) -> some View {
        let center = tapsMarkPoint(
            baseX + eyeOffset.width,
            baseY + eyeOffset.height,
            width: width
        )
        let diameter = 102 * scale
        return Ellipse()
            .fill(Palette.background.color)
            .frame(width: diameter, height: diameter * blinkAmount)
            .position(x: center.x, y: center.y)
    }

    @MainActor
    private func runAnimation() async {
        if reduceMotion {
            blinkAmount = 1
            eyeOffset = gaze == .scanning ? CGSize(width: 0, height: 24) : .zero
            return
        }
        switch gaze {
        case .idle:
            await runIdle()
        case .scanning:
            await runScanning()
        case .connected:
            eyeOffset = .zero
            blinkAmount = 1
            await blink()
        }
    }

    @MainActor
    private func runIdle() async {
        let positions: [CGSize] = [
            .zero,
            CGSize(width: 22, height: -8),
            .zero,
            CGSize(width: -20, height: 10),
        ]
        eyeOffset = positions[0]
        blinkAmount = 1
        var step = 0
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(2.6))
            } catch {
                return
            }
            step += 1
            let next = positions[step % positions.count]
            withAnimation(.easeInOut(duration: 0.5)) {
                eyeOffset = next
            }
            if step % 4 == 0 {
                await blink()
            }
        }
    }

    @MainActor
    private func runScanning() async {
        eyeOffset = CGSize(width: -34, height: 8)
        blinkAmount = 1
        var movingRight = true
        while !Task.isCancelled {
            let target = movingRight
                ? CGSize(width: 34, height: 8)
                : CGSize(width: -34, height: 8)
            withAnimation(.easeInOut(duration: 0.7)) {
                eyeOffset = target
            }
            do {
                try await Task.sleep(for: .seconds(0.7))
            } catch {
                return
            }
            movingRight.toggle()
        }
    }

    @MainActor
    private func blink() async {
        withAnimation(.easeInOut(duration: 0.06)) {
            blinkAmount = 0.08
        }
        do {
            try await Task.sleep(for: .seconds(0.12))
        } catch {
            blinkAmount = 1
            return
        }
        guard !Task.isCancelled else {
            blinkAmount = 1
            return
        }
        withAnimation(.easeInOut(duration: 0.06)) {
            blinkAmount = 1
        }
    }
}
