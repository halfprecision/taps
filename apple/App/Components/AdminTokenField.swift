import SwiftUI
import TapsCore

struct AdminTokenField: View {
    let manager: ProvidersModel
    let isEnabled: Bool

    init(manager: ProvidersModel, isEnabled: Bool = true) {
        self.manager = manager
        self.isEnabled = isEnabled
    }

    private var tokenBinding: Binding<String> {
        Binding(
            get: { manager.tokenText },
            set: { manager.tokenText = $0 }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SecureField(
                "Admin token",
                text: tokenBinding,
                prompt: Text("Admin token")
                    .foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.body.font)
            .foregroundStyle(Palette.textPrimary.color)
            .tint(Palette.action.color)
            .textFieldStyle(.plain)
            .plainFieldInput()
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(
                Palette.surface.color,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .disabled(!isEnabled)
            Text("This server asks for an admin token before providers can be changed. It is kept in the keychain on this device.")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
        }
    }
}
