import TapsCore
import SwiftUI

struct ChatComposer: View {
    let session: SessionModel
    let model: ChatModel
    let onAddPicture: (() -> Void)?
    var onPlusFrame: ((CGRect) -> Void)? = nil

    var body: some View {
        VStack(spacing: 8) {
            if let decision = session.pendingDecision {
                DecisionCard(decision: decision)
            }
            MessageField(
                model: model,
                onAddPicture: onAddPicture,
                onPlusFrame: onPlusFrame
            )
        }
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
                        onPlusFrame: onPlusFrame
                    )
                }
            case .tasks:
                if let decision = session.pendingDecision {
                    DecisionCard(decision: decision)
                        .padding(.horizontal, Metrics.controlMargin)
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
