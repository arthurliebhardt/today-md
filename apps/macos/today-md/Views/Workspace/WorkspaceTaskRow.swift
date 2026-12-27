import SwiftUI

struct WorkspaceTaskRow: View {
    let task: TaskItem
    let selected: Bool
    let query: String
    let onSelect: (TaskItem, Bool) -> Void
    let onToggle: (TaskItem) -> Void
    let onDelete: (TaskItem) -> Void
    let onMove: (WorkspaceGroup) -> Void
    @State private var hovered = false

    var body: some View {
        let search = SearchPresentationQuery(query)
        HStack(spacing: 10) {
            TaskCompletionButton(task: task) { onToggle(task) }
            VStack(alignment: .leading, spacing: 4) {
                Text(search.highlightedText(for: task.title.isEmpty ? "Untitled" : task.title))
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(task.isDone ? .secondary : .primary)
                    .strikethrough(task.isDone)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if !search.isEmpty, let preview = search.preview(for: task) {
                    Text(search.highlightedText(for: preview))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: 7) {
                    if let project = task.list {
                        Circle().fill(project.listColor.symbolColor).frame(width: 8, height: 8)
                        Text(project.name).lineLimit(1)
                    }
                    if task.isScheduled {
                        Image(systemName: "calendar.badge.clock").accessibilityLabel("Scheduled")
                    }
                    if !search.isEmpty { Text(task.workspaceGroup.title) }
                }
                .foregroundStyle(.secondary)
                .font(.system(size: 13))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let minutes = task.plan.estimateMinutes, !task.isDone {
                Text(WorkspaceCapture.duration(minutes))
                    .font(.system(size: 13).monospacedDigit())
                    .fixedSize()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(minHeight: 52)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Color.orange.opacity(0.13) : Color.primary.opacity(hovered ? 0.045 : 0))
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture { onSelect(task, NSEvent.modifierFlags.contains(.shift)) }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction { onSelect(task, false) }
        .draggable(TaskItemTransfer(id: task.id))
        .contextMenu {
            Button(task.isDone ? "Reopen" : "Mark Done") { onToggle(task) }
            Menu("Move to") {
                ForEach(WorkspaceGroup.allCases) { group in
                    Button {
                        onMove(group)
                    } label: {
                        Label(group.title, systemImage: group.icon)
                    }
                }
            }
            Divider()
            Button("Delete", role: .destructive) { onDelete(task) }
        }
    }
}

struct WorkspaceDropRow: ViewModifier {
    let drop: (UUID, Bool) -> Void
    @State private var height: CGFloat = 0
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                height = $0
            }
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: TaskItemTransfer.self) { items, location in
                guard let id = items.first?.id else { return false }
                drop(id, location.y > height / 2)
                return true
            } isTargeted: {
                targeted = $0
            }
    }
}
