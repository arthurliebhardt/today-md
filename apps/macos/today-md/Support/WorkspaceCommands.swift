import SwiftUI

struct WorkspaceCommandActions {
    let canCreateTask: Bool
    let canMarkTasksDone: Bool
    let findTasks: () -> Void
    let createTask: () -> Void
    let markTasksDone: () -> Void
}

private struct WorkspaceCommandActionsKey: FocusedValueKey {
    typealias Value = WorkspaceCommandActions
}

extension FocusedValues {
    var workspaceCommandActions: WorkspaceCommandActions? {
        get { self[WorkspaceCommandActionsKey.self] }
        set { self[WorkspaceCommandActionsKey.self] = newValue }
    }
}

struct WorkspaceCommands: Commands {
    @FocusedValue(\.workspaceCommandActions) private var actions

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Task") {
                actions?.createTask()
            }
            .keyboardShortcut("n")
            .disabled(actions?.canCreateTask != true)
        }

        CommandGroup(after: .textEditing) {
            Button("Find Tasks") {
                actions?.findTasks()
            }
            .keyboardShortcut("f")
            .disabled(actions == nil)
        }

        CommandMenu("Task") {
            Button("Search Tasks and Notes") {
                actions?.findTasks()
            }
            .keyboardShortcut("k")
            .disabled(actions == nil)

            Button("Mark Selected Tasks Done") {
                actions?.markTasksDone()
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(actions?.canMarkTasksDone != true)
        }
    }
}
