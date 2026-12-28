import Foundation
import Observation
import TapsCore

enum FlickColor: String, CaseIterable, Codable, Equatable, Hashable, Sendable, Identifiable {
    case honey
    case sorbet
    case petal
    case iris
    case lagoon
    case pool
    case fern
    case ink

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .honey:
            return "Honey"
        case .sorbet:
            return "Sorbet"
        case .petal:
            return "Petal"
        case .iris:
            return "Iris"
        case .lagoon:
            return "Lagoon"
        case .pool:
            return "Pool"
        case .fern:
            return "Fern"
        case .ink:
            return "Ink"
        }
    }
}

enum FlickMood: String, CaseIterable, Codable, Equatable, Hashable, Sendable, Identifiable {
    case open
    case curious
    case happy
    case wink
    case rest

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .open:
            return "Open"
        case .curious:
            return "Curious"
        case .happy:
            return "Happy"
        case .wink:
            return "Wink"
        case .rest:
            return "Rest"
        }
    }
}

enum FlickEars: String, CaseIterable, Codable, Equatable, Hashable, Sendable, Identifiable {
    case out
    case flop
    case up

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .out:
            return "Out"
        case .flop:
            return "Flop"
        case .up:
            return "Up"
        }
    }

    var outlineIndex: Int {
        switch self {
        case .out:
            return 0
        case .flop:
            return 1
        case .up:
            return 2
        }
    }
}

enum FlickDetail: String, CaseIterable, Codable, Equatable, Hashable, Sendable, Identifiable {
    case bare
    case dots
    case clips
    case dip

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .bare:
            return "Bare"
        case .dots:
            return "Dots"
        case .clips:
            return "Clips"
        case .dip:
            return "Dip"
        }
    }
}

enum FlickTexture: String, CaseIterable, Codable, Equatable, Hashable, Sendable, Identifiable {
    case matte
    case plush
    case paper

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .matte:
            return "Matte"
        case .plush:
            return "Plush"
        case .paper:
            return "Paper-cut"
        }
    }
}

enum FlickState: String, CaseIterable, Codable, Equatable, Hashable, Sendable, Identifiable {
    case idle
    case listening
    case thinking
    case working
    case done
    case needsInput
    case offline
    case away

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .idle:
            return "Idle"
        case .listening:
            return "Listening"
        case .thinking:
            return "Thinking"
        case .working:
            return "Working"
        case .done:
            return "Done"
        case .needsInput:
            return "Needs you"
        case .offline:
            return "Offline"
        case .away:
            return "Away"
        }
    }
}

enum FlickExpression: Equatable, Hashable, Sendable {
    case personal(mood: FlickMood, ears: FlickEars)
    case live(FlickState)

    var mood: FlickMood? {
        if case .personal(let mood, _) = self {
            return mood
        }
        return nil
    }

    var state: FlickState? {
        if case .live(let state) = self {
            return state
        }
        return nil
    }
}

struct FlickLook: Codable, Equatable, Hashable, Sendable {
    var color: FlickColor
    var mood: FlickMood
    var ears: FlickEars
    var detail: FlickDetail
    var texture: FlickTexture

    static let defaults = FlickLook()

    init(
        color: FlickColor = .ink,
        mood: FlickMood = .open,
        ears: FlickEars = .out,
        detail: FlickDetail = .bare,
        texture: FlickTexture = .matte
    ) {
        self.color = color
        self.mood = mood
        self.ears = ears
        self.detail = detail
        self.texture = texture
    }

    private enum CodingKeys: String, CodingKey {
        case color
        case mood
        case ears
        case detail
        case texture
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let colorRaw = try container.decodeIfPresent(String.self, forKey: .color)
        let moodRaw = try container.decodeIfPresent(String.self, forKey: .mood)
        let earsRaw = try container.decodeIfPresent(String.self, forKey: .ears)
        let detailRaw = try container.decodeIfPresent(String.self, forKey: .detail)
        let textureRaw = try container.decodeIfPresent(String.self, forKey: .texture)
        self.color = colorRaw.flatMap(FlickColor.init(rawValue:)) ?? Self.defaults.color
        self.mood = moodRaw.flatMap(FlickMood.init(rawValue:)) ?? Self.defaults.mood
        self.ears = earsRaw.flatMap(FlickEars.init(rawValue:)) ?? Self.defaults.ears
        self.detail = detailRaw.flatMap(FlickDetail.init(rawValue:)) ?? Self.defaults.detail
        self.texture = textureRaw.flatMap(FlickTexture.init(rawValue:)) ?? Self.defaults.texture
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(color.rawValue, forKey: .color)
        try container.encode(mood.rawValue, forKey: .mood)
        try container.encode(ears.rawValue, forKey: .ears)
        try container.encode(detail.rawValue, forKey: .detail)
        try container.encode(texture.rawValue, forKey: .texture)
    }

    func expression(for state: FlickState) -> FlickExpression {
        if state == .idle {
            return .personal(mood: mood, ears: ears)
        }
        return .live(state)
    }

