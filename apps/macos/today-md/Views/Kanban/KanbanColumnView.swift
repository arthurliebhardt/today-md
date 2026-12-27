import SwiftUI

/// The board and search results use the same selection, reordering and completion gestures.
struct TaskColumnView: View {
    let tasks: [TaskItem]
    let context: TaskCardView.Context
    let selectedTaskIDs: Set<UUID>
    @Binding var doneSectionExpanded: Bool
    let onSelect: (TaskItem, Bool) -> Void
    let onMove: (UUID, TimeBlock) -> Void
    let onMarkDone: (UUID) -> Void
    let onDelete: (TaskItem) -> Void
    let onToggle: (TaskItem) -> Void
    let onReorderActive: (UUID, UUID?) -> Void
    var onAdd: ((String) -> Void)?

    @State private var endTargeted = false
    @State private var doneTargeted = false
    @State private var doneContentHeight: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let active = tasks.filter { !$0.isDone }
        let done = tasks.filter(\.isDone)
        GeometryReader { proxy in
            let onlyCompletedMatches = onAdd == nil && active.isEmpty
            let doneLimit = proxy.size.height * (onlyCompletedMatches ? 1 : 0.45)
            VStack(spacing: 0) {
                if !onlyCompletedMatches {
                    activeSection(active)
                }
                doneSection(done, maxHeight: doneLimit)
            }
            .frame(height: proxy.size.height, alignment: .top)
        }
    }

    private func activeSection(_ active: [TaskItem]) -> some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(active) { task in
                    card(task)
                        .modifier(ReorderDestination { id, after in
                            guard let index = active.firstIndex(of: task) else { return }
                            let next = active.dropFirst(index + 1).first
                            onReorderActive(id, after ? next?.id : task.id)
                        })
                }
                endDropTarget
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
        }
        .frame(maxHeight: .infinity)
    }

    private func card(_ task: TaskItem) -> some View {
        TaskCardView(
            task: task,
            context: context,
            isSelected: selectedTaskIDs.contains(task.id),
            onToggle: { onToggle(task) },
            onMove: { onMove(task.id, $0) },
            onDelete: { onDelete(task) }
        )
        .gesture(
            TapGesture().modifiers(.shift).onEnded { onSelect(task, true) }
                .exclusively(before: TapGesture().onEnded { onSelect(task, false) })
        )
        .accessibilityAction { onSelect(task, false) }
        .draggable(TaskItemTransfer(id: task.id))
    }

    private var endDropTarget: some View {
        Group {
            if let onAdd {
                AddTaskField(onAdd: onAdd)
            } else {
                Color.clear.frame(height: 32)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(endTargeted ? 0.14 : 0)))
        .contentShape(Rectangle())
        .dropDestination(for: TaskItemTransfer.self) { items, _ in
            guard let item = items.first else { return false }
            onReorderActive(item.id, nil)
            return true
        } isTargeted: { endTargeted = $0 }
    }

    private func doneSection(_ done: [TaskItem], maxHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            Divider().padding(.horizontal, 14)
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { doneSectionExpanded.toggle() }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(done.isEmpty && !doneTargeted ? Color.secondary : .green)
                    Text("Done").fontWeight(.medium)
                    Text(done.count, format: .number).monospacedDigit()
                    Spacer()
                    Image(systemName: doneSectionExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 16)
                .frame(height: 42)
                .contentShape(Rectangle())
            }
            .foregroundStyle(.secondary)
            .buttonStyle(.plain)
            .help("Drop a task here to mark it done")
            .accessibilityValue(doneSectionExpanded ? "Expanded" : "Collapsed")

            if doneSectionExpanded {
                if done.isEmpty {
                    Text("Drop tasks here to complete them.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                        .padding(.bottom, 16)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(done) { task in card(task) }
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { doneContentHeight = $0 }
                    }
                    .frame(maxHeight: min(doneContentHeight ?? maxHeight, maxHeight))
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.green.opacity(doneTargeted ? 0.14 : 0)))
        .contentShape(Rectangle())
        .dropDestination(for: TaskItemTransfer.self) { items, _ in
            for item in items { onMarkDone(item.id) }
            return !items.isEmpty
        } isTargeted: { doneTargeted = $0 }
    }
}

private struct ReorderDestination: ViewModifier {
    let reorder: (UUID, Bool) -> Void
    @State private var height: CGFloat = 0
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: TaskItemTransfer.self) { items, location in
                guard let item = items.first else { return false }
                reorder(item.id, location.y > height / 2)
                return true
            } isTargeted: { targeted = $0 }
    }
}

private struct AddTaskField: View {
    let onAdd: (String) -> Void
    @State private var isAdding = false
    @State private var title = ""
    @State private var hovered = false
    @FocusState private var focused: Bool

    var body: some View {
        if isAdding {
            TextField("Task title", text: $title)
                .textFieldStyle(.plain)
                .focused($focused)
                .onAppear { focused = true }
                .onSubmit {
                    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { onAdd(trimmed) }
                    cancel()
                }
                .onExitCommand { cancel() }
                .onChange(of: focused) { _, isFocused in
                    if !isFocused && title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { cancel() }
                }
                .padding(12)
                .background(.background, in: RoundedRectangle(cornerRadius: 9))
                .overlay {
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(Color.accentColor, lineWidth: focused ? 1.5 : 0)
                }
        } else {
            Button {
                isAdding = true
            } label: {
                Label("Add Task", systemImage: "plus")
                    .font(.body.weight(.medium))
                    .padding(.horizontal, 13)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    .foregroundStyle(hovered ? .primary : .secondary)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(hovered ? 0.06 : 0)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
        }
    }

    private func cancel() {
        title = ""
        isAdding = false
        hovered = false
    }
}
