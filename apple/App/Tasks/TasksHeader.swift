import SwiftUI
import TapsCore

enum TasksHeaderTrailingKind: Equatable {
    case none
    case newItem
    case more
}

struct TasksHeaderState: Equatable {
    let title: String
    let showsBack: Bool
    let trailing: TasksHeaderTrailingKind
}

@MainActor
func tasksHeaderState(
    navigation: NavigationModel,
    session: SessionModel?
) -> TasksHeaderState {
    guard navigation.section == .tasks else {
        return TasksHeaderState(
            title: navigation.section.title,
            showsBack: false,
            trailing: .none
        )
    }
    if let openTaskId = navigation.openTaskId {
        let isFinished = session?.tasks.task(id: openTaskId)?.status.isFinished ?? false
        return TasksHeaderState(
            title: "Task",
            showsBack: true,
            trailing: isFinished ? .more : .none
        )
    }
    if navigation.openRoutineId != nil {
        return TasksHeaderState(title: "Routine", showsBack: true, trailing: .more)
    }
    if navigation.showingAllRoutines {
        return TasksHeaderState(title: "Routines", showsBack: true, trailing: .newItem)
    }
    return TasksHeaderState(title: "Tasks", showsBack: false, trailing: .newItem)
}

@MainActor
func tasksBackAction(app: AppModel) -> (() -> Void)? {
    let navigation = app.navigation
    guard navigation.section == .tasks else {
        return nil
    }
    if navigation.openTaskId != nil {
        return {
            navigation.openTaskId = nil
            if let routineId = navigation.taskReturnRoutineId {
                navigation.openRoutineId = routineId
                navigation.taskReturnRoutineId = nil
            }
        }
    }
    if navigation.openRoutineId != nil {
        return {
            navigation.openRoutineId = nil
        }
    }
    if navigation.showingAllRoutines {
        return {
            navigation.showingAllRoutines = false
        }
    }
    return nil
}

struct TasksHeaderTrailing: View {
    let app: AppModel
    let session: SessionModel
    let kind: TasksHeaderTrailingKind

    var body: some View {
        switch kind {
        case .none:
            Color.clear
                .frame(width: Metrics.roundButton, height: Metrics.roundButton)
        case .newItem:
            RoundButton(
                systemName: "plus",
                label: "New task or routine",
                size: Metrics.roundButton,
                hitSize: Metrics.roundButton,
                fill: Palette.surface.color,
                action: {
                    app.navigation.taskSheetMode = .new
                }
            )
        case .more:
            moreMenu
        }
    }

    @ViewBuilder
    private var moreMenu: some View {
        if let taskId = app.navigation.openTaskId {
            if let task = session.tasks.task(id: taskId), task.status.isFinished {
                Menu {
                    Button(role: .destructive) {
                        Task {
                            if await session.tasks.delete(id: taskId) {
                                closeTask()
                            }
                        }
                    } label: {
                        Label("Delete task", systemImage: "trash")
                    }
                } label: {
                    moreLabel
                }
                .menuIndicator(.hidden)
                .fixedSize()
            } else {
                Color.clear
                    .frame(width: Metrics.roundButton, height: Metrics.roundButton)
            }
        } else if let routineId = app.navigation.openRoutineId {
            Menu {
                Button {
                    app.navigation.taskSheetMode = .editRoutine(id: routineId)
                } label: {
                    Label("Edit routine", systemImage: "pencil")
                }
                Button {
                    Task {
                        if await session.routines.runNow(id: routineId) != nil {
                            await session.routines.loadDetail(id: routineId)
                        }
                    }
                } label: {
                    Label("Run now", systemImage: "play")
                }
            } label: {
                moreLabel
            }
            .menuIndicator(.hidden)
            .fixedSize()
        } else {
            Color.clear
                .frame(width: Metrics.roundButton, height: Metrics.roundButton)
        }
    }

    private var moreLabel: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Palette.textPrimary.color)
            .frame(width: Metrics.roundButton, height: Metrics.roundButton)
            .background(Palette.surface.color, in: Circle())
            .frame(width: Metrics.roundButton, height: Metrics.roundButton)
            .contentShape(Rectangle())
            .accessibilityLabel("More")
    }

    private func closeTask() {
        let navigation = app.navigation
        navigation.openTaskId = nil
        if let routineId = navigation.taskReturnRoutineId {
            navigation.openRoutineId = routineId
            navigation.taskReturnRoutineId = nil
        }
    }
}
