import AppKit
import SwiftUI

struct WorkspaceView<MultipleSelection: View>: View {
    @Environment(TodayMdStore.self) private var store
    @EnvironmentObject private var purchaseManager: TodayMdPurchaseManager
    @Bindable var session: WorkspaceSession
    @Binding var selection: SidebarSelection
    let tasks: [TaskItem]
    let selectedTask: TaskItem?
    let selectedIDs: Set<UUID>
    let onSelect: (TaskItem, Bool) -> Void
    let onOpen: (TaskItem) -> Void
    let onToggle: (TaskItem) -> Void
    let onDelete: (TaskItem) -> Void
    let onMove: (Set<UUID>, WorkspaceGroup, UUID?) -> Void
    let onSchedule: () -> Void
    @ViewBuilder let multipleSelection: () -> MultipleSelection

    @FocusState private var capturing: Bool
    @State private var notice: String?

    private var project: TaskList? {
        guard case .list(let id) = selection else { return nil }
        return store.list(id: id)
    }

    private var logbook: Bool {
        !store.hasActiveSearch && selection == .all && session.page == .logbook
    }

    var body: some View {
        Group {
            if logbook {
                WorkspaceLogbook(tasks: store.allTasks, onOpen: onOpen)
            } else {
                WorkspaceSplit(showsList: !session.writing || selectedTask == nil) {
                    taskList
                } editor: {
                    document
                }
            }
        }
        .background(KeyboardShortcutMonitor(handler: handleShortcut))
        .onAppear {
            if session.focus == nil {
                DispatchQueue.main.async { capturing = false }
            }
        }
        .onChange(of: session.focus, initial: true) { _, target in
            guard target == .capture, !logbook, !store.hasActiveSearch else { return }
            DispatchQueue.main.async {
                capturing = true
                session.focus = nil
            }
        }
        .overlay(alignment: .bottom) {
            if let notice {
                Text(notice)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.1), radius: 5)
                    .padding(.bottom, 72)
                    .allowsHitTesting(false)
                    .task(id: notice) {
                        try? await Task.sleep(for: .seconds(2))
                        if !Task.isCancelled { self.notice = nil }
                    }
            }
        }
    }

    @ViewBuilder private var document: some View {
        if selectedIDs.count > 1 {
            multipleSelection()
        } else if let task = selectedTask {
            WorkspaceDocumentView(
                task: task, session: session, onToggle: onToggle, onDelete: onDelete,
                onMove: { onMove([task.id], $0, nil) }, onOpen: onOpen,
                onFollowUp: { createFollowUp($0, from: task) }
            )
            .id(task.id)
        } else if store.hasActiveSearch {
            ContentUnavailableView.search(text: store.searchText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label(store.isEmpty ? "Plan your first task" : "No tasks here", systemImage: "square.and.pencil")
            } description: {
                Text("Add a task, then use its page for notes, checklists and progress updates.")
            } actions: {
                Button("Add Task") { capturing = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var captureExamples: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Quick capture").font(.headline)
            Text("Paste one task per line, or add details at the end of a title.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Review copy 20m @next")
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
            Text("This puts a 20-minute task in Up next. Use @week or @backlog to plan it for later.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.top, 22)
    }

    private var taskList: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 22) {
                heading
                if !store.hasActiveSearch {
                    captureField
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)
            .padding(.bottom, 12)

            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if store.hasActiveSearch {
                            ForEach(tasks) { task in row(task) }
                        } else if tasks.isEmpty {
                            captureExamples
                        } else {
                            ForEach(WorkspaceGroup.allCases) { group in
                                let items = tasks.filter { !$0.isDone && $0.workspaceGroup == group }
                                if !items.isEmpty
                                    || (selection == .all && session.page == .today && group.block == .today)
                                {
                                    taskSection(group, tasks: items)
                                }
                            }
                            let done = tasks.filter(\.isDone)
                            if !done.isEmpty {
                                sectionHeading("Done", count: done.count, expanded: session.doneExpanded) {
                                    session.doneExpanded.toggle()
                                }
                                .dropDestination(for: TaskItemTransfer.self) { transfers, _ in
                                    guard let id = transfers.first?.id else { return false }
                                    store.setTasksCompletion(ids: Array(dragIDs(id)), isDone: true)
                                    return true
                                }
                                if session.doneExpanded {
                                    ForEach(done) { task in row(task) }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 30)
                }
                .onChange(of: selectedTask?.id, initial: true) { _, id in
                    guard let id else { return }
                    DispatchQueue.main.async { reader.scrollTo(id) }
                }
                .onChange(of: tasks.map(\.id)) { _, items in
                    guard let id = selectedTask?.id, items.contains(id) else { return }
                    DispatchQueue.main.async { reader.scrollTo(id) }
                }
            }
        }
    }

    private var heading: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: store.hasActiveSearch ? "magnifyingglass" : project?.icon ?? session.page.icon)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(store.hasActiveSearch ? .secondary : project?.listColor.symbolColor ?? .orange)
            VStack(alignment: .leading, spacing: 3) {
                Text(store.hasActiveSearch ? "Search" : project?.name ?? session.page.title)
                    .font(.system(size: 28, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if !store.hasActiveSearch && project == nil && session.page == .today {
                    TimelineView(.everyMinute) { context in
                        ViewThatFits(in: .horizontal) {
                            Text(context.date, format: .dateTime.weekday(.wide).day().month(.wide)).fixedSize()
                            Text(context.date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
                                .fixedSize()
                            Text(context.date, format: .dateTime.day().month(.abbreviated)).fixedSize()
                        }
                    }
                    .foregroundStyle(.secondary)
                } else {
                    Text(
                        store.hasActiveSearch
                            ? (tasks.count == 1 ? "1 result" : "\(tasks.count) results")
                            : "\(tasks.filter { !$0.isDone }.count) open"
                    )
                    .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button(action: onSchedule) {
                Label("Schedule", systemImage: "calendar")
            }
            .workspaceScheduleButton()
            .help("Open the calendar planner")
            .accessibilityLabel("Schedule")
        }
    }

    private var captureField: some View {
        HStack(spacing: 10) {
            Button(action: { capturing = true }) {
                Image(systemName: "plus").font(.title3).foregroundStyle(.orange)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add a task")
            TextField("Add a task", text: $session.captureDraft, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused($capturing)
                .onSubmit { submit(write: NSEvent.modifierFlags.contains(.shift)) }
                .onExitCommand { capturing = false }
            if session.captureDraft.isEmpty {
                Text("N")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            } else {
                Button(action: { submit(write: false) }) {
                    Image(systemName: "return")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Create task")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.background, in: RoundedRectangle(cornerRadius: 11))
        .overlay {
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(
                    capturing ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: capturing ? 1.5 : 1
                )
                .allowsHitTesting(false)
        }
        .help("Add an estimate, project or destination, e.g. Review copy 20m #Work @next")
        .overlay(alignment: .bottomLeading) {
            if capturing {
                Text(captureHint)
                    .lineLimit(1)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .offset(y: 17)
            }
        }
    }

    private func taskSection(_ group: WorkspaceGroup, tasks items: [TaskItem]) -> some View {
        let expanded = !session.collapsed.contains(group)
        return VStack(alignment: .leading, spacing: 0) {
            sectionHeading(group.title, count: items.count, expanded: expanded) {
                if expanded { session.collapsed.insert(group) } else { session.collapsed.remove(group) }
            }
            .dropDestination(for: TaskItemTransfer.self) { transfers, _ in
                guard let id = transfers.first?.id else { return false }
                onMove(dragIDs(id), group, nil)
                return true
            }
            if expanded {
                ForEach(items) { task in
                    row(task)
                        .modifier(
                            WorkspaceDropRow { dragged, below in
                                let ids = dragIDs(dragged)
                                let next = items.drop { $0.id != task.id }.dropFirst().first {
                                    !ids.contains($0.id)
                                }
                                onMove(ids, group, below ? next?.id : task.id)
                            })
                }
                if items.isEmpty {
                    Text(group == .upNext ? "Drag your priorities here." : "Drop tasks here for later.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 11)
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                        .contentShape(Rectangle())
                        .dropDestination(for: TaskItemTransfer.self) { transfers, _ in
                            guard let id = transfers.first?.id else { return false }
                            onMove(dragIDs(id), group, nil)
                            return true
                        }
                }
            }
        }
    }

    private func dragIDs(_ id: UUID) -> Set<UUID> {
        selectedIDs.contains(id) ? selectedIDs : [id]
    }

    private func sectionHeading(_ title: String, count: Int, expanded: Bool, toggle: @escaping () -> Void)
        -> some View
    {
        Button(action: toggle) {
            HStack(spacing: 9) {
                Text(title).font(.system(size: 17, weight: .semibold))
                Text(count, format: .number).font(.system(size: 15)).foregroundStyle(.secondary)
                Spacer()
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.top, 20)
            .padding(.bottom, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }

    private func row(_ task: TaskItem) -> some View {
        WorkspaceTaskRow(
            task: task, selected: selectedIDs.contains(task.id), query: store.searchText,
            onSelect: onSelect, onToggle: onToggle, onDelete: onDelete,
            onMove: { onMove(dragIDs(task.id), $0, nil) }
        )
        .id(task.id)
    }

    private var drafts: [WorkspaceCapture] {
        session.captureDraft.components(separatedBy: .newlines).compactMap {
            WorkspaceCapture.parse(
                $0, defaultGroup: project == nil ? session.page.captureGroup : .later,
                listID: project?.id, lists: store.lists)
        }
    }

    private var captureHint: String {
        let parsed = drafts
        guard let first = parsed.first else { return "Return to add · ⇧Return to write notes" }
        if parsed.count > 1 { return "Return to add \(parsed.count) tasks" }
        let items = [
            first.group.title, first.listID.flatMap(store.list(id:))?.name,
            first.minutes.map(WorkspaceCapture.duration), "⇧Return to write",
        ]
        return items.compactMap { $0 }.joined(separator: " · ")
    }

    private func submit(write: Bool) {
        let parsed = drafts
        guard !parsed.isEmpty, authorize(parsed.count), let first = store.capture(parsed).first else { return }
        session.captureDraft = ""
        onOpen(first)
        if write {
            capturing = false
            session.focus = .notes(first.id)
        } else {
            capturing = true
        }
    }

    private func authorize(_ count: Int) -> Bool {
        purchaseManager.authorizeTaskCreation(
            currentListCount: store.lists.count, currentTaskCount: store.allTasks.count, adding: count
        )
    }

    private func createFollowUp(_ title: String, from task: TaskItem) {
        let draft = WorkspaceCapture(title: title, group: .inbox, listID: task.list?.id, sourceTaskID: task.id)
        guard authorize(1), !store.capture([draft]).isEmpty else { return }
        notice = "Follow-up added to Inbox"
    }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if capturing, event.keyCode == 36 || event.keyCode == 76 {
            guard flags.isEmpty || flags == .shift else { return false }
            if let text = event.window?.firstResponder as? NSTextView, text.hasMarkedText() { return false }
            submit(write: flags == .shift)
            return true
        }
        guard !(event.window?.firstResponder is NSTextView) else { return false }
        if logbook {
            guard flags.isEmpty, event.charactersIgnoringModifiers == "n" else { return false }
            session.page = .inbox
            session.focus = .capture
            return true
        }
        let visible = tasks.filter {
            store.hasActiveSearch
                || ($0.isDone ? session.doneExpanded : !session.collapsed.contains($0.workspaceGroup))
        }
        if event.keyCode == 125 || event.keyCode == 126, flags.isEmpty || flags == .shift {
            let down = event.keyCode == 125
            if flags == .shift, let task = selectedTask, !task.isDone, !store.hasActiveSearch {
                let peers = visible.filter { $0.workspaceGroup == task.workspaceGroup && !$0.isDone }
                guard let index = peers.firstIndex(of: task), peers.indices.contains(index + (down ? 1 : -1))
                else { return false }
                let destination = index + (down ? 2 : -1)
                onMove(
                    [task.id], task.workspaceGroup,
                    peers.indices.contains(destination) ? peers[destination].id : nil)
            } else {
                step(down ? 1 : -1, in: visible)
            }
            return true
        }
        guard flags.isEmpty, let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        switch key {
        case "n":
            session.writing = false
            store.searchText = ""
            session.focus = .capture
        case "j": step(1, in: visible)
        case "k": step(-1, in: visible)
        case "\u{1b}" where session.writing: session.writing = false
        default:
            guard let task = selectedTask, selectedIDs.count == 1 else { return false }
            switch key {
            case "e": session.focus = .notes(task.id)
            case "l": session.focus = .update(task.id)
            case "x": onToggle(task)
            case "t": onMove([task.id], .upNext, nil)
            case "w": onMove([task.id], .thisWeek, nil)
            case "b": onMove([task.id], .backlog, nil)
            case "i": onMove([task.id], .inbox, nil)
            case "p": onMove([task.id], task.workspaceGroup == .upNext ? .later : .upNext, nil)
            default: return false
            }
        }
        return true
    }

    private func step(_ delta: Int, in items: [TaskItem]) {
        guard !items.isEmpty else { return }
        let index = items.firstIndex { $0.id == selectedTask?.id } ?? (delta > 0 ? -1 : items.count)
        onSelect(items[min(max(0, index + delta), items.count - 1)], false)
    }
}

extension View {
    @ViewBuilder
    fileprivate func workspaceScheduleButton() -> some View {
        if #available(macOS 26, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }
}
