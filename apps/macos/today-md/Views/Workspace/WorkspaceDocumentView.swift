import AppKit
import SwiftUI

struct WorkspaceDocumentView: View {
    @Environment(TodayMdStore.self) private var store
    let task: TaskItem
    @Bindable var session: WorkspaceSession
    let onToggle: (TaskItem) -> Void
    let onDelete: (TaskItem) -> Void
    let onMove: (WorkspaceGroup) -> Void
    let onOpen: (TaskItem) -> Void
    let onFollowUp: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            metadata
                .padding(.horizontal, 22)
                .frame(minHeight: 54)
            Divider().padding(.horizontal, 24)
            MarkdownEditorView(
                task: task,
                workspace: WorkspaceEditorActions(
                    session: session, onToggle: onToggle, onOpen: onOpen, onFollowUp: onFollowUp
                ))
        }
    }

    private var metadata: some View {
        HStack(spacing: 10) {
            if let list = task.list {
                Circle().fill(list.listColor.symbolColor).frame(width: 9, height: 9)
            }
            Menu {
                Button("No Project") { store.assignTask(id: task.id, toListID: nil) }
                Divider()
                ForEach(store.lists.sorted { $0.sortOrder < $1.sortOrder }) { list in
                    Button {
                        store.assignTask(id: task.id, toListID: list.id)
                    } label: {
                        Label(list.name, systemImage: task.list?.id == list.id ? "checkmark" : list.icon)
                    }
                }
            } label: {
                Text(task.list?.name ?? "Project").lineLimit(1)
            }
            .help("Change project")
            Divider().frame(height: 17)
            Menu {
                ForEach(WorkspaceGroup.allCases) { group in
                    Button {
                        onMove(group)
                    } label: {
                        Label(group.title, systemImage: task.workspaceGroup == group ? "checkmark" : group.icon)
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: task.workspaceGroup.icon).foregroundStyle(task.block.tint)
                    Text(task.block == .today ? "Today" : task.workspaceGroup.title)
                }
            }
            .fixedSize()
            .help("Move task · \(task.workspaceGroup.title)")
            Divider().frame(height: 17)
            Menu {
                Button("No Estimate") { store.setEstimate(id: task.id, minutes: nil) }
                Divider()
                ForEach([10, 15, 20, 30, 45, 60, 90, 120, 180], id: \.self) { minutes in
                    Button {
                        store.setEstimate(id: task.id, minutes: minutes)
                    } label: {
                        let label = WorkspaceCapture.duration(minutes)
                        if task.plan.estimateMinutes == minutes {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
            } label: {
                Label(task.plan.estimateMinutes.map(WorkspaceCapture.duration) ?? "Estimate", systemImage: "clock")
            }
            .fixedSize()
            .menuIndicator(.hidden)
            .help("Set a time estimate")
            Spacer(minLength: 0)
            Button {
                session.writing.toggle()
            } label: {
                Image(
                    systemName: session.writing
                        ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
                )
                .frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless)
            .help(session.writing ? "Show task list" : "Focus on writing")
            .accessibilityLabel(session.writing ? "Show task list" : "Focus on writing")
            Menu {
                Button("Add Update") { session.focus = .update(task.id) }
                Button(task.isDone ? "Reopen" : "Mark Done") { onToggle(task) }
                Divider()
                Button("Delete Task", role: .destructive) { onDelete(task) }
            } label: {
                Image(systemName: "ellipsis").frame(width: 24, height: 24)
            }
            .fixedSize()
            .menuIndicator(.hidden)
            .accessibilityLabel("Task actions")
        }
        .font(.system(size: 14))
        .menuStyle(.borderlessButton)
    }
}

struct WorkspaceEditorActions {
    let session: WorkspaceSession
    let onToggle: (TaskItem) -> Void
    let onOpen: (TaskItem) -> Void
    let onFollowUp: (String) -> Void
}

struct WorkspaceDocumentHeading: View {
    @Environment(TodayMdStore.self) private var store
    let task: TaskItem
    let actions: WorkspaceEditorActions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                Button {
                    actions.onToggle(task)
                } label: {
                    Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 25, weight: .regular))
                        .foregroundStyle(task.isDone ? Color.green : .secondary)
                        .frame(width: 30, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(task.isDone ? "Reopen task" : "Complete task")

                TextField(
                    "Task title",
                    text: Binding(
                        get: { task.title },
                        set: { store.updateTaskTitle(id: task.id, title: $0) }
                    ), axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: 28, weight: .bold))
                .lineLimit(1...6)
                .onSubmit { actions.session.focus = .notes(task.id) }
            }
            if let sourceID = task.plan.sourceTaskID, let source = store.task(id: sourceID) {
                Button {
                    actions.onOpen(source)
                } label: {
                    Label(source.title, systemImage: "arrow.turn.up.left")
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Open the original task")
            }
        }
    }
}

struct TaskWorkLogView: View {
    let taskID: UUID
    let updates: [TaskDocument.Update]
    @Bindable var session: WorkspaceSession
    let save: (String, Int?) -> Void

    @FocusState private var focused: Bool
    @State private var editing: Int?
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Divider()
            Label("Work log", systemImage: "clock.arrow.circlepath")
                .font(.system(size: 19, weight: .semibold))
            ForEach(updates.indices, id: \.self) { index in
                let entry = updates[index]
                HStack(alignment: .firstTextBaseline, spacing: 18) {
                    Text(timestamp(entry.date))
                        .font(.system(size: 14).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .help(entry.date.formatted())
                    if editing == index {
                        TextField("Update", text: $draft)
                            .onSubmit { finish(index) }
                            .onExitCommand { editing = nil }
                        Button("Save") { finish(index) }
                    } else {
                        Button {
                            draft = entry.text
                            editing = index
                        } label: {
                            Text(entry.text)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .buttonStyle(.plain)
                        .help("Edit update")
                    }
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "plus").foregroundStyle(.secondary)
                TextField(
                    "Add an update",
                    text: Binding(
                        get: { session.updateDrafts[taskID] ?? "" },
                        set: { session.updateDrafts[taskID] = $0 }
                    )
                )
                .textFieldStyle(.plain)
                .focused($focused)
                .onExitCommand { focused = false }
                .onSubmit(submit)
                if session.updateDrafts[taskID]?.isEmpty == false {
                    Button(action: submit) { Image(systemName: "arrow.up.circle.fill") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Save update")
                }
            }
            .frame(minHeight: 30)
        }
        .font(.system(size: 15))
        .onChange(of: session.focus, initial: true) { _, target in
            if target == .update(taskID) {
                DispatchQueue.main.async {
                    focused = true
                    session.focus = nil
                }
            }
        }
    }

    private func submit() {
        guard let text = session.updateDrafts.removeValue(forKey: taskID) else { return }
        save(text, nil)
    }

    private func finish(_ index: Int) {
        save(draft, index)
        editing = nil
    }

    private func timestamp(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}
