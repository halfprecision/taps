import TapsCore
import SwiftUI

struct FilterPills<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options, id: \.self) { option in
                    let selected = option == selection
                    Button {
                        selection = option
                    } label: {
                        Text(title(option))
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(
                                (selected ? Palette.tabLabelText : Palette.textSecondary).color
                            )
                            .padding(.horizontal, 14)
                            .frame(minHeight: 36)
                            .background(
                                (selected ? Palette.tabLabelFill : Palette.surface).color,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 2)
        }
        .animation(Motion.sheet.animation(reduceMotion: reduceMotion), value: selection)
    }
}