    func renderPlan(
        width: CGFloat,
        monochrome: Bool = false,
        tinted: Bool = false
    ) -> FlickRenderPlan {
        let forcePaper = width <= 32 || monochrome || tinted
        let resolvedTexture: FlickTexture = forcePaper ? .paper : texture
        let resolvedDetail: FlickDetail = forcePaper ? .bare : detail
        return FlickRenderPlan(
            texture: resolvedTexture,
            detail: resolvedDetail,
            showsAccessory: resolvedDetail != .bare,
            isMonochrome: monochrome || tinted
        )
    }

    static let combinationCount: Int = FlickColor.allCases.count
        * FlickMood.allCases.count
        * FlickEars.allCases.count
        * FlickDetail.allCases.count
}

struct FlickPreview: Equatable, Sendable {
    private(set) var state: FlickState?

    static let buttonStates: [FlickState] = [
        .listening,
        .thinking,
        .working,
        .done,
        .needsInput,
        .offline,
        .away,
        .idle,
    ]

    var displayedState: FlickState {
        state ?? .idle
    }

    var isOverriding: Bool {
        state != nil
    }

    var note: String? {
        guard let state else {
            return nil
        }
        return "Previewing \(state.title). This overrides your chosen mood until you pick another state."
    }

    mutating func select(_ newState: FlickState) {
        state = newState == .idle ? nil : newState
    }

    mutating func clear() {
        state = nil
    }
}

struct FlickRenderPlan: Equatable, Sendable {
    let texture: FlickTexture
    let detail: FlickDetail
    let showsAccessory: Bool
    let isMonochrome: Bool
}

@MainActor
protocol FlickLookStorage: AnyObject {
    func string(forKey key: String) -> String?
    func set(_ value: String, forKey key: String)
}

@MainActor
@Observable
final class FlickStore {
    static let colorKey = "flick.color"
    static let moodKey = "flick.mood"
    static let earsKey = "flick.ears"
    static let detailKey = "flick.detail"
    static let textureKey = "flick.texture"

    private(set) var look: FlickLook

    @ObservationIgnored private let storage: (any FlickLookStorage)?

    init(storage: (any FlickLookStorage)? = nil) {
        self.storage = storage
        self.look = Self.load(from: storage)
    }

    func update(_ newLook: FlickLook) {
        guard newLook != look else {
            return
        }
        look = newLook
        save()
    }

    func setColor(_ value: FlickColor) {
        var next = look
        next.color = value
        update(next)
    }

    func setMood(_ value: FlickMood) {
        var next = look
        next.mood = value
        update(next)
    }

    func setEars(_ value: FlickEars) {
        var next = look
        next.ears = value
        update(next)
    }

    func setDetail(_ value: FlickDetail) {
        var next = look
        next.detail = value
        update(next)
    }

    func setTexture(_ value: FlickTexture) {
        var next = look
        next.texture = value
        update(next)
    }

    func restoreDefaults() {
        look = .defaults
        save()
    }

    private static func load(from storage: (any FlickLookStorage)?) -> FlickLook {
        guard let storage else {
            return .defaults
        }
        var result = FlickLook.defaults
        if let raw = storage.string(forKey: colorKey),
           let value = FlickColor(rawValue: raw) {
            result.color = value
        }
        if let raw = storage.string(forKey: moodKey),
           let value = FlickMood(rawValue: raw) {
            result.mood = value
        }
        if let raw = storage.string(forKey: earsKey),
           let value = FlickEars(rawValue: raw) {
            result.ears = value
        }
        if let raw = storage.string(forKey: detailKey),
           let value = FlickDetail(rawValue: raw) {
            result.detail = value
        }
        if let raw = storage.string(forKey: textureKey),
           let value = FlickTexture(rawValue: raw) {
            result.texture = value
        }
        return result
    }

    private func save() {
        guard let storage else {
            return
        }
        storage.set(look.color.rawValue, forKey: Self.colorKey)
        storage.set(look.mood.rawValue, forKey: Self.moodKey)
        storage.set(look.ears.rawValue, forKey: Self.earsKey)
        storage.set(look.detail.rawValue, forKey: Self.detailKey)
        storage.set(look.texture.rawValue, forKey: Self.textureKey)
    }
}


extension FlickState {
    static func forOutcome(_ outcome: DecisionOutcome) -> FlickState {
        switch outcome {
        case .succeeded:
            return .done
        case .approvedReady, .approvedRunning:
            return .working
        case .failed, .unknown:
            return .offline
        case .denied, .choice, .expired, .canceled, .skipped:
            return .idle
        }
    }

    static func forApproval(_ approval: Approval) -> FlickState {
        guard let outcome = DecisionPresentation.outcome(for: approval) else {
            return .needsInput
        }
        if approval.status == .approved && approval.execution == .succeeded {
            return .done
        }
        return forOutcome(outcome)
    }
}
