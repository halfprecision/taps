import SwiftUI
import TapsCore

struct RoutineSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        RoutineSwitchBody(configuration: configuration)
    }
}

private struct RoutineSwitchBody: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var toggleBinding: Binding<Bool> {
        Binding(
            get: { configuration.isOn },
            set: { newValue in
                configuration.isOn = newValue
            }
        )
    }

    var body: some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(
                        configuration.isOn
                            ? Palette.primaryFill.color
                            : Palette.selection.color
                    )
                    .frame(width: 52, height: 32)
                Circle()
                    .fill(
                        configuration.isOn
                            ? Palette.primaryText.color
                            : Palette.textSecondary.color
                    )
                    .frame(width: 26, height: 26)
                    .padding(3)
            }
            .frame(width: 52, height: 32)
            .contentShape(Rectangle())
            .animation(
                Motion.pillLeadingEdge.animation(reduceMotion: reduceMotion),
                value: configuration.isOn
            )
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: toggleBinding) {
                configuration.label
            }
            .toggleStyle(.switch)
        }
    }
}
