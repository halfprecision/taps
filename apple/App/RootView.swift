import SwiftUI

/// Placeholder shell: a sidebar and a detail pane that later hold bots and chats.
struct RootView: View {
    @State private var selection: String? = "General"

    private let bots = ["General"]

    var body: some View {
        NavigationSplitView {
            List(bots, id: \.self, selection: $selection) { bot in
                Label(bot, systemImage: "bubble.left.and.bubble.right")
            }
            .navigationTitle("Taps")
        } detail: {
            ContentUnavailableView(
                "Not connected",
                systemImage: "network.slash",
                description: Text("Connect to a Taps server to start chatting.")
            )
        }
    }
}

#Preview {
    RootView()
}
