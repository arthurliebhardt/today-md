import SwiftUI

struct TaskDetailView: View {
    @Environment(TodayMdStore.self) private var store

    let task: TaskItem
    let onToggle: (TaskItem) -> Void
    let onDelete: (TaskItem) -> Void

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    Divider()
                    ChecklistSection(task: task)
                    Divider()
                    MarkdownEditorView(task: task)
                }
                .frame(
                    maxWidth: .infinity,
                    minHeight: max(proxy.size.height - 36, 0),
                    alignment: .topLeading
                )
                .padding(18)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                TaskCompletionButton(task: task) { onToggle(task) }

                TextField("Task title", text: Binding(
                    get: { task.title },
                    set: { store.updateTaskTitle(id: task.id, title: $0) }
                ), axis: .vertical)
                .font(.title2.bold())
                .textFieldStyle(.plain)
                .lineLimit(1...5)

                Button(role: .destructive) {
                    onDelete(task)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Delete task")
                .accessibilityLabel("Delete task")
            }

            HStack(spacing: 10) {
                TaskListBadgePicker(task: task)
                Spacer(minLength: 0)
                Text("Created \(task.creationDate.formatted(date: .abbreviated, time: .omitted))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .help(task.creationDate.formatted(date: .long, time: .shortened))
            }
        }
    }
}
