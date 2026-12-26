import SwiftUI
import TapsCore

struct ProviderMark: View {
    let preset: String?
    let kind: String?
    let size: CGFloat

    private static let assetIDs: Set<String> = [
        "anthropic",
        "claude",
        "codex",
        "deepseek",
        "gemini",
        "mistral",
        "ollama",
        "openai",
        "openrouter",
        "xai",
    ]

    init(preset: String?, kind: String?, size: CGFloat = 36) {
        self.preset = preset
        self.kind = kind
        self.size = size
    }

    private var assetName: String? {
        if let preset, Self.assetIDs.contains(preset) {
            return preset
        }
        guard let kind else {
            return nil
        }
        switch kind {
        case "claude-cli":
            return "claude"
        case "codex-cli":
            return "codex"
        case "vibe-cli":
            return "mistral"
        default:
            return nil
        }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(Palette.selection.color)
            if let assetName {
                Image("Providers/\(assetName)")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(Palette.textPrimary.color)
                    .frame(width: size * 0.56, height: size * 0.56)
            } else {
                Image(systemName: "server.rack")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(Palette.textPrimary.color)
                    .frame(width: size * 0.56, height: size * 0.56)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
