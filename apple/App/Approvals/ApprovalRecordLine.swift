import SwiftUI
import TapsCore

struct ApprovalRecordLine: View {
    let title: String
    let state: MessageBlock.ApprovalState
    let answeredAt: Date?
    let outcome: String?
    let choice: String?

    var body: some View {
        if state == .pending {
            EmptyView()
        } else {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: symbolName)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(Palette.textSecondary.color)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(TypeToken.secondary.font.weight(.semibold))
                        .foregroundStyle(Palette.textPrimary.color)
                    Text(detailText)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    private var symbolName: String {
        if outcome == "expired" {
            return "clock"
        }
        return state == .approved ? "checkmark.circle" : "xmark.circle"
    }

    private var detailText: String {
        if outcome == "expired" {
            return "No answer, so nothing was done"
        }
        let time = answeredAt.map { $0.formatted(date: .omitted, time: .shortened) }
        switch state {
        case .approved:
            if let choice, !choice.isEmpty {
                if let time {
                    return "You chose \(choice) at \(time)"
                }
                return "You chose \(choice)"
            }
            if let time {
                return "You approved this at \(time)"
            }
            return "You approved this"
        case .denied:
            if let time {
                return "You said no at \(time)"
            }
            return "You said no"
        case .pending:
            return ""
        }
    }
}
