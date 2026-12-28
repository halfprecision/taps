import TapsCore
import SwiftUI

struct AppCommands: Commands {
    let app: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New chat") {
                app.newChat()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(!app.isReady)
        }
        CommandMenu("Go") {
            Button("Chat") {
                app.navigation.select(.chat)
            }
            .keyboardShortcut("1", modifiers: .command)
            .disabled(!app.isReady)
            Button("Tasks") {
                app.navigation.select(.tasks)
            }
            .keyboardShortcut("2", modifiers: .command)
            .disabled(!app.isReady)
            Button("Pages") {
                app.navigation.select(.pages)
            }
            .keyboardShortcut("3", modifiers: .command)
            .disabled(!app.isReady)
            Button("Connectors") {
                app.navigation.select(.connectors)
            }
            .keyboardShortcut("4", modifiers: .command)
            .disabled(!app.isReady)
            Button("Memory") {
                app.navigation.openMemory()
            }
            .keyboardShortcut("5", modifiers: .command)
            .disabled(!app.isReady)
            Divider()
            Button("Search") {
                app.navigation.openSearch()
            }
            .keyboardShortcut("k", modifiers: .command)
            .disabled(!app.isReady)
            Divider()
            Button("Stop answer") {
                app.stopOpenAnswer()
            }
            .keyboardShortcut(".", modifiers: .command)
            .disabled(!app.canStopOpenAnswer)
        }
    }
}
