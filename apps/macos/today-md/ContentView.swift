import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(TodayMdStore.self) private var store
    @EnvironmentObject private var calendarService: TodayMdCalendarService
    @EnvironmentObject private var syncService: TodayMdSyncService
    @EnvironmentObject private var undoController: AppUndoController
    @EnvironmentObject private var presentationState: AppPresentationState
    @EnvironmentObject private var dynamicIslandController: GlobalDynamicIslandController
    @EnvironmentObject private var purchaseManager: TodayMdPurchaseManager
    @AppStorage(TodayMdPreferenceKey.workspaceMode) private var workspaceModeRawValue = WorkspaceMode.workspace.rawValue
    @AppStorage(TodayMdPreferenceKey.calendarDefaultDurationMinutes) private var calendarDefaultDurationMinutes = 60
    @AppStorage(TodayMdPreferenceKey.calendarDefaultIdentifier) private var calendarDefaultIdentifier = ""

    @State private var workspace = WorkspaceSession()
    @State private var searchPresented = false
    @State private var selection: SidebarSelection = .all
    @State private var selectedTaskID: UUID?
    @State private var selectedTaskIDs: Set<UUID> = []
    @State private var selectionAnchorTaskID: UUID?
    @State private var focusedBlock: TimeBlock?
    @State private var expandedDoneBlocks: Set<TimeBlock> = []
    @State private var allTasksDoneSectionExpanded = false
    @State private var showsWeek = false
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var visibilityBeforeWriting: NavigationSplitViewVisibility?
    @State private var windowIsNarrow = false
    @State private var showingCalendarDestinationDialog = false
    @State private var shouldPromptForCalendarDestinationAfterConnect = false
    @State private var transferAlert: TransferAlert?
    @State private var plannerThisWeekCollapsed = false
    @State private var plannerBacklogCollapsed = false
    @State private var showingPlannerTaskCreationSheet = false
    @State private var plannerTaskDraftTitle = ""
    @State private var plannerTaskDraftListID: UUID?
    @State private var plannerTaskDraftBlock: TimeBlock = .today

    private var selectedList: TaskList? {
        guard case .list(let id) = selection else { return nil }
        return store.list(id: id)
    }

    private var selectedTask: TaskItem? {
        guard let selectedTaskID else { return nil }
        return store.task(id: selectedTaskID)
    }

    private var isBoardLayoutActive: Bool {
        activeWorkspaceMode == .board && !store.hasActiveSearch
    }

    private var workspaceMode: WorkspaceMode {
        WorkspaceMode.preferred(workspaceModeRawValue)
    }

    private var workspaceModeSelection: Binding<WorkspaceMode> {
        Binding(
            get: { activeWorkspaceMode },
            set: { newMode in
                if newMode == .planner, !purchaseManager.hasProAccess {
                    purchaseManager.presentPaywall(message: "Calendar Planner is included with the lifetime Pro unlock.")
                    return
                }

                workspaceModeRawValue = newMode.rawValue
            }
        )
    }

    private var activeWorkspaceMode: WorkspaceMode {
        workspaceMode == .planner && !purchaseManager.hasProAccess ? .workspace : workspaceMode
    }

    private var weekSelection: Binding<Bool> {
        Binding(
            get: { purchaseManager.hasProAccess && showsWeek },
            set: { visible in
                if visible && !purchaseManager.hasProAccess {
                    purchaseManager.presentPaywall(message: "The Week calendar is included with the lifetime Pro unlock.")
                    return
                }
                showsWeek = visible
            }
        )
    }

    private func listTasks(for block: TimeBlock) -> [TaskItem] {
        guard let list = selectedList else { return [] }
        return store.filteredTasks(
            list.items
                .filter { $0.block == block }
                .sorted { $0.sortOrder < $1.sortOrder }
            )
    }

    private func boardTasks(for block: TimeBlock) -> [TaskItem] {
        if selectedList != nil {
            return listTasks(for: block)
        }

        return store.allTasks
            .filter { $0.block == block }
            .sorted(by: taskSort)
    }

    private var preferredVisibleTasks: [TaskItem] {
        if store.hasActiveSearch {
            return store.rankedTasks(store.allTasks)
        }

        let tasks = TaskVisibilityScope.tasks(for: selection, store: store)

        let activeTasks = tasks.filter { !$0.isDone }
        let doneTasks = tasks.filter(\.isDone)
        return activeTasks + doneTasks
    }

    private var plannerVisibleTasks: [TaskItem] {
        let tasks: [TaskItem]

        if store.hasActiveSearch {
            tasks = store.rankedTasks(store.allTasks)
        } else {
            tasks = TaskVisibilityScope.tasks(for: selection, store: store)
        }

        let activeTasks = tasks.filter { !$0.isDone }
        let doneTasks = tasks.filter(\.isDone)
        return activeTasks + doneTasks
    }

    private var currentVisibleTasks: [TaskItem] {
        switch activeWorkspaceMode {
        case .workspace: workspace.tasks(store: store, selection: selection)
        case .board: preferredVisibleTasks
        case .planner: plannerVisibleTasks
        }
    }

    private var visibleFlatTasks: [TaskItem] {
        if activeWorkspaceMode == .workspace {
            return currentVisibleTasks.filter {
                store.hasActiveSearch || ($0.isDone ? workspace.doneExpanded : !workspace.collapsed.contains($0.workspaceGroup))
            }
        }
        let activeTasks = currentVisibleTasks.filter { !$0.isDone }
        guard allTasksDoneSectionExpanded else { return activeTasks }
        let doneTasks = currentVisibleTasks.filter(\.isDone)
        return activeTasks + doneTasks
    }

    private func syncSelectedTask() {
        let visibleTasks = currentVisibleTasks
        let visibleIDs = Set(visibleTasks.map(\.id))
        var retainedIDs = selectedTaskIDs.intersection(visibleIDs)

        if let selectedTaskID, visibleIDs.contains(selectedTaskID) {
            retainedIDs.insert(selectedTaskID)
        }

        if let selectedTaskID, !retainedIDs.contains(selectedTaskID) {
            self.selectedTaskID = visibleTasks.first(where: { retainedIDs.contains($0.id) })?.id
        } else if selectedTaskID == nil {
            self.selectedTaskID = visibleTasks.first(where: { retainedIDs.contains($0.id) })?.id
        }

        if activeWorkspaceMode == .workspace, retainedIDs.isEmpty {
            let first = visibleTasks.first(where: { !$0.isDone }) ?? visibleTasks.first
            if let first {
                selectedTaskID = first.id
                retainedIDs = [first.id]
                selectionAnchorTaskID = first.id
            } else {
                workspace.writing = false
            }
        }
        selectedTaskIDs = retainedIDs
        if let selectionAnchorTaskID, !visibleIDs.contains(selectionAnchorTaskID) {
            self.selectionAnchorTaskID = nil
        }
        syncFocusedBlock()
    }

    private func validateSelection() {
        guard case .list(let id) = selection else { return }
        if store.list(id: id) == nil {
            selection = .all
        }
    }

    private func syncFocusedBlock() {
        guard isBoardLayoutActive else {
            focusedBlock = nil
            return
        }

        if let selectedTask, isTaskVisibleOnCurrentBoard(selectedTask) {
            focusedBlock = selectedTask.block
        } else if focusedBlock == nil {
            focusedBlock = .today
        }
    }

    private var orderedSelectedTaskIDs: [UUID] {
        currentVisibleTasks.map(\.id).filter { selectedTaskIDs.contains($0) }
    }

    private func orderedTaskIDsForLane(_ block: TimeBlock) -> [UUID] {
        let laneTasks = boardTasks(for: block)
        let activeTaskIDs = laneTasks.filter { !$0.isDone }.map(\.id)
        guard isDoneSectionExpanded(for: block) else { return activeTaskIDs }
        let doneTaskIDs = laneTasks.filter(\.isDone).map(\.id)
        return activeTaskIDs + doneTaskIDs
    }

    private var canCreateTaskInFocusedLane: Bool {
        isBoardLayoutActive && effectiveFocusedBlock != nil && !isModalUIActive
    }

    private var canSelectAllVisibleTasks: Bool {
        !currentVisibleTasks.isEmpty && !isModalUIActive
    }

    private var currentSelectionTaskIDs: [UUID] {
        let orderedIDs = orderedSelectedTaskIDs
        if !orderedIDs.isEmpty {
            return orderedIDs
        }

        if let selectedTaskID {
            return [selectedTaskID]
        }

        return []
    }

    private var canMarkSelectedTasksDone: Bool {
        !isModalUIActive && currentSelectionTaskIDs.contains { taskID in
            store.task(id: taskID)?.isDone == false
        }
    }

    private var orderedSelectedTasks: [TaskItem] {
        currentSelectionTaskIDs.compactMap(store.task(id:))
    }

    private var hasMultipleSelectedTasks: Bool {
        orderedSelectedTasks.count > 1
    }

    private var isModalUIActive: Bool {
        presentationState.showingKeyboardShortcuts
    }

    private var workspaceCommandActions: WorkspaceCommandActions {
        WorkspaceCommandActions(
            canCreateTask: !isModalUIActive && (activeWorkspaceMode == .workspace || canCreateTaskInFocusedLane),
            canMarkTasksDone: !isModalUIActive && canMarkSelectedTasksDone,
            findTasks: { searchPresented = true },
            createTask: performCreateTaskCommand,
            markTasksDone: performMarkTasksDoneCommand
        )
    }

    private var isEditingText: Bool {
        NSApp.keyWindow?.firstResponder is NSTextView
    }

    private var effectiveFocusedBlock: TimeBlock? {
        if let focusedBlock {
            return focusedBlock
        }

        if isBoardLayoutActive {
            return selectedTask?.block ?? .today
        }

        return nil
    }

    private func performCreateTaskCommand() {
        if activeWorkspaceMode == .workspace {
            if workspace.page == .logbook && selection == .all { workspace.page = .inbox }
            workspace.writing = false
            store.searchText = ""
            searchPresented = false
            workspace.focus = .capture
            return
        }
        guard !isModalUIActive, !isEditingText, canCreateTaskInFocusedLane else { return }
        createTaskInFocusedLane()
    }

    private func performMarkTasksDoneCommand() {
        guard !isModalUIActive, !isEditingText, canMarkSelectedTasksDone else { return }
        markSelectedTasksDone()
    }

    private func performSelectAllCommand() {
        guard !isModalUIActive, !isEditingText, canSelectAllVisibleTasks else { return }
        selectAllTasksInCurrentContext()
    }

    private func performDeleteCommand() {
        guard !isModalUIActive, !isEditingText, !currentSelectionTaskIDs.isEmpty else { return }
        deleteSelectedTasks()
    }



    private func openShortcutCheatsheet() {
        presentationState.presentKeyboardShortcuts()
    }






    private func syncScheduledTasksIntoToday() {
        let scheduledTaskIDs = calendarService.managedTaskIDs(forDay: Date())
        store.promoteScheduledTasksToToday(ids: scheduledTaskIDs)
    }

    private func presentPlannerTaskCreationSheet() {
        plannerTaskDraftTitle = ""
        plannerTaskDraftBlock = plannerDefaultNewTaskBlock

        if let selectedList {
            plannerTaskDraftListID = selectedList.id
        } else {
            plannerTaskDraftListID = selectedTask?.list?.id
        }

        showingPlannerTaskCreationSheet = true
    }

    private func expandPlannerSection(for block: TimeBlock) {
        switch block {
        case .today:
            break
        case .thisWeek:
            plannerThisWeekCollapsed = false
        case .backlog:
            plannerBacklogCollapsed = false
        }
    }

    private func createTaskFromPlannerSheet() {
        let normalizedTitle = plannerTaskDraftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedTitle.isEmpty else { return }
        guard purchaseManager.authorizeTaskCreation(
            currentListCount: store.lists.count,
            currentTaskCount: store.allTasks.count
        ) else {
            showingPlannerTaskCreationSheet = false
            return
        }

        guard let task = store.quickAddTask(
            title: normalizedTitle,
            to: plannerTaskDraftBlock,
            listID: plannerTaskDraftListID
        ) else {
            return
        }

        expandPlannerSection(for: plannerTaskDraftBlock)
        showingPlannerTaskCreationSheet = false
        setSingleSelection(task.id, focusedBlock: plannerTaskDraftBlock)
    }

    private func presentTransferError(title: String, error: Error) {
        transferAlert = TransferAlert(
            title: title,
            message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        )
    }


    private func syncMarkdownArchive() {
        guard purchaseManager.hasProAccess, !syncService.syncEnabled else { return }

        do {
            try TodayMdMarkdownArchiveService.reconcileArchive(with: store)
        } catch {
            presentTransferError(title: "Markdown Archive Sync Failed", error: error)
        }
    }

    private func writeMarkdownArchive() {
        guard !syncService.syncEnabled else { return }

        do {
            try TodayMdMarkdownArchiveService.syncNotes(for: store.allTasks)
        } catch {
            presentTransferError(title: "Markdown Archive Sync Failed", error: error)
        }
    }

    private func handleApplicationDidBecomeActive() {
        if syncService.syncEnabled {
            if purchaseManager.hasProAccess {
                syncService.handleAppDidBecomeActive()
            }
            return
        }

        guard purchaseManager.hasProAccess else { return }

        do {
            try TodayMdMarkdownArchiveService.syncArchiveAfterApplicationDidBecomeActive(with: store)
        } catch {
            presentTransferError(title: "Markdown Archive Sync Failed", error: error)
        }
    }



    private var syncConflictIsPresented: Binding<Bool> {
        Binding(
            get: { syncService.conflict != nil },
            set: { _ in }
        )
    }

    private var calendarPreferredIdentifier: String? {
        calendarDefaultIdentifier.isEmpty ? nil : calendarDefaultIdentifier
    }

    private var writableCalendars: [TodayMdCalendarSummary] {
        calendarService.writableCalendars
    }

    private var hasExplicitCalendarDestinationSelection: Bool {
        writableCalendars.contains { $0.id == calendarDefaultIdentifier }
    }

    private var resolvedCalendarDestinationIdentifier: String {
        if hasExplicitCalendarDestinationSelection {
            return calendarDefaultIdentifier
        }

        return calendarService.selectedDestinationCalendar(preferredIdentifier: nil)?.id
            ?? writableCalendars.first?.id
            ?? ""
    }

    private var needsCalendarDestinationSelection: Bool {
        calendarService.authorizationStatus.canReadEvents
            && !writableCalendars.isEmpty
            && !hasExplicitCalendarDestinationSelection
    }




    private var plannerShelfPhaseKey: String {
        if !calendarService.authorizationStatus.canReadEvents {
            return "authorization-\(calendarService.authorizationStatus.label)"
        }

        if calendarService.selectedDestinationCalendar(preferredIdentifier: calendarPreferredIdentifier) == nil {
            return "no-writable-calendar"
        }

        return "calendar-ready"
    }

    private func presentCalendarDestinationSelectionIfNeeded() {
        guard purchaseManager.hasProAccess else {
            showingCalendarDestinationDialog = false
            shouldPromptForCalendarDestinationAfterConnect = false
            return
        }

        if shouldPromptForCalendarDestinationAfterConnect {
            guard !writableCalendars.isEmpty else { return }
            showingCalendarDestinationDialog = true
            shouldPromptForCalendarDestinationAfterConnect = false
            return
        }

        guard needsCalendarDestinationSelection else {
            showingCalendarDestinationDialog = false
            return
        }

        showingCalendarDestinationDialog = true
    }

    private func selectCalendarDestination(_ calendarID: String) {
        guard writableCalendars.contains(where: { $0.id == calendarID }) else { return }
        calendarDefaultIdentifier = calendarID
        showingCalendarDestinationDialog = false
        shouldPromptForCalendarDestinationAfterConnect = false
    }





    private func syncConflictMessage(_ conflict: SyncConflict) -> String {
        var fragments: [String] = [
            "The cloud folder contains changes that do not match this Mac's unsynced edits."
        ]

        if let remoteUpdatedAt = conflict.remoteUpdatedAt {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            fragments.append("Cloud update: \(formatter.string(from: remoteUpdatedAt)).")
        }

        if let remoteUpdatedByDeviceID = conflict.remoteUpdatedByDeviceID {
            fragments.append("Cloud device: \(remoteUpdatedByDeviceID).")
        }

        fragments.append("Choose which version should win. The discarded version will be saved in Conflict Backups.")
        return fragments.joined(separator: " ")
    }


    private var calendarDestinationSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Choose a calendar").font(.title2.bold())
            Text("New task blocks will appear on this calendar.")
                .foregroundStyle(.secondary)
            List(writableCalendars) { calendar in
                Button {
                    selectCalendarDestination(calendar.id)
                } label: {
                    HStack(spacing: 12) {
                        Circle().fill(calendar.accentColor).frame(width: 10, height: 10)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(calendar.displayTitle).font(.headline).lineLimit(1)
                            Text(calendar.subtitle).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .scrollContentBackground(.hidden)
            .frame(height: min(320, CGFloat(writableCalendars.count) * 55 + 12))
            if !needsCalendarDestinationSelection {
                HStack {
                    Spacer()
                    Button("Cancel") { showingCalendarDestinationDialog = false }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(24)
        .frame(width: 450)
        .interactiveDismissDisabled(needsCalendarDestinationSelection)
    }

    private var shortcutsSheetView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Keyboard Shortcuts").font(.title.bold())
            Text("Press Escape to leave the editor before using single-key shortcuts.")
                .foregroundStyle(.secondary)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(ShortcutCheatsheet.sections) { section in
                        Text(section.title)
                            .font(.title3.bold())
                            .padding(.top, 8)
                        ForEach(section.items) { item in
                            HStack(alignment: .firstTextBaseline, spacing: 16) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title).fontWeight(.medium)
                                    Text(item.detail).font(.callout).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                                ShortcutSequenceView(shortcut: item.shortcut, tone: .secondary)
                            }
                        }
                        Divider()
                    }
                }
                .padding(.trailing, 10)
            }
            HStack {
                Spacer()
                Button("Close") { presentationState.showingKeyboardShortcuts = false }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 610, height: 560)
    }

    @ViewBuilder
    private var contentColumn: some View {
        if store.hasActiveSearch {
            AllTasksView(
                tasks: preferredVisibleTasks,
                selectedTaskIDs: selectedTaskIDs,
                doneSectionExpanded: $allTasksDoneSectionExpanded,
                showsWeek: weekSelection,
                onSelect: selectTask,
                onMove: moveTask,
                onMarkDone: markDraggedSelectionDone,
                onDelete: deleteTask,
                onToggle: toggleTask,
                onReorderActive: reorderActiveTask
            )
        } else {
            BoardView(
                tasks: boardTasks,
                doneSectionExpanded: doneSectionExpandedBinding,
                selectedTaskIDs: selectedTaskIDs,
                focusedBlock: $focusedBlock,
                onSelect: selectTask,
                onAdd: addTask,
                onMove: moveTask,
                onMoveToDone: moveTaskToDone,
                onReorderInBlock: reorderTaskInVisibleBoard,
                onDelete: deleteTask,
                onToggle: toggleTask,
                showsListBadge: selection == .all,
                showsWeek: weekSelection
            )
        }
    }

    private var plannerWorkspaceView: some View {
        HStack(alignment: .top, spacing: 0) {
            plannerTaskShelf
                .id(plannerShelfPhaseKey)
                .frame(minWidth: 280, idealWidth: 320, maxWidth: 380, maxHeight: .infinity, alignment: .top)
            Divider()

            WeekCalendarPanelView(displayMode: .week, suggestedTask: hasMultipleSelectedTasks ? nil : selectedTask)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .layoutPriority(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(8)
    }

    private var plannerTaskShelf: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Text("Tasks")
                        .font(.title2.bold())
                    Spacer(minLength: 12)
                    Button {
                        presentPlannerTaskCreationSheet()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.bordered)
                    .help("Create a new task")
                }
                if currentSelectionTaskIDs.count > 1 {
                    selectionActionBar
                }
                if plannerTaskSections.isEmpty {
                    ContentUnavailableView(
                        "No Active Tasks",
                        systemImage: "checkmark.circle",
                        description: Text(store.hasActiveSearch
                            ? "Adjust the search to surface tasks you can drag onto the calendar."
                            : "Add a task, then drag it into the calendar to place a time block.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.top, 28)
                } else {
                    ForEach(plannerTaskSections, id: \.block.id) { section in
                        plannerTaskSection(block: section.block, tasks: section.tasks)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 18)
        }
    }

    private var plannerDefaultNewTaskBlock: TimeBlock {
        selectedTask?.block ?? .today
    }

    private var plannerSortedLists: [TaskList] {
        store.lists.sorted { $0.sortOrder < $1.sortOrder }
    }

    private var plannerTaskSections: [(block: TimeBlock, tasks: [TaskItem])] {
        TimeBlock.allCases.compactMap { block in
            let tasks = plannerVisibleTasks.filter { !$0.isDone && $0.block == block }
            return tasks.isEmpty ? nil : (block, tasks)
        }
    }

    private var plannerTaskCreationSheet: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("New Task")
                    .font(.title3.weight(.semibold))

                Text("Choose a project and time frame. You can schedule the task after creating it.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Title")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                TextField("Task title", text: $plannerTaskDraftTitle)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        createTaskFromPlannerSheet()
                    }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("List")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Picker("List", selection: $plannerTaskDraftListID) {
                    Text("Unassigned")
                        .tag(nil as UUID?)

                    ForEach(plannerSortedLists) { list in
                        Label(list.name, systemImage: list.icon)
                            .tag(Optional(list.id))
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Lane")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Picker("Lane", selection: $plannerTaskDraftBlock) {
                    ForEach(TimeBlock.allCases) { block in
                        Text(block.label)
                            .tag(block)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            HStack {
                Spacer(minLength: 0)

                Button("Cancel") {
                    showingPlannerTaskCreationSheet = false
                }
                .keyboardShortcut(.cancelAction)

                Button("Create Task") {
                    createTaskFromPlannerSheet()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(plannerTaskDraftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private func plannerTaskSection(block: TimeBlock, tasks: [TaskItem]) -> some View {
        let isCollapsible = block == .thisWeek || block == .backlog
        let isCollapsed = switch block {
        case .today:
            false
        case .thisWeek:
            plannerThisWeekCollapsed
        case .backlog:
            plannerBacklogCollapsed
        }

        return VStack(alignment: .leading, spacing: 10) {
            Button {
                guard isCollapsible else { return }
                withAnimation(.easeInOut(duration: 0.18)) {
                    switch block {
                    case .today:
                        break
                    case .thisWeek:
                        plannerThisWeekCollapsed.toggle()
                    case .backlog:
                        plannerBacklogCollapsed.toggle()
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: block.icon).foregroundStyle(block.tint)
                    Text(block.label).font(.headline)

                    Text("\(tasks.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(Color.secondary.opacity(0.10))
                        )

                    if isCollapsible {
                        Spacer(minLength: 8)

                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(isCollapsible)

            if !isCollapsed {
                VStack(spacing: 8) {
                    ForEach(tasks) { task in
                        plannerTaskRow(task)
                    }
                }
            }
        }
    }

    private func plannerTaskRow(_ task: TaskItem) -> some View {
        TaskCardView(
            task: task,
            context: .planner,
            isSelected: selectedTaskIDs.contains(task.id),
            onToggle: { toggleTask(task) },
            onMove: { moveTask(id: task.id, to: $0) },
            onDelete: { deleteTask(task) }
        )
        .onTapGesture(count: 2) {
            workspaceModeSelection.wrappedValue = .workspace
            openWorkspaceTask(task)
        }
        .onTapGesture {
            let extendingRange = NSEvent.modifierFlags.contains(.shift)
            selectTask(task, extendingRange: extendingRange)
        }
        .draggable(TaskItemTransfer(id: task.id))
    }

    private var selectionActionBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                selectionCount
                Spacer()
                selectionActions
            }
            VStack(alignment: .leading, spacing: 8) {
                selectionCount
                selectionActions
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }

    private var selectionCount: some View {
        Text("\(currentSelectionTaskIDs.count) selected")
            .font(.headline)
            .fixedSize()
    }

    @ViewBuilder
    private var selectionActions: some View {
        Button(action: markSelectedTasksDone) {
            Label("Done", systemImage: "checkmark")
        }
        .disabled(!canMarkSelectedTasksDone)
        Button(role: .destructive, action: deleteSelectedTasks) {
            Label("Delete", systemImage: "trash")
        }
    }

    private var hasDetailContent: Bool {
        selectedTask != nil || hasMultipleSelectedTasks
    }

    @ViewBuilder
    private var detailPanel: some View {
        if hasMultipleSelectedTasks {
            multiSelectionDetailView
        } else if let task = selectedTask {
            TaskDetailView(
                task: task,
                onToggle: toggleTask,
                onDelete: deleteTask
            )
            .id(task.id)
        }
    }

    private var inlineContentWithDetail: some View {
        GeometryReader { proxy in
            let week = weekSelection.wrappedValue
            let layout = BoardLayout.inspector(availableWidth: proxy.size.width, showsWeek: week)
            let presented = week || hasDetailContent
            ZStack(alignment: .trailing) {
                contentColumn
                    .padding(.trailing, presented ? layout.reservedWidth : 0)
                    .accessibilityHidden(presented && layout.reservedWidth == 0)

                if presented {
                    if case .overlay = layout {
                        Color.clear.contentShape(Rectangle())
                            .onTapGesture(perform: closeInspector)
                    }
                    inspector
                        .frame(width: layout.width)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .background(.background)
                        .overlay(alignment: .leading) { Rectangle().fill(.separator).frame(width: 1) }
                        .shadow(color: .black.opacity(layout.reservedWidth == 0 ? 0.1 : 0), radius: 16, x: -4)
                }
            }
        }
    }

    private var inspector: some View {
        VStack(spacing: 0) {
            HStack {
                if weekSelection.wrappedValue {
                    Label("Week", systemImage: "calendar")
                } else if hasMultipleSelectedTasks {
                    Label("Selection", systemImage: "square.stack")
                } else if let task = selectedTask {
                    Image(systemName: task.block.icon).foregroundStyle(task.block.tint)
                    Text(task.block.label)
                }
                Spacer()
                Button(action: closeInspector) {
                    Image(systemName: "xmark")
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close panel")
                .help("Close panel")
            }
            .font(.body.weight(.medium))
            .padding(.horizontal, 20)
            .frame(height: 52)
            Divider()
            if weekSelection.wrappedValue {
                WeekCalendarPanelView(displayMode: .upcomingWeek)
            } else {
                detailPanel
            }
        }
    }

    private func closeInspector() {
        if showsWeek {
            showsWeek = false
        } else {
            selectedTaskID = nil
            selectedTaskIDs.removeAll()
            selectionAnchorTaskID = nil
        }
    }

    private var workspaceView: some View {
        WorkspaceView(
            session: workspace,
            selection: $selection,
            tasks: currentVisibleTasks,
            selectedTask: selectedTask,
            selectedIDs: selectedTaskIDs,
            onSelect: selectTask,
            onOpen: openWorkspaceTask,
            onToggle: toggleTask,
            onDelete: deleteTask,
            onMove: planWorkspaceTasks,
            onSchedule: { workspaceModeSelection.wrappedValue = .planner },
            multipleSelection: { multiSelectionDetailView }
        )
    }

    private func openWorkspaceTask(_ task: TaskItem) {
        searchPresented = false
        store.searchText = ""
        if selectedList == nil || selectedList?.id != task.list?.id {
            selection = .all
            workspace.page = .page(for: task.workspaceGroup)
        }
        workspace.reveal(task)
        setSingleSelection(task.id)
    }

    private func planWorkspaceTasks(_ ids: Set<UUID>, in group: WorkspaceGroup, before target: UUID?) {
        guard !ids.isEmpty, !ids.contains(where: { $0 == target }) else { return }
        clearManagedCalendarBlocksForTasksMovingAcrossLanes(Array(ids), to: group.block)
        store.planTasks(ids, in: group, before: target)
        workspace.collapsed.remove(group)
    }

    private var viewPicker: some View {
        Picker("View", selection: workspaceModeSelection) {
            ForEach(WorkspaceMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .fixedSize()
        .help("Switch between Workspace, Kanban and Planner")
    }

    private var splitView: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(
                selection: $selection,
                workspaceMode: activeWorkspaceMode,
                session: workspace,
                move: { taskID, group in
                    planWorkspaceTasks(Set(draggedSelectionTaskIDs(for: taskID)), in: group, before: nil)
                }
            )
        } detail: {
            switch activeWorkspaceMode {
            case .workspace:
                workspaceView
            case .board:
                inlineContentWithDetail
            case .planner:
                GeometryReader { proxy in
                    plannerWorkspaceView
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .navigationTitle(activeWorkspaceMode == .workspace ? "today.md" : boardTitle)
        .modifier(WorkspaceSearch(store: store, presented: $searchPresented))
        .onGeometryChange(for: Bool.self) { $0.size.width < BoardLayout.minimumWindowWithSidebar } action: { narrow in
            windowIsNarrow = narrow
            columnVisibility = narrow || workspace.writing ? .detailOnly : .all
        }
    }

    private var windowContent: some View {
        splitView
        .toolbar {
            ToolbarItem(placement: .principal) { viewPicker }

            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: undoController.undo) {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                Button(action: undoController.redo) {
                    Label("Redo", systemImage: "arrow.uturn.forward")
                }
            }
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: openShortcutCheatsheet) {
                    Label("Keyboard Shortcuts", systemImage: "command")
                }
                .help("Keyboard Shortcuts (⌘/)")
                SettingsLink { Label("Settings", systemImage: "gearshape") }
            }
        }
        .focusedSceneValue(\.workspaceCommandActions, workspaceCommandActions)
        .onCommand(#selector(NSText.selectAll(_:)), perform: performSelectAllCommand)
        .onDeleteCommand(perform: performDeleteCommand)
        .sheet(isPresented: $showingCalendarDestinationDialog) {
            calendarDestinationSheet
        }
        .sheet(isPresented: $showingPlannerTaskCreationSheet) {
            plannerTaskCreationSheet
        }
        .sheet(isPresented: $presentationState.showingKeyboardShortcuts) {
            shortcutsSheetView
        }
        .sheet(isPresented: $purchaseManager.isPaywallPresented) {
            TodayMdProView(presentation: .sheet)
                .environmentObject(purchaseManager)
        }
        .alert(item: $transferAlert) { alert in
            Alert(
                title: Text(alert.title),
                message: Text(alert.message)
            )
        }
        .alert("Sync Conflict", isPresented: syncConflictIsPresented, presenting: syncService.conflict) { _ in
            Button("Use Cloud Version") {
                syncService.resolveConflict(.useRemote)
            }

            Button("Keep This Mac's Version") {
                syncService.resolveConflict(.keepLocal)
            }
        } message: { conflict in
            Text(syncConflictMessage(conflict))
        }
    }

    var body: some View {
        windowContent
        .onAppear {
            Task {
                await purchaseManager.prepare()
            }
            store.configureMarkdownArchiveSyncHandler {
                writeMarkdownArchive()
            }
            syncSelectedTask()
            syncScheduledTasksIntoToday()
            syncMarkdownArchive()
            presentCalendarDestinationSelectionIfNeeded()
        }
        .onChange(of: store.searchText) { _, _ in
            if store.hasActiveSearch {
                workspace.writing = false
                let results = preferredVisibleTasks
                allTasksDoneSectionExpanded = !results.isEmpty && results.allSatisfy(\.isDone)
            }
            syncSelectedTask()
        }
        .onChange(of: selection, initial: true) { _, _ in
            workspace.writing = false
            syncSelectedTask()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            handleApplicationDidBecomeActive()
        }
        .onChange(of: store.dataRevision, initial: true) { _, _ in
            validateSelection()
            syncSelectedTask()
        }
        .onChange(of: calendarService.refreshRevision, initial: true) { _, _ in
            if writableCalendars.isEmpty { showingCalendarDestinationDialog = false }
            syncScheduledTasksIntoToday()
            presentCalendarDestinationSelectionIfNeeded()
        }
        .onChange(of: calendarService.authorizationStatus, initial: true) { oldValue, newValue in
            if !oldValue.canReadEvents && newValue.canReadEvents {
                shouldPromptForCalendarDestinationAfterConnect = true
            }
            presentCalendarDestinationSelectionIfNeeded()
        }
        .onChange(of: presentationState.taskNavigationRequest) { _, request in
            guard let request else { return }
            openTaskFromMenuBar(request.taskID)
        }
        .onChange(of: workspace.writing) { _, writing in
            if writing {
                visibilityBeforeWriting = columnVisibility
                columnVisibility = .detailOnly
            } else if let previous = visibilityBeforeWriting {
                columnVisibility = windowIsNarrow ? .detailOnly : previous
                visibilityBeforeWriting = nil
            }
        }
        .onChange(of: workspace.page) { _, _ in
            workspace.writing = false
            syncSelectedTask()
        }
        .onChange(of: workspaceMode) { old, mode in
            if mode == .workspace, selection == .all, let task = selectedTask, !store.hasActiveSearch {
                workspace.page = .page(for: task.workspaceGroup)
                workspace.reveal(task)
            }
            if old == .workspace, mode == .board {
                selectedTaskID = nil
                selectedTaskIDs.removeAll()
                selectionAnchorTaskID = nil
            }
            showsWeek = false
            workspace.writing = false
            workspace.focus = nil
            syncSelectedTask()
        }
        .onChange(of: purchaseManager.accessState) { _, accessState in
            if accessState == .pro {
                syncMarkdownArchive()
                presentCalendarDestinationSelectionIfNeeded()
            }

            if accessState == .free, workspaceMode == .planner {
                workspaceModeRawValue = WorkspaceMode.workspace.rawValue
            }

            if accessState == .free { showsWeek = false }
        }
    }

    private func openTaskFromMenuBar(_ taskID: UUID) {
        guard let task = store.task(id: taskID) else { return }

        if activeWorkspaceMode != .board {
            workspaceModeSelection.wrappedValue = .workspace
            openWorkspaceTask(task)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        showsWeek = false
        store.searchText = ""
        selection = .all
        allTasksDoneSectionExpanded = false
        focusedBlock = task.block
        setSingleSelection(task.id, focusedBlock: task.block)
        NSApp.activate(ignoringOtherApps: true)
    }

    private var boardTitle: String {
        if store.hasActiveSearch {
            return "Search Results"
        }

        switch selection {
        case .all:
            return "All Tasks"
        case .list(let id):
            return store.list(id: id)?.name ?? "Tasks"
        }
    }

    private func addTask(title: String, block: TimeBlock) {
        guard purchaseManager.authorizeTaskCreation(
            currentListCount: store.lists.count,
            currentTaskCount: store.allTasks.count
        ) else { return }

        let task: TaskItem?

        switch selection {
        case .all:
            task = store.addUnassignedTask(title: title, block: block)
        case .list(let listID):
            task = store.addTask(title: title, block: block, listID: listID)
        }

        guard let task else { return }
        showsWeek = false
        setSingleSelection(task.id, focusedBlock: block)
    }

    private func createTaskInFocusedLane() {
        guard let block = effectiveFocusedBlock else { return }
        addTask(title: "New Task", block: block)
    }

    private func selectAllTasksInCurrentContext() {
        if isBoardLayoutActive {
            selectAllTasksInFocusedLane()
        } else {
            selectAllVisibleTasks()
        }
    }

    private func selectAllTasksInFocusedLane() {
        guard let block = effectiveFocusedBlock else { return }
        let laneTaskIDs = orderedTaskIDsForLane(block)
        guard !laneTaskIDs.isEmpty else { return }

        selectedTaskIDs = Set(laneTaskIDs)

        if let selectedTaskID, selectedTaskIDs.contains(selectedTaskID) {
            self.selectedTaskID = selectedTaskID
        } else {
            self.selectedTaskID = laneTaskIDs.first
        }

        selectionAnchorTaskID = self.selectedTaskID
        focusedBlock = block
    }

    private func selectAllVisibleTasks() {
        let visibleTaskIDs = visibleFlatTasks.map(\.id)
        guard !visibleTaskIDs.isEmpty else { return }

        selectedTaskIDs = Set(visibleTaskIDs)

        if let selectedTaskID, selectedTaskIDs.contains(selectedTaskID) {
            self.selectedTaskID = selectedTaskID
        } else {
            self.selectedTaskID = visibleTaskIDs.first
        }

        selectionAnchorTaskID = self.selectedTaskID
    }

    private func setSingleSelection(_ taskID: UUID, focusedBlock: TimeBlock? = nil) {
        selectedTaskID = taskID
        selectedTaskIDs = [taskID]
        selectionAnchorTaskID = taskID

        if let focusedBlock {
            self.focusedBlock = focusedBlock
        }
    }

    private func selectTask(_ task: TaskItem, extendingRange: Bool) {
        // A gesture on a card does not automatically resign the search or notes editor.
        if isEditingText { NSApp.keyWindow?.makeFirstResponder(nil) }
        if isBoardLayoutActive && isTaskVisibleOnCurrentBoard(task) {
            selectTask(task.id, in: orderedTaskIDsForLane(task.block), focusedBlock: task.block, extendingRange: extendingRange)
        } else {
            selectTask(task.id, in: visibleFlatTasks.map(\.id), extendingRange: extendingRange)
        }
    }

    private func selectTask(_ taskID: UUID, in orderedIDs: [UUID], focusedBlock: TimeBlock? = nil, extendingRange: Bool) {
        if let focusedBlock {
            self.focusedBlock = focusedBlock
        }

        guard extendingRange,
              let anchorID = selectionAnchorTaskID ?? selectedTaskID,
              let anchorIndex = orderedIDs.firstIndex(of: anchorID),
              let selectedIndex = orderedIDs.firstIndex(of: taskID)
        else {
            setSingleSelection(taskID, focusedBlock: focusedBlock)
            return
        }

        let lowerBound = min(anchorIndex, selectedIndex)
        let upperBound = max(anchorIndex, selectedIndex)
        selectedTaskIDs = Set(orderedIDs[lowerBound...upperBound])
        selectedTaskID = taskID
    }

    private func moveTask(id: UUID, to block: TimeBlock) {
        let taskIDs = draggedSelectionTaskIDs(for: id)
        clearManagedCalendarBlocksForTasksMovingAcrossLanes(taskIDs, to: block)

        if taskIDs.count == 1, let taskID = taskIDs.first {
            store.moveTask(id: taskID, to: block, markDone: false)
        } else {
            store.moveTasks(ids: taskIDs, to: block, markDone: false)
        }

        if taskIDs.contains(where: { selectedTaskIDs.contains($0) }) {
            focusedBlock = block
        }
    }

    private func moveTaskToDone(id: UUID, in block: TimeBlock) {
        let taskIDs = draggedSelectionTaskIDs(for: id)
        if taskIDs.count == 1, let taskID = taskIDs.first {
            store.moveTask(id: taskID, to: block, markDone: true)
        } else {
            store.moveTasks(ids: taskIDs, to: block, markDone: true)
        }

        if taskIDs.contains(where: { selectedTaskIDs.contains($0) }) {
            focusedBlock = block
        }
    }

    private func clearManagedCalendarBlocksForTasksMovingAcrossLanes(_ taskIDs: [UUID], to targetBlock: TimeBlock) {
        let scheduledTaskIDs = Set(taskIDs.compactMap { taskID -> UUID? in
            guard let task = store.task(id: taskID),
                  task.isScheduled,
                  task.block != targetBlock else {
                return nil
            }

            return taskID
        })

        guard !scheduledTaskIDs.isEmpty else { return }
        try? calendarService.deleteManagedBlocks(forTaskIDs: scheduledTaskIDs)
    }

    private func deleteTask(_ task: TaskItem) {
        let selectedIDs = currentSelectionTaskIDs
        if selectedIDs.count > 1, selectedIDs.contains(task.id) {
            deleteSelectedTasks()
            return
        }

        deleteTask(id: task.id)
    }

    private func deleteTask(id: UUID) {
        selectedTaskIDs.remove(id)
        if selectedTaskID == id {
            selectedTaskID = nil
        }
        if selectionAnchorTaskID == id {
            selectionAnchorTaskID = nil
        }
        store.deleteTask(id: id)
    }

    private func deleteSelectedTasks() {
        let taskIDs = orderedSelectedTaskIDs

        guard !taskIDs.isEmpty else {
            if let selectedTaskID {
                deleteTask(id: selectedTaskID)
            }
            return
        }

        selectedTaskIDs.removeAll()
        if let selectedTaskID, taskIDs.contains(selectedTaskID) {
            self.selectedTaskID = nil
        }
        if let selectionAnchorTaskID, taskIDs.contains(selectionAnchorTaskID) {
            self.selectionAnchorTaskID = nil
        }

        if taskIDs.count == 1, let taskID = taskIDs.first {
            store.deleteTask(id: taskID)
        } else {
            store.deleteTasks(ids: taskIDs)
        }
    }

    private func toggleTask(_ task: TaskItem) {
        toggleTask(id: task.id)
    }

    private func toggleTask(id: UUID) {
        store.toggleTask(id: id)
    }

    private func markDraggedSelectionDone(id: UUID) {
        let taskIDs = draggedSelectionTaskIDs(for: id).filter { taskID in
            store.task(id: taskID)?.isDone == false
        }

        guard !taskIDs.isEmpty else { return }

        if taskIDs.count == 1, let taskID = taskIDs.first {
            store.setTaskCompletion(id: taskID, isDone: true)
        } else {
            store.setTasksCompletion(ids: taskIDs, isDone: true)
        }
    }

    private func markSelectedTasksDone() {
        let taskIDs = currentSelectionTaskIDs.filter { taskID in
            store.task(id: taskID)?.isDone == false
        }

        guard !taskIDs.isEmpty else { return }

        if taskIDs.count == 1, let taskID = taskIDs.first {
            store.setTaskCompletion(id: taskID, isDone: true)
        } else {
            store.setTasksCompletion(ids: taskIDs, isDone: true)
        }
    }

    private func draggedSelectionTaskIDs(for draggedTaskID: UUID) -> [UUID] {
        let selectedTaskIDs = currentSelectionTaskIDs
        guard selectedTaskIDs.count > 1, selectedTaskIDs.contains(draggedTaskID) else {
            return [draggedTaskID]
        }

        return selectedTaskIDs
    }

    private var multiSelectionDetailView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                selectionActionBar

                VStack(alignment: .leading, spacing: 12) {
                    Text("Selected Tasks")
                        .font(.headline)

                    ForEach(orderedSelectedTasks) { task in
                        multiSelectionTaskRow(task)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
    }

    private func multiSelectionTaskRow(_ task: TaskItem) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(task.isDone ? .green : .secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text(task.title.isEmpty ? "Untitled" : task.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .strikethrough(task.isDone)

                HStack(spacing: 10) {
                    if let list = task.list {
                        Label(list.name, systemImage: list.icon)
                            .font(.caption)
                            .foregroundStyle(list.listColor.color)
                    }

                    Label(task.block.label, systemImage: task.block.icon)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.82))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color(nsColor: .separatorColor).opacity(0.16), lineWidth: 1)
        )
    }

    private func reorderActiveTask(_ draggedID: UUID, _ beforeID: UUID?) {
        store.reorderAllActiveTask(draggedID, before: beforeID)
    }

    private func reorderTaskInVisibleBoard(_ draggedID: UUID, _ block: TimeBlock, _ beforeID: UUID?) {
        if case .list = selection {
            reorderTaskInCurrentListBlock(draggedID, block, beforeID)
        } else {
            clearManagedCalendarBlocksForTasksMovingAcrossLanes([draggedID], to: block)
            store.moveActiveTaskOnBoard(draggedID, to: block, before: beforeID)
        }
    }

    private func reorderTaskInCurrentListBlock(_ draggedID: UUID, _ block: TimeBlock, _ beforeID: UUID?) {
        guard case .list(let listID) = selection else { return }
        clearManagedCalendarBlocksForTasksMovingAcrossLanes([draggedID], to: block)
        store.reorderTaskInListBlock(listID: listID, draggedID: draggedID, block: block, before: beforeID)
    }

    private func isTaskVisibleOnCurrentBoard(_ task: TaskItem) -> Bool {
        switch selection {
        case .all:
            return true
        case .list(let listID):
            return task.list?.id == listID
        }
    }

    private func isDoneSectionExpanded(for block: TimeBlock) -> Bool {
        expandedDoneBlocks.contains(block)
    }

    private func doneSectionExpandedBinding(for block: TimeBlock) -> Binding<Bool> {
        Binding(
            get: { isDoneSectionExpanded(for: block) },
            set: { isExpanded in
                if isExpanded {
                    expandedDoneBlocks.insert(block)
                } else {
                    expandedDoneBlocks.remove(block)
                }
            }
        )
    }
}

private struct TransferAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}
