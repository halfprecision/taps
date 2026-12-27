import SwiftUI
import TapsCore

struct TapsToggleStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
                configuration.isOn.toggle()
            }
        } label: {
            HStack(spacing: 12) {
                configuration.label
                    .foregroundStyle(Palette.textPrimary.color)
                Spacer(minLength: 8)
                switchView(isOn: configuration.isOn)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) {
                configuration.label
            }
            // Without this the toggle would take this same style again, without end.
            .toggleStyle(.switch)
        }
    }

    private func switchView(isOn: Bool) -> some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill((isOn ? Palette.primaryFill : Palette.selection).color)
            Circle()
                .fill((isOn ? Palette.background : Palette.textSecondary).color)
                .frame(width: 26, height: 26)
                .padding(3)
        }
        .frame(width: 52, height: 32)
        .animation(Motion.sheet.animation(reduceMotion: reduceMotion), value: isOn)
    }
}
