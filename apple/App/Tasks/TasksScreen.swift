import TapsCore
import SwiftUI

struct TasksScreen: View {
    let app: AppModel
    let session: SessionModel
    let maxColumnWidth: CGFloat
    let twoColumns: Bool

    var body: some View {
        Group {
            if let openId = app.navigation.openTaskId,
               let item = session.tasks.workItem(id: openId) {
                TaskDetailView(
                    item: item,
                    approval: session.approvals.pending(taskId: openId).first,
                    maxColumnWidth: maxColumnWidth
                ) {
                    app.navigation.openTaskId = nil
                }
                .task(id: openId) {
                    await session.tasks.watchDetail(id: openId)
                    if !Task.isCancelled,
                       session.tasks.workItem(id: openId) == nil,
                       app.navigation.openTaskId == openId {
                        app.navigation.openTaskId = nil
                    }
                }
            } else if session.tasks.workItems.isEmpty {
                if let problem = session.tasks.problem {
                    EmptyNote(title: problem.title, message: problem.advice)
                } else if !session.tasks.hasLoaded {
                    Color.clear
                } else {
                    EmptyNote(
                        title: "No tasks yet",
                        message: "When Taps works in the background, its tasks will show here."
                    )
                }
            } else {
                taskList
            }
        }
        .task(id: ObjectIdentifier(session.tasks)) {
            await session.tasks.watch()
        }
    }

    private var taskList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ForEach(sections, id: \.state) { section in
                    if !section.items.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(section.title)
                                .font(TypeToken.sectionTitle.font)
                                .foregroundStyle(Palette.textPrimary.color)
                                .accessibilityAddTraits(.isHeader)
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                                ForEach(section.items) { item in
                                    Button {
                                        app.navigation.openTaskId = item.id
                                    } label: {
                                        TaskRow(item: item)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: maxColumnWidth, alignment: .leading)
            .padding(.horizontal, Metrics.textMargin)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .dismissesKeyboard()
    }

    private var columns: [GridItem] {
        if twoColumns {
            return [
                GridItem(.flexible(), spacing: 12),
                GridItem(.flexible(), spacing: 12),
            ]
        }
        return [GridItem(.flexible())]
    }

    private var sections: [TaskSection] {
        let items = session.tasks.workItems
        return [
            TaskSection(
                state: .working,
                title: "Working now",
                items: items.filter { $0.state == .working || $0.needsAnswer }
            ),
            TaskSection(
                state: .waiting,
                title: "Waiting",
                items: items.filter { $0.state == .waiting && !$0.needsAnswer }
            ),
            TaskSection(
                state: .done,
                title: "Done",
                items: items.filter { $0.state == .done }
            ),
        ]
    }
}

private struct TaskSection {
    let state: WorkItem.State
    let title: String
    var items: [WorkItem] = []
}

private struct TaskRow: View {
    let item: WorkItem
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    indicator
                        .frame(width: 20, height: 20)
                    texts
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    indicator
                        .frame(width: 20, height: 20)
                    texts
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.textHint.color)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Palette.surface.color,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .contentShape(Rectangle())
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.title)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
            if !item.detail.isEmpty {
                Text(item.detail)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
            if !item.note.isEmpty {
                Text(item.note)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(item.needsAnswer ? Palette.attention.color : Palette.textHint.color)
            }
        }
    }

    @ViewBuilder
    private var indicator: some View {
        if item.needsAnswer {
            Image(systemName: "hand.raised")
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(Palette.attention.color)
        } else {
            switch item.state {
            case .working:
                ProgressView()
                    .controlSize(.small)
                    .tint(Palette.textSecondary.color)
            case .waiting:
                Image(systemName: "circle.dotted")
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(Palette.textSecondary.color)
            case .done:
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary.color)
            }
        }
    }
}
