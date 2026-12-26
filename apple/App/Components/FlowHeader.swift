import SwiftUI
import TapsCore

struct FlowHeader<Content: View>: View {
    let systemName: String
    let buttonLabel: String
    let onBack: () -> Void
    private let content: Content

    init(
        systemName: String = "chevron.left",
        buttonLabel: String = "Back",
        onBack: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.systemName = systemName
        self.buttonLabel = buttonLabel
        self.onBack = onBack
        self.content = content()
    }

    var body: some View {
        ZStack {
            HStack {
                RoundButton(
                    systemName: systemName,
                    label: buttonLabel,
                    action: onBack
                )
                Spacer(minLength: 0)
                Color.clear
                    .frame(width: Metrics.roundButton, height: Metrics.roundButton)
            }
            content
        }
        .frame(minHeight: Metrics.roundButton)
    }
}
