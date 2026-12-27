import TapsCore
import SwiftUI

struct ChatComposer: View {
    let session: SessionModel
    let model: ChatModel
    let onAddPicture: (() -> Void)?
    var onPlusFrame: ((CGRect) -> Void)? = nil
    var isAttachOpen: Bool = false
    var isPasteEnabled: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let approvals = model.chat.map { session.approvals.pending(chatId: $0.id) } ?? []
        VStack(spacing: 8) {
            if !approvals.isEmpty {
                ApprovalBar(approvals: approvals, session: session)
                    .transition(.opacity)
            }
            MessageField(
                model: model,
                onAddPicture: onAddPicture,
                onPlusFrame: onPlusFrame,
                isAttachOpen: isAttachOpen,
                isPasteEnabled: isPasteEnabled
            )
        }
        .animation(Motion.sheet.animation(reduceMotion: reduceMotion), value: approvals.map(\.id))
        .padding(.horizontal, Metrics.controlMargin)
    }
}

struct ContextSlot: View {
    let app: AppModel
    let session: SessionModel
    let model: ChatModel?
    @Binding var connectorSearch: String
    let onAddPicture: () -> Void
    let onPlusFrame: (CGRect) -> Void
    let isAttachOpen: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch app.navigation.section {
            case .chat:
                if let model {
                    ChatComposer(
                        session: session,
                        model: model,
                        onAddPicture: onAddPicture,
                        onPlusFrame: onPlusFrame,
                        isAttachOpen: isAttachOpen
                    )
                }
            case .tasks:
                let items = approvalBarItems(
                    session: session,
                    openTaskId: app.navigation.openTaskId
                )
                if !items.isEmpty {
                    ApprovalBar(approvals: items, session: session)
                        .padding(.horizontal, Metrics.controlMargin)
                        .transition(.opacity)
                }
            case .pages:
                EmptyView()
            case .connectors:
                ConnectorSearchField(text: $connectorSearch)
                    .padding(.horizontal, Metrics.controlMargin)
            }
        }
        .opacity(app.navigation.visibleTabLabel != nil ? 0 : 1)
        .animation(Motion.sheet.animation(reduceMotion: reduceMotion), value: app.navigation.section)
        .animation(Motion.sheet.animation(reduceMotion: reduceMotion), value: app.navigation.visibleTabLabel)
    }
}
