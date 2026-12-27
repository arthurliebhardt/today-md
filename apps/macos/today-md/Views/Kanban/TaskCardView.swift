import SwiftUI

struct TaskListBadgePicker: View {
    @Environment(TodayMdStore.self) private var store

    let task: TaskItem

    @State private var isPickerPresented = false

    private var listColor: Color {
        task.list?.listColor.symbolColor ?? .secondary
    }

    private var listLabel: String {
        task.list?.name ?? "Unassigned"
    }

    private var listIcon: String {
        task.list?.icon ?? "tray"
    }

    private var sortedLists: [TaskList] {
        store.lists.sorted { $0.sortOrder < $1.sortOrder }
    }

    var body: some View {
        Button {
            guard !sortedLists.isEmpty else { return }
            isPickerPresented = true
        } label: {
            labelChip
        }
        .buttonStyle(.plain)
        .disabled(sortedLists.isEmpty)
        .help("\(listLabel) · Move to another list")
        .accessibilityLabel("List")
        .accessibilityValue(listLabel)
        .popover(isPresented: $isPickerPresented, arrowEdge: .bottom) {
            pickerContent
        }
    }

    private var labelChip: some View {
        HStack(spacing: 5) {
            Image(systemName: listIcon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(listColor)
            Text(listLabel)
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private var pickerContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            pickerRow(
                title: "Unassigned",
                icon: "tray",
                color: .secondary,
                isSelected: task.list == nil,
                action: { assignTask(to: nil) }
            )

            Divider()
                .padding(.vertical, 2)

            ForEach(sortedLists) { list in
                pickerRow(
                    title: list.name,
                    icon: list.icon,
                    color: list.listColor.symbolColor,
                    isSelected: task.list?.id == list.id,
                    action: { assignTask(to: list.id) }
                )
            }
        }
        .padding(10)
        .frame(minWidth: 180, maxWidth: 300, alignment: .leading)
    }

    private func pickerRow(
        title: String,
        icon: String,
        color: Color,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.caption)
                    .foregroundStyle(color)

                Text(title)
                    .lineLimit(2)

                Spacer(minLength: 12)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(color)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? color.opacity(0.14) : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    private func assignTask(to listID: UUID?) {
        store.assignTask(id: task.id, toListID: listID)
        isPickerPresented = false
    }
}

struct TaskCompletionButton: View {
    let task: TaskItem
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: task.isDone ? "checkmark.circle.fill" : hovered ? "checkmark.circle" : "circle")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(task.isDone || hovered ? Color.green : .secondary.opacity(0.75))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(task.isDone ? "Reopen \(task.title)" : "Complete \(task.title)")
        .help(task.isDone ? "Mark as open" : "Mark as done")
    }
}

struct TaskCardView: View {
    enum Context {
        case board(showsList: Bool)
        case search
        case planner

        var showsList: Bool {
            if case .board(let showsList) = self { return showsList }
            return true
        }
    }

    @Environment(TodayMdStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false

    let task: TaskItem
    let context: Context
    let isSelected: Bool
    let onToggle: () -> Void
    let onMove: (TimeBlock) -> Void
    let onDelete: () -> Void

    private var borderColor: Color {
        if isSelected { return .accentColor }
        if contrast == .increased { return .primary.opacity(0.4) }
        return .primary.opacity(hovered ? 0.22 : 0.08)
    }

    private var notePreview: String? {
        guard case .board = context, !task.isDone else { return nil }
        return task.note?.summary
    }

    var body: some View {
        let metadata = task.cardMetadata
        let summary = notePreview
        let needsNoteIcon = summary == nil && metadata.hasNote && metadata.checkboxTotal == 0
        let query = SearchPresentationQuery(store.searchText)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        HStack(alignment: .top, spacing: 7) {
            TaskCompletionButton(task: task, action: onToggle)

            VStack(alignment: .leading, spacing: 6) {
                Text(query.highlightedText(for: task.title.isEmpty ? "Untitled" : task.title))
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(3)
                    .help(task.title)
                    .strikethrough(task.isDone)
                    .foregroundStyle(task.isDone ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)

                if !query.isEmpty, let preview = query.preview(for: task) {
                    Text(query.highlightedText(for: preview))
                        .font(.callout)
                        .lineLimit(2)
                        .foregroundStyle(.secondary)
                }

                if let summary {
                    Text(summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                if context.showsList || task.isScheduled || metadata.checkboxTotal > 0 || needsNoteIcon {
                    HStack(spacing: 8) {
                        if context.showsList {
                            TaskListBadgePicker(task: task)
                        }
                        if case .search = context {
                            Label(task.block.label, systemImage: task.block.icon)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        if case .planner = context, let minutes = task.plan.estimateMinutes {
                            Text(WorkspaceCapture.duration(minutes)).monospacedDigit().fixedSize()
                        }
                        if task.isScheduled {
                            Image(systemName: "calendar.badge.clock")
                                .foregroundStyle(.orange)
                                .accessibilityLabel("Scheduled")
                        }
                        if metadata.checkboxTotal > 0 {
                            HStack(spacing: 4) {
                                Image(systemName: "checklist")
                                Text("\(metadata.checkboxDone)/\(metadata.checkboxTotal)")
                                    .monospacedDigit()
                            }
                            .fixedSize()
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(metadata.checkboxDone) of \(metadata.checkboxTotal) checklist items complete")
                        }
                        if needsNoteIcon {
                            Image(systemName: "note.text")
                                .accessibilityLabel("Has notes")
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 9)
        .padding(.trailing, 12)
        .padding(.vertical, 10)
        .background {
            shape.fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
            if colorScheme == .dark { shape.fill(Color.primary.opacity(0.09)) }
            if isSelected { shape.fill(Color.accentColor.opacity(0.08)) }
        }
        .overlay {
            shape.strokeBorder(
                borderColor,
                lineWidth: isSelected ? 1.5 : 1
            )
            .allowsHitTesting(false)
        }
        .contentShape(shape)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .contextMenu {
            ForEach(TimeBlock.allCases) { block in
                if block != task.block {
                    Button("Move to \(block.label)") { onMove(block) }
                }
            }
            Divider()
            Button("Delete", role: .destructive, action: onDelete)
        }
    }
}

extension TaskNote {
    var summary: String? {
        let document = TaskDocument(markdown: content)
        for line in document.body.prefix(512).split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            let isChecklist = text.hasPrefix("- [ ] ") || text.hasPrefix("- [x] ") || text.hasPrefix("- [X] ")
            if text.isEmpty || isChecklist || MarkdownInlineDisplay.isDividerMarkdownLine(text) {
                continue
            }
            if text.hasPrefix("```") { return nil }
            let excerpt = String(text.prefix(160))
            if let parsed = try? AttributedString(markdown: excerpt) {
                return String(parsed.characters)
            }
            return excerpt
        }
        return document.updates.last?.text
    }
}
