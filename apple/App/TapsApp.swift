import TapsCore
import SwiftUI

@main
struct TapsApp: App {
    @State private var app = AppModel(
        addressStore: UserDefaultsServerAddressStore(),
        mainChatStore: UserDefaultsMainChatStore(),
        makeService: { address in
            TapsClient(address: address)
        },
        adminTokenStore: KeychainAdminTokenStore()
    )

    var body: some Scene {
        #if os(macOS)
        WindowGroup {
            RootView(app: app)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 960, height: 640)
        .commands {
            AppCommands(app: app)
        }
        Settings {
            MacSettingsScreen(app: app)
        }
        #else
        WindowGroup {
            RootView(app: app)
        }
        .commands {
            AppCommands(app: app)
        }
        #endif
    }
}
