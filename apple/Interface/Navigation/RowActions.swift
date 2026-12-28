import SwiftUI

struct RowAction: Identifiable {
    let title: String
    var isDestructive = true
    let action: () -> Void

    var id: String {
        "\(isDestructive ? "destructive" : "normal")-\(title)"
    }
}

struct RowActionButton: View {
    let action: RowAction

    var body: some View {
        Button(role: action.isDestructive ? .destructive : nil) {
            action.action()
        } label: {
            Text(action.title)
        }
    }
}

extension View {
    func trailingRowActions(_ actions: [RowAction]) -> some View {
        swipeActions(edge: .trailing, allowsFullSwipe: false) {
            ForEach(actions) { action in
                RowActionButton(action: action)
            }
        }
    }

    func rowContextActions(_ actions: [RowAction]) -> some View {
        contextMenu {
            ForEach(actions) { action in
                RowActionButton(action: action)
            }
        }
    }
}

struct RowSeparator: View {
    var leading: CGFloat = GeometryTokens.rowFlatTextStart

    @Environment(\.style) private var style

    var body: some View {
        Rectangle()
            .fill(style.line.color)
            .frame(height: style.hairlineWidth)
            .padding(.leading, leading)
            .accessibilityHidden(true)
    }
}
