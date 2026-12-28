import Foundation

enum DemoScreen: String, CaseIterable, Equatable, Sendable {
    case chat, tasks, pages, settings
}

struct DemoOptions: Equatable, Sendable {
    static let suiteName = "com.halfprecision.taps.demo"
    static let appearanceKey = "demo.appearance"

    var appearance: AppearanceChoice
    var scenario: DemoScenario
    var screen: DemoScreen = .chat

    static var demoDefaults: UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
    }

    static func storedAppearance(in defaults: UserDefaults = DemoOptions.demoDefaults) -> AppearanceChoice {
        guard let raw = defaults.string(forKey: appearanceKey),
              let choice = AppearanceChoice(rawValue: raw) else {
            return .system
        }
        return choice
    }

    static func saveAppearance(
        _ choice: AppearanceChoice,
        in defaults: UserDefaults = DemoOptions.demoDefaults
    ) {
        defaults.set(choice.rawValue, forKey: appearanceKey)
    }

    static func parse(
        arguments: [String],
        storedAppearance: AppearanceChoice = .system
    ) -> DemoOptions {
        var appearance = storedAppearance
        var scenario = DemoScenario.standard
        var screen = DemoScreen.chat
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "-appearance" || argument == "--appearance" {
                if index + 1 < arguments.count {
                    let value = arguments[index + 1]
                    if let parsed = AppearanceChoice(rawValue: value.lowercased()) {
                        appearance = parsed
                    }
                    index += 2
                    continue
                }
            } else if argument.hasPrefix("-appearance=") || argument.hasPrefix("--appearance=") {
                let value = String(argument.split(separator: "=", maxSplits: 1).last ?? "")
                if let parsed = AppearanceChoice(rawValue: value.lowercased()) {
                    appearance = parsed
                }
            } else if argument == "-scenario" || argument == "--scenario" {
                if index + 1 < arguments.count {
                    let value = arguments[index + 1]
                    if let parsed = DemoScenario(rawValue: value.lowercased()) {
                        scenario = parsed
                    }
                    index += 2
                    continue
                }
            } else if argument.hasPrefix("-scenario=") || argument.hasPrefix("--scenario=") {
                let value = String(argument.split(separator: "=", maxSplits: 1).last ?? "")
                if let parsed = DemoScenario(rawValue: value.lowercased()) {
                    scenario = parsed
                }
            } else if argument == "-screen" || argument == "--screen" {
                if index + 1 < arguments.count {
                    let value = arguments[index + 1]
                    if let parsed = DemoScreen(rawValue: value.lowercased()) {
                        screen = parsed
                    }
                    index += 2
                    continue
                }
            } else if argument.hasPrefix("-screen=") || argument.hasPrefix("--screen=") {
                let value = String(argument.split(separator: "=", maxSplits: 1).last ?? "")
                if let parsed = DemoScreen(rawValue: value.lowercased()) {
                    screen = parsed
                }
            }
            index += 1
        }
        return DemoOptions(appearance: appearance, scenario: scenario, screen: screen)
    }

    static func load(
        arguments: [String],
        defaults: UserDefaults = DemoOptions.demoDefaults
    ) -> DemoOptions {
        parse(
            arguments: arguments,
            storedAppearance: storedAppearance(in: defaults)
        )
    }
}


@MainActor
final class DemoFlickStorage: FlickLookStorage {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = DemoOptions.demoDefaults) {
        self.defaults = defaults
    }

    func string(forKey key: String) -> String? {
        defaults.string(forKey: key)
    }

    func set(_ value: String, forKey key: String) {
        defaults.set(value, forKey: key)
    }
}
