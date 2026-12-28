import SwiftUI

enum IconSymbol: String, CaseIterable, Sendable {
    case chat = "bubble.left"
    case tasks = "checklist"
    case pages = "doc.text"
    case connectors = "powerplug"
    case memory = "bookmark"
    case settings = "gearshape"
    case routines = "calendar"
    case search = "magnifyingglass"
    case newChat = "square.and.pencil"
    case create = "plus"
    case more = "ellipsis"
    case back = "chevron.backward"
    case forward = "chevron.forward"
    case close = "xmark"
    case send = "arrow.up"
    case stop = "stop.fill"
    case newest = "arrow.down"
    case camera = "camera"
    case photos = "photo"
    case file = "paperclip"
    case needsYou = "hand.raised"
    case queued = "clock"
    case done = "checkmark"
    case failed = "exclamationmark.triangle"
    case stopped = "minus.circle"
    case unknown = "questionmark.circle"
    case menu = "line.3.horizontal"
    case selected = "checkmark.circle.fill"

    var tabFilled: String {
        switch self {
        case .chat:
            return "bubble.left.fill"
        case .pages:
            return "doc.text.fill"
        default:
            return rawValue
        }
    }

    static func status(_ sign: ActivitySign) -> IconSymbol {
        switch sign {
        case .hand:
            return .needsYou
        case .clock:
            return .queued
        case .ring:
            return .queued
        case .check:
            return .done
        case .triangle:
            return .failed
        case .minusCircle:
            return .stopped
        case .questionMark:
            return .unknown
        }
    }
}

struct Icon: View {
    let symbol: IconSymbol
    var size: CGFloat = GeometryTokens.iconSize
    var weight: Font.Weight = .regular
    var scalesWithText = true
    var filled = false

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    private var resolvedSize: CGFloat {
        guard scalesWithText else {
            return size
        }
        return size * min(1.5, max(1, scale))
    }

    private var name: String {
        filled ? symbol.tabFilled : symbol.rawValue
    }

    private var slot: CGFloat {
        max(24, resolvedSize + 4)
    }

    var body: some View {
        Image(systemName: name)
            .font(.system(size: resolvedSize, weight: weight))
            .frame(width: slot, height: slot)
            .accessibilityHidden(true)
    }
}
