import SwiftUI

@main
struct TapsDemoApp: App {
    @State private var runtime: DemoRuntime
    @State private var chrome = WorkspaceChrome()

    init() {
        let options = DemoOptions.load(
            arguments: CommandLine.arguments,
            defaults: DemoOptions.demoDefaults
        )
        let runtime = DemoRuntime(options: options)
        switch options.screen {
        case .chat:
            break
        case .tasks:
            runtime.router.selectTab(.tasks)
        case .pages:
            runtime.router.selectTab(.pages)
        case .settings:
            runtime.router.presentSheet(.settings)
        }
        _runtime = State(initialValue: runtime)
    }

    private var preferredScheme: ColorScheme? {
        switch runtime.appearance.preferredScheme {
        case .dark:
            return .dark
        case .light:
            return .light
        case nil:
            return nil
        }
    }

    var body: some Scene {
        WindowGroup {
            DemoRoot(runtime: runtime, chrome: chrome)
                .preferredColorScheme(preferredScheme)
        }
        .defaultSize(width: 1100, height: 760)
        .commands {
            WorkspaceCommands(
                workspace: runtime.workspace,
                chrome: chrome
            )
        }
        #if os(macOS)
        Settings {
            DemoRoot(
                runtime: runtime,
                chrome: chrome,
                isSettingsWindow: true
            )
            .preferredColorScheme(preferredScheme)
        }
        #endif
    }
}
