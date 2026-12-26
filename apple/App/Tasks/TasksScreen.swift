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
               let item = session.workItems.first(where: { $0.id == openId }) {
                TaskDetailView(item: item, maxColumnWidth: maxColumnWidth) {
                    app.navigation.openTaskId = nil
                }
            } else if session.workItems.isEmpty {
                EmptyNote(
                    title: "No tasks yet",
                    message: "Taps can't work in the background yet. When it can, its tasks will show here."
                )
            } else {
                taskList
            }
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
        [
            TaskSection(state: .working, title: "Working now"),
            TaskSection(state: .waiting, title: "Waiting"),
            TaskSection(state: .done, title: "Done"),
        ].map { section in
            var copy = section
            copy.items = session.workItems.filter { $0.state == section.state }
            return copy
        }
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
                    .foregroundStyle(Palette.textHint.color)
            }
        }
    }

    @ViewBuilder
    private var indicator: some View {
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
