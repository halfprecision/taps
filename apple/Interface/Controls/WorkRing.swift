import SwiftUI

struct WorkRing: View {
    var tint: StyleChannels? = nil

    @Environment(\.style) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var ringColor: Color {
        (tint ?? style.quiet).color
    }

    var body: some View {
        TimelineView(
            .animation(
                minimumInterval: nil,
                paused: reduceMotion
            )
        ) { context in
            let seconds = context.date.timeIntervalSinceReferenceDate
            let phase = seconds.truncatingRemainder(dividingBy: 1.6) / 1.6
            Circle()
                .trim(from: 0, to: 0.75)
                .stroke(
                    ringColor,
                    style: StrokeStyle(
                        lineWidth: GeometryTokens.workRingStroke,
                        lineCap: .round
                    )
                )
                .rotationEffect(.degrees(reduceMotion ? 0 : phase * 360))
                .frame(
                    width: GeometryTokens.workRing,
                    height: GeometryTokens.workRing
                )
                .frame(
                    width: GeometryTokens.workRingSlot,
                    height: GeometryTokens.workRingSlot
                )
        }
        .accessibilityLabel("Loading")
    }
}

struct DelayedWorkRing: View {
    var delay: TimeInterval = 0.4
    @State private var isVisible = false

    var body: some View {
        Group {
            if isVisible {
                WorkRing()
            } else {
                Color.clear
                    .frame(
                        width: GeometryTokens.workRingSlot,
                        height: GeometryTokens.workRingSlot
                    )
            }
        }
        .task {
            let nanoseconds = UInt64(max(0, delay) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            if !Task.isCancelled {
                await MainActor.run {
                    isVisible = true
                }
            }
        }
        .onDisappear {
            isVisible = false
        }
    }
}
