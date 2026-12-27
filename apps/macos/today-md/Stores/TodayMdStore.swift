import Foundation
import Observation

@MainActor
@Observable
final class TodayMdStore {
    private final class DeferredPersistenceGate: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        var isCancelled: Bool {
            lock.withLock { cancelled }
        }

        func cancel() {
            lock.withLock {
                cancelled = true
            }
        }
    }

    private enum PersistenceMode {
        case immediate
        case deferred
    }

    private static let deferredPersistenceDelay: DispatchTimeInterval = .milliseconds(150)

    private let database: TodayMdDatabase
    private(set) var lists: [TaskList] = []
    private(set) var unassignedTasks: [TaskItem] = []
    private(set) var dataRevision = 0
    private(set) var persistedSearchIDs: [UUID] = []
    var searchText = "" {
        didSet { refreshSearch() }
    }

    @ObservationIgnored
    private var undoManager: UndoManager?

    @ObservationIgnored
    private var syncHandler: (() -> Void)?

    @ObservationIgnored
    private var localChangeHandler: (() -> Void)?

    @ObservationIgnored
    private var markdownArchiveSyncHandler: (() -> Void)?

    @ObservationIgnored
    private let persistenceQueue = DispatchQueue(label: "com.todaymd.persistence", qos: .utility)

    @ObservationIgnored
    private var pendingPersistWorkItem: DispatchWorkItem?

    @ObservationIgnored
    private var pendingPersistGate: DeferredPersistenceGate?

    @ObservationIgnored
    private var pendingPersistToken = 0

    @ObservationIgnored
    private var hasPendingSyncNotification = false

    init(
        databaseURL: URL? = nil,
        shouldSeedShowcaseData: Bool = true,
        shouldResetShowcaseData: Bool = false
    ) {
        do {
            database = try TodayMdDatabase(url: databaseURL ?? Self.defaultDatabaseURL())

            if shouldResetShowcaseData {
                loadShowcaseData()
                return
            }

            let archive = try database.loadArchive()
            if applyArchive(archive) {
                persist()
            }

            if allTasks.isEmpty {
                if shouldSeedShowcaseData {
                    loadShowcaseData()
                } else {
                    refreshSearch()
                }
            } else {
                refreshSearch()
            }
        } catch {
            fatalError("Failed to initialize store: \(error.localizedDescription)")
        }
    }

    var allTasks: [TaskItem] {
        (lists.flatMap(\.items) + unassignedTasks)
            .sorted(by: taskSort)
    }

    var hasActiveSearch: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isEmpty: Bool {
        allTasks.isEmpty
    }

    func configureUndoManager(_ manager: UndoManager) {
        undoManager = manager
    }

    func configureSyncHandler(onLocalChange: @escaping () -> Void, onPersist: @escaping () -> Void) {
        localChangeHandler = onLocalChange
        syncHandler = onPersist
    }

    func configureMarkdownArchiveSyncHandler(_ handler: @escaping () -> Void) {
        markdownArchiveSyncHandler = handler
    }

    func list(id: UUID) -> TaskList? {
        lists.first(where: { $0.id == id })
    }

    func task(id: UUID) -> TaskItem? {
        allTasks.first(where: { $0.id == id })
    }

    func filteredTasks(_ tasks: [TaskItem]) -> [TaskItem] {
        guard hasActiveSearch else { return tasks }
        let matchingIDs = Set(persistedSearchIDs)
        return tasks.filter { matchingIDs.contains($0.id) }
    }

    func rankedTasks(_ tasks: [TaskItem]) -> [TaskItem] {
        guard hasActiveSearch else { return tasks }
        let tasksByID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        return persistedSearchIDs.compactMap { tasksByID[$0] }
    }

    func addList(name: String, icon: String, color: ListColor) -> TaskList {
        let list = TaskList(name: name, icon: icon, color: color, sortOrder: lists.count)
        performMutation(actionName: "Add List") {
            lists.append(list)
        }
        return list
    }

    func updateList(id: UUID, name: String, icon: String, color: ListColor) {
        guard let list = list(id: id) else { return }
        performMutation(actionName: "Edit List") {
            list.name = name
            list.icon = icon
            list.listColor = color
        }
    }

    func deleteList(id: UUID) {
        guard let index = lists.firstIndex(where: { $0.id == id }) else { return }
        performMutation(actionName: "Delete List") {
            lists.remove(at: index)
            normalizeListSortOrder()
        }
    }

    func addTask(title: String, block: TimeBlock, listID: UUID) -> TaskItem? {
        guard let list = list(id: listID) else { return nil }
        let task = TaskItem(title: title, block: block, sortOrder: 0)
        task.list = list

        performMutation(actionName: "Add Task") {
            shiftSortOrderForNewTask(atTopOf: list, in: block)
            list.items.append(task)
        }

        return task
    }

    func addUnassignedTask(title: String, block: TimeBlock) -> TaskItem {
        let task = TaskItem(title: title, block: block, sortOrder: 0)

        performMutation(actionName: "Add Task") {
            shiftSortOrderForNewTask(atTopOf: nil, in: block)
            unassignedTasks.append(task)
        }

        return task
    }

    func quickAddTask(title: String, to block: TimeBlock = .today, listID: UUID? = nil) -> TaskItem? {
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedTitle.isEmpty else { return nil }

        if let listID {
            return addTask(title: normalizedTitle, block: block, listID: listID)
        }

        return addUnassignedTask(title: normalizedTitle, block: block)
    }

    /// Capture a paste as one edit. Validate every destination before changing any list.
    func capture(_ drafts: [WorkspaceCapture]) -> [TaskItem] {
        guard !drafts.isEmpty, drafts.allSatisfy({ draft in
            !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && (draft.listID == nil || draft.listID.flatMap(list(id:)) != nil)
        }) else { return [] }
        var added: [TaskItem] = []
        performMutation(actionName: drafts.count == 1 ? "Add Task" : "Add Tasks") {
            var order = (allTasks.map(\.sortOrder).max() ?? -1) + 1
            for draft in drafts {
                let task = TaskItem(
                    title: draft.title,
                    block: draft.group.block,
                    sortOrder: order,
                    plan: TaskPlan(placement: draft.group.placement, estimateMinutes: draft.minutes,
                                   sourceTaskID: draft.sourceTaskID)
                )
                if let list = draft.listID.flatMap(list(id:)) {
                    task.list = list
                    list.items.append(task)
                } else {
                    unassignedTasks.append(task)
                }
                added.append(task)
                order += 1
            }
        }
        return added
    }

    func setEstimate(id: UUID, minutes: Int?) {
        guard let task = task(id: id), task.plan.estimateMinutes != minutes else { return }
        if let minutes, !(1...1440).contains(minutes) { return }
        performMutation(actionName: "Set Estimate") { task.plan.estimateMinutes = minutes }
    }

    func planTasks(_ ids: Set<UUID>, in group: WorkspaceGroup, before target: UUID? = nil) {
        let ordered = allTasks
        let moving = ordered.filter { ids.contains($0.id) }
        guard !moving.isEmpty, !moving.contains(where: { $0.id == target }) else { return }
        var remaining = ordered.filter { !ids.contains($0.id) }
        let index = remaining.firstIndex { $0.id == target } ?? remaining.endIndex
        remaining.insert(contentsOf: moving, at: index)
        performMutation(actionName: "Plan Tasks", persistenceMode: .deferred) {
            for task in moving {
                if task.block != group.block {
                    task.block = group.block
                    task.schedulingState = .unscheduled
                }
                task.plan.placement = group.placement
            }
            applyGlobalSortOrder(remaining)
        }
    }

    func assignTask(id: UUID, toListID listID: UUID?) {
        guard let task = task(id: id) else { return }

        let sourceList = task.list
        let sourceListID = sourceList?.id
        guard sourceListID != listID else { return }

        let destinationList = listID.flatMap(list(id:))
        guard listID == nil || destinationList != nil else { return }

        let actionName: String
        if listID == nil {
            actionName = "Remove Task from List"
        } else if sourceList == nil {
            actionName = "Assign Task to List"
        } else {
            actionName = "Move Task to List"
        }

        performMutation(actionName: actionName) {
            let preservedSortOrder = task.sortOrder

            if let sourceList {
                sourceList.items.removeAll { $0.id == id }
            } else {
                unassignedTasks.removeAll { $0.id == id }
            }

            task.list = destinationList
            insertTask(task, into: destinationList, in: task.block, preferredSortOrder: preservedSortOrder)
        }
    }

    func moveTask(
        id: UUID,
        to block: TimeBlock,
        markDone: Bool? = nil,
        preserveSchedulingState: Bool = false
    ) {
        guard let task = task(id: id) else { return }
        let previousBlock = task.block
        let nextDoneState = markDone ?? task.isDone
        guard previousBlock != block || task.isDone != nextDoneState else { return }

        performMutation(actionName: "Move Task", persistenceMode: .deferred) {
            task.block = block
            task.isDone = nextDoneState
            if previousBlock != block, !preserveSchedulingState {
                task.schedulingState = .unscheduled
            }
            task.sortOrder = nextSortOrder(for: task.list, in: block)

            if previousBlock != block {
                normalizeSortOrder(for: task.list, in: previousBlock)
            }

            normalizeSortOrder(for: task.list, in: block)
        }
    }

    func moveTasks(
        ids: [UUID],
        to block: TimeBlock,
        markDone: Bool? = nil,
        preserveSchedulingState: Bool = false
    ) {
        let uniqueIDs = Set(ids)
        guard !uniqueIDs.isEmpty else { return }

        let tasksToMove = allTasks.filter { task in
            guard uniqueIDs.contains(task.id) else { return false }
            let nextDoneState = markDone ?? task.isDone
            return task.block != block || task.isDone != nextDoneState
        }
        guard !tasksToMove.isEmpty else { return }

        struct SortScope: Hashable {
            let listID: UUID?
            let block: TimeBlock
        }

        let affectedScopes = Set(
            tasksToMove.flatMap { task -> [SortScope] in
                let listID = task.list?.id
                return [
                    SortScope(listID: listID, block: task.block),
                    SortScope(listID: listID, block: block)
                ]
            }
        )

        performMutation(
            actionName: tasksToMove.count == 1 ? "Move Task" : "Move Tasks",
            persistenceMode: .deferred
        ) {
            for task in tasksToMove {
                let previousBlock = task.block
                task.block = block
                task.isDone = markDone ?? task.isDone
                if previousBlock != block, !preserveSchedulingState {
                    task.schedulingState = .unscheduled
                }
                task.sortOrder = nextSortOrder(for: task.list, in: block)
            }

            for scope in affectedScopes {
                normalizeSortOrder(for: scope.listID.flatMap(list(id:)), in: scope.block)
            }
        }
    }

    func promoteScheduledTasksToToday(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }

        let taskIDsToPromote = allTasks
            .filter { ids.contains($0.id) && !$0.isDone && $0.block != .today }
            .map(\.id)

        guard !taskIDsToPromote.isEmpty else { return }
        moveTasks(ids: taskIDsToPromote, to: .today, markDone: false, preserveSchedulingState: true)
    }

    func setTaskSchedulingState(id: UUID, isScheduled: Bool) {
        guard let task = task(id: id) else { return }

        let targetState: TaskSchedulingState = isScheduled ? .scheduled : .unscheduled
        guard task.schedulingState != targetState else { return }

        performMutation(
            actionName: isScheduled ? "Schedule Task" : "Unschedule Task",
            persistenceMode: .deferred
        ) {
            task.schedulingState = targetState
        }
    }

    func syncTaskBlockWithScheduledDate(
        id: UUID,
        scheduledDate: Date,
        calendar: Calendar = .current,
        referenceDate: Date = Date()
    ) {
        guard let task = task(id: id) else { return }

        let targetBlock: TimeBlock
        let referenceStartOfDay = calendar.startOfDay(for: referenceDate)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: referenceStartOfDay)
        let currentWeek = calendar.mondayBasedWeekInterval(containing: referenceDate)

        if calendar.isDate(scheduledDate, inSameDayAs: referenceStartOfDay) {
            targetBlock = .today
        } else if let tomorrow, calendar.isDate(scheduledDate, inSameDayAs: tomorrow) {
            targetBlock = .thisWeek
        } else if scheduledDate >= currentWeek.start, scheduledDate < currentWeek.end {
            targetBlock = .thisWeek
        } else {
            targetBlock = .backlog
        }

        let previousBlock = task.block
        let shouldUpdateBlock = previousBlock != targetBlock
        let shouldUpdateSchedulingState = !task.isScheduled

        guard shouldUpdateBlock || shouldUpdateSchedulingState else { return }

        performMutation(actionName: "Schedule Task", persistenceMode: .deferred) {
            task.schedulingState = .scheduled

            guard shouldUpdateBlock else { return }

            task.block = targetBlock
            task.sortOrder = nextSortOrder(for: task.list, in: targetBlock)
            normalizeSortOrder(for: task.list, in: previousBlock)
        }
    }

    func deleteTask(id: UUID) {
        deleteTasks(ids: [id])
    }

    func deleteTasks(ids: [UUID]) {
        let uniqueIDs = Set(ids)
        guard !uniqueIDs.isEmpty else { return }
        let affected = allTasks.filter { uniqueIDs.contains($0.id) }
        guard !affected.isEmpty else { return }

        performMutation(actionName: affected.count == 1 ? "Delete Task" : "Delete Tasks") {
            for list in lists {
                list.items.removeAll { uniqueIDs.contains($0.id) }
            }
            unassignedTasks.removeAll { uniqueIDs.contains($0.id) }
        }
    }

    func setTaskCompletion(id: UUID, isDone: Bool) {
        setTasksCompletion(ids: [id], isDone: isDone)
    }

    func setTasksCompletion(ids: [UUID], isDone: Bool) {
        let uniqueIDs = Set(ids)
        guard !uniqueIDs.isEmpty else { return }
        let tasksToUpdate = allTasks.filter { uniqueIDs.contains($0.id) && $0.isDone != isDone }
        guard !tasksToUpdate.isEmpty else { return }
        let name = tasksToUpdate.count == 1 ? "Task" : "Tasks"
        // Completion changes the displayed section. Keep the order for reopening.
        performMutation(actionName: isDone ? "Complete \(name)" : "Mark \(name) Incomplete") {
            for task in tasksToUpdate { task.isDone = isDone }
        }
    }

    func toggleTask(id: UUID) {
        guard let task = task(id: id) else { return }
        setTaskCompletion(id: id, isDone: !task.isDone)
    }

    func reorderAllActiveTask(_ draggedID: UUID, before beforeID: UUID?) {
        if beforeID == draggedID { return }

        performMutation(actionName: "Reorder Tasks", persistenceMode: .deferred) {
            guard let draggedTask = task(id: draggedID) else { return }

            if draggedTask.isDone {
                draggedTask.isDone = false
            }

            var active = allTasks.filter { !$0.isDone }.sorted(by: taskSort)
            let done = allTasks.filter(\.isDone).sorted(by: taskSort)

            guard let draggedIndex = active.firstIndex(where: { $0.id == draggedID }) else { return }
            let moving = active.remove(at: draggedIndex)

            let insertIndex: Int
            if let beforeID,
               let targetIndex = active.firstIndex(where: { $0.id == beforeID }) {
                insertIndex = targetIndex
            } else {
                insertIndex = active.count
            }

            active.insert(moving, at: insertIndex)
            applyGlobalSortOrder(active + done)
        }
    }

    func moveActiveTaskOnBoard(
        _ draggedID: UUID,
        to block: TimeBlock,
        before beforeID: UUID?,
        preserveSchedulingState: Bool = false
    ) {
        guard let draggedTask = task(id: draggedID) else { return }
        if beforeID == draggedID, draggedTask.block == block, !draggedTask.isDone { return }

        performMutation(actionName: "Move Task", persistenceMode: .deferred) {
            let previousBlock = draggedTask.block

            if draggedTask.block != block {
                draggedTask.block = block
                if !preserveSchedulingState {
                    draggedTask.schedulingState = .unscheduled
                }
            }

            if draggedTask.isDone {
                draggedTask.isDone = false
            }

            var active = allTasks.filter { !$0.isDone }.sorted(by: taskSort)
            let done = allTasks.filter(\.isDone).sorted(by: taskSort)

            guard let draggedIndex = active.firstIndex(where: { $0.id == draggedID }) else { return }
            let moving = active.remove(at: draggedIndex)

            let insertIndex: Int
            if let beforeID,
               let targetIndex = active.firstIndex(where: { $0.id == beforeID }) {
                insertIndex = targetIndex
            } else {
                insertIndex = active.count
            }

            active.insert(moving, at: insertIndex)
            applyGlobalSortOrder(active + done)

            if previousBlock != block {
                normalizeSortOrder(for: draggedTask.list, in: previousBlock)
            }
        }
    }

    func reorderTaskInListBlock(
        listID: UUID,
        draggedID: UUID,
        block: TimeBlock,
        before beforeID: UUID?,
        preserveSchedulingState: Bool = false
    ) {
        if beforeID == draggedID { return }
        guard let list = list(id: listID),
              let draggedTask = list.items.first(where: { $0.id == draggedID })
        else {
            return
        }

        performMutation(actionName: "Move Task", persistenceMode: .deferred) {
            let previousBlock = draggedTask.block

            if draggedTask.block != block {
                draggedTask.block = block
                if !preserveSchedulingState {
                    draggedTask.schedulingState = .unscheduled
                }
                draggedTask.sortOrder = nextSortOrder(for: list, in: block)
            }

            if draggedTask.isDone {
                draggedTask.isDone = false
            }

            var active = list.items
                .filter { $0.block == block && !$0.isDone }
                .sorted { $0.sortOrder < $1.sortOrder }

            guard let draggedIndex = active.firstIndex(where: { $0.id == draggedID }) else { return }
            let moving = active.remove(at: draggedIndex)

            let insertIndex: Int
            if let beforeID,
               let targetIndex = active.firstIndex(where: { $0.id == beforeID }) {
                insertIndex = targetIndex
            } else {
                insertIndex = active.count
            }

            active.insert(moving, at: insertIndex)

            let done = list.items
                .filter { $0.block == block && $0.isDone }
                .sorted { $0.sortOrder < $1.sortOrder }

            applySortOrder(active + done)

            if previousBlock != block {
                normalizeSortOrder(for: list, in: previousBlock)
            }
        }
    }

    func updateTaskTitle(id: UUID, title: String, registersUndo: Bool = false) {
        guard let task = task(id: id), task.title != title else { return }
        performMutation(actionName: "Edit Task", registersUndo: registersUndo) {
            task.title = title
        }
    }

    func updateTaskNote(id: UUID, content: String, registersUndo: Bool = false) {
        guard let task = task(id: id) else { return }
        let normalized = content
        let existingContent = task.note?.content ?? ""
        guard existingContent != normalized else { return }

        performMutation(actionName: "Edit Note", registersUndo: registersUndo) {
            if normalized.isEmpty {
                task.note = nil
            } else if let note = task.note {
                note.content = normalized
                note.lastModified = Date()
            } else {
                task.note = TaskNote(content: normalized)
            }

            task.reconcileSubtasksWithMarkdownChecklist()
        }
    }

    func toggleChecklistItem(taskID: UUID, lineIndex: Int) {
        guard let task = task(id: taskID),
              let item = task.checklistItems.first(where: { $0.lineIndex == lineIndex })
        else {
            return
        }

        let mappedSubtaskID = task.mappedSubtaskID(forChecklistLineIndex: lineIndex)
        let nextCheckedState = !item.isChecked

        performMutation(actionName: nextCheckedState ? "Complete Checklist Item" : "Mark Checklist Item Incomplete") {
            setChecklistItem(in: task, lineIndex: lineIndex, isChecked: nextCheckedState)

            if let mappedSubtaskID,
               let subtask = task.subtasks.first(where: { $0.id == mappedSubtaskID }) {
                subtask.isCompleted = nextCheckedState
            }
        }
    }

    func removeChecklistItem(taskID: UUID, lineIndex: Int) {
        guard let task = task(id: taskID) else { return }
        let mappedSubtaskID = task.mappedSubtaskID(forChecklistLineIndex: lineIndex)

        performMutation(actionName: "Delete Checklist Item") {
            removeChecklistLine(in: task, lineIndex: lineIndex)

            if let mappedSubtaskID {
                task.subtasks.removeAll { $0.id == mappedSubtaskID }
                normalizeSubtaskSortOrder(in: task)
            }
        }
    }

    func addChecklistItem(taskID: UUID, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let task = task(id: taskID) else { return }

        performMutation(actionName: "Add Checklist Item") {
            appendChecklistLine(to: task, title: trimmed)
            task.subtasks.append(
                SubTask(title: trimmed, sortOrder: task.subtasks.count)
            )
        }
    }

    func addSubtask(taskID: UUID, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let task = task(id: taskID) else { return }

        performMutation(actionName: "Add Subtask") {
            task.subtasks.append(
                SubTask(title: trimmed, sortOrder: task.subtasks.count)
            )
            appendChecklistLine(to: task, title: trimmed)
        }
    }

    func toggleSubtask(taskID: UUID, subtaskID: UUID) {
        guard let task = task(id: taskID),
              let subtask = task.subtasks.first(where: { $0.id == subtaskID })
        else {
            return
        }

        let mappedLineIndex = task.mappedChecklistLineIndex(for: subtaskID)
        let nextCompletedState = !subtask.isCompleted

        performMutation(actionName: nextCompletedState ? "Complete Subtask" : "Mark Subtask Incomplete") {
            subtask.isCompleted = nextCompletedState

            if let mappedLineIndex {
                setChecklistItem(in: task, lineIndex: mappedLineIndex, isChecked: nextCompletedState)
            }
        }
    }

    func deleteSubtask(taskID: UUID, subtaskID: UUID) {
        guard let task = task(id: taskID) else { return }
        let mappedLineIndex = task.mappedChecklistLineIndex(for: subtaskID)

        performMutation(actionName: "Delete Subtask") {
            task.subtasks.removeAll { $0.id == subtaskID }

            if let mappedLineIndex {
                removeChecklistLine(in: task, lineIndex: mappedLineIndex)
            }

            normalizeSubtaskSortOrder(in: task)
        }
    }

    func applyImport(_ archive: TodayMdArchive, mode: ImportMode) {
        performMutation(actionName: mode == .merge ? "Import Tasks" : "Replace Tasks") {
            if mode == .replaceExisting {
                let hydrated = archive.instantiate()
                lists = hydrated.lists
                unassignedTasks = hydrated.unassignedTasks
                _ = sanitizeHydratedDataIfNeeded()
                return
            }

            let hydrated = archive.remappedForMerge().instantiate()
            let listSortBase = (lists.map(\.sortOrder).max() ?? -1) + 1
            for (index, list) in hydrated.lists.enumerated() {
                list.sortOrder = listSortBase + index
                lists.append(list)

                for block in TimeBlock.allCases {
                    normalizeSortOrder(for: list, in: block)
                }
            }

            for block in TimeBlock.allCases {
                let importedTasks = hydrated.unassignedTasks
                    .filter { $0.block == block }
                    .sorted(by: taskSort)
                let taskSortBase = nextSortOrder(for: nil, in: block)

                for (index, task) in importedTasks.enumerated() {
                    task.sortOrder = taskSortBase + index
                    unassignedTasks.append(task)
                }
            }

            _ = sanitizeHydratedDataIfNeeded()
        }
    }

    func makeArchive() -> TodayMdArchive {
        makeArchive(
            syncRevisionID: nil,
            syncUpdatedAt: nil,
            syncUpdatedByDeviceID: nil,
            syncVersionVector: nil
        )
    }

    func makeArchive(
        syncRevisionID: String?,
        syncUpdatedAt: Date?,
        syncUpdatedByDeviceID: String?,
        syncVersionVector: [String: Int]? = nil
    ) -> TodayMdArchive {
        TodayMdArchive(
            lists: lists,
            unassignedTasks: unassignedTasks,
            syncRevisionID: syncRevisionID,
            syncUpdatedAt: syncUpdatedAt,
            syncUpdatedByDeviceID: syncUpdatedByDeviceID,
            syncVersionVector: syncVersionVector
        )
    }

    func applyRemoteArchive(_ archive: TodayMdArchive) {
        undoManager?.removeAllActions(withTarget: self)
        applyArchive(archive)
        persist(notifySync: false, notifyMarkdownArchive: false)
    }

    func applyMarkdownArchive(_ archive: TodayMdArchive) {
        undoManager?.removeAllActions(withTarget: self)
        applyArchive(archive)
        persist(notifySync: true, notifyMarkdownArchive: false)
    }

    private func loadShowcaseData() {
        let privateList = TaskList(name: "Private", icon: "person", color: .blue, sortOrder: 0)
        let workList = TaskList(name: "Work", icon: "briefcase", color: .purple, sortOrder: 1)

        lists = [privateList, workList]

        seedPrivateTasks(in: privateList)
        seedWorkTasks(in: workList)
        persist()
        refreshSearch()
        dataRevision += 1
    }

    private func seedPrivateTasks(in list: TaskList) {
        makeTask(
            list: list,
            title: "Book dentist appointment",
            block: .today,
            sortOrder: 0,
            minutes: 15,
            note: """
            Call the clinic and lock in a morning slot.

            - [x] Check insurance card
            - [ ] Call dentist office
            - [ ] Add appointment to calendar
            """
        )

        makeTask(
            list: list,
            title: "Buy groceries for dinner party",
            block: .today,
            sortOrder: 1,
            later: true
        )

        makeTask(
            list: list,
            title: "Plan weekend trip to Hamburg",
            block: .thisWeek,
            sortOrder: 0,
            note: """
            Keep this lightweight and easy to book.

            - [x] Pick travel dates
            - [ ] Compare train options
            - [ ] Reserve hotel near the center
            """
        )

        makeTask(
            list: list,
            title: "Declutter photo library",
            block: .backlog,
            sortOrder: 0
        )
    }

    private func seedWorkTasks(in list: TaskList) {
        makeTask(
            list: list,
            title: "Review onboarding polish PR",
            block: .today,
            sortOrder: 0,
            minutes: 45,
            note: """
            Focus on final UX details before merge.

            ## Checklist

            - [x] Verify empty states
            - [ ] Check keyboard shortcuts
            - [ ] Confirm analytics events

            ## Notes

            New users should be able to skip the workspace name and change it later. Check that the first project opens with the cursor in the title field.
            """
        )

        makeTask(
            list: list,
            title: "Draft release notes for v1.2",
            block: .today,
            sortOrder: 1,
            minutes: 30
        )

        makeTask(
            list: list,
            title: "Prepare Q2 roadmap outline",
            block: .thisWeek,
            sortOrder: 0,
            note: """
            Keep this at a theme level before turning it into a slide deck.

            - [ ] Gather feedback from sales
            - [ ] Summarize open platform bets
            - [ ] Draft rough milestones
            """
        )

        makeTask(
            list: list,
            title: "Evaluate new analytics vendor",
            block: .backlog,
            sortOrder: 0
        )
    }

    private func makeTask(
        list: TaskList,
        title: String,
        block: TimeBlock,
        sortOrder: Int,
        minutes: Int? = nil,
        later: Bool = false,
        note: String? = nil
    ) {
        let task = TaskItem(
            title: title,
            block: block,
            sortOrder: sortOrder,
            note: note.map { TaskNote(content: $0) },
            plan: TaskPlan(placement: later ? .later : nil, estimateMinutes: minutes)
        )
        task.list = list
        list.items.append(task)
    }

    private func backfillChecklistLinesFromSubtasksIfNeeded() -> Bool {
        var didChange = false

        for task in allTasks where !task.subtasks.isEmpty {
            let missingSubtasks = task.subtasks
                .sorted { $0.sortOrder < $1.sortOrder }
                .filter { task.mappedChecklistLineIndex(for: $0.id) == nil }

            guard !missingSubtasks.isEmpty else { continue }

            let newLines = missingSubtasks.map { subtask in
                let marker = subtask.isCompleted ? "- [x]" : "- [ ]"
                return "\(marker) \(subtask.title)"
            }

            if let note = task.note, !note.content.isEmpty {
                note.content += "\n" + newLines.joined(separator: "\n")
                note.lastModified = Date()
            } else {
                task.note = TaskNote(content: newLines.joined(separator: "\n"))
            }

            didChange = true
        }

        return didChange
    }

    private func normalizeLegacyNotesIfNeeded() -> Bool {
        var didChange = false

        for task in allTasks {
            guard let note = task.note else { continue }
            let canonical = MarkdownInlineDisplay.canonicalMarkdown(from: note.content)
            guard canonical != note.content else { continue }

            note.content = canonical
            note.lastModified = Date()
            didChange = true
        }

        return didChange
    }

    private func sanitizeHydratedDataIfNeeded() -> Bool {
        let backfilledChecklistLines = backfillChecklistLinesFromSubtasksIfNeeded()
        let normalizedLegacyNotes = normalizeLegacyNotesIfNeeded()
        return backfilledChecklistLines || normalizedLegacyNotes
    }

    private func performMutation(
        actionName: String,
        registersUndo: Bool = true,
        persistenceMode: PersistenceMode = .immediate,
        _ change: () -> Void
    ) {
        let previous = registersUndo ? makeArchive() : nil
        change()
        persist(using: persistenceMode)
        dataRevision += 1

        guard registersUndo, let previous else { return }
        undoManager?.registerUndo(withTarget: self) { target in
            target.restore(from: previous, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
    }

    private func restore(from archive: TodayMdArchive, actionName: String) {
        let current = makeArchive()
        applyArchive(archive)
        persist(using: .immediate)
        undoManager?.registerUndo(withTarget: self) { target in
            target.restore(from: current, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
    }

    @discardableResult
    private func applyArchive(_ archive: TodayMdArchive) -> Bool {
        let hydrated = archive.instantiate()
        lists = hydrated.lists
        unassignedTasks = hydrated.unassignedTasks
        let didSanitize = sanitizeHydratedDataIfNeeded()
        dataRevision += 1

        return didSanitize
    }

    func flushPendingPersistence() {
        pendingPersistToken += 1
        let shouldNotifySync = hasPendingSyncNotification
        hasPendingSyncNotification = false
        pendingPersistGate?.cancel()
        pendingPersistGate = nil
        pendingPersistWorkItem?.cancel()
        pendingPersistWorkItem = nil
        persistArchive(makeArchive(), notifySync: shouldNotifySync)
        TodayMdMarkdownArchiveService.markArchiveWriteRequested()
        markdownArchiveSyncHandler?()
    }

    private func persist(notifySync: Bool = true, notifyMarkdownArchive: Bool = true) {
        persist(using: .immediate, notifySync: notifySync, notifyMarkdownArchive: notifyMarkdownArchive)
    }

    private func persist(
        using mode: PersistenceMode,
        notifySync: Bool = true,
        notifyMarkdownArchive: Bool = true
    ) {
        let archive = makeArchive()

        // Conflict detection must see in-memory edits before a deferred save finishes.
        if notifySync {
            localChangeHandler?()
        }

        switch mode {
        case .immediate:
            pendingPersistToken += 1
            hasPendingSyncNotification = false
            pendingPersistGate?.cancel()
            pendingPersistGate = nil
            pendingPersistWorkItem?.cancel()
            pendingPersistWorkItem = nil
            persistArchive(archive, notifySync: notifySync)
            if notifyMarkdownArchive {
                TodayMdMarkdownArchiveService.markArchiveWriteRequested()
                markdownArchiveSyncHandler?()
            }
        case .deferred:
            scheduleDeferredPersist(archive, notifySync: notifySync, notifyMarkdownArchive: notifyMarkdownArchive)
        }
    }

    private func persistArchive(_ archive: TodayMdArchive, notifySync: Bool) {
        do {
            try persistenceQueue.sync {
                try database.replaceAll(with: archive)
            }
            refreshSearch()
            if notifySync {
                syncHandler?()
            }
        } catch {
            assertionFailure("Failed to persist store: \(error.localizedDescription)")
        }
    }

    private func scheduleDeferredPersist(
        _ archive: TodayMdArchive,
        notifySync: Bool,
        notifyMarkdownArchive: Bool
    ) {
        if notifyMarkdownArchive {
            TodayMdMarkdownArchiveService.markArchiveWriteRequested()
        }

        hasPendingSyncNotification = hasPendingSyncNotification || notifySync
        pendingPersistToken += 1
        let token = pendingPersistToken

        pendingPersistGate?.cancel()
        pendingPersistWorkItem?.cancel()
        let gate = DeferredPersistenceGate()
        pendingPersistGate = gate

        let operation: @Sendable () -> Void = { [database, weak self] in
            guard !gate.isCancelled else { return }

            do {
                try database.replaceAll(with: archive)
                Task { @MainActor [weak self] in
                    self?.completeDeferredPersistence(
                        token: token,
                        error: nil,
                        notifyMarkdownArchive: notifyMarkdownArchive
                    )
                }
            } catch {
                Task { @MainActor [weak self] in
                    self?.completeDeferredPersistence(
                        token: token,
                        error: error,
                        notifyMarkdownArchive: notifyMarkdownArchive
                    )
                }
            }
        }
        let workItem = DispatchWorkItem(block: operation)

        pendingPersistWorkItem = workItem
        persistenceQueue.asyncAfter(deadline: .now() + Self.deferredPersistenceDelay, execute: workItem)
    }

    private func completeDeferredPersistence(token: Int, error: Error?, notifyMarkdownArchive: Bool) {
        guard token == pendingPersistToken else { return }

        pendingPersistGate = nil
        pendingPersistWorkItem = nil
        let shouldNotifySync = hasPendingSyncNotification
        hasPendingSyncNotification = false

        if let error {
            assertionFailure("Failed to persist store: \(error.localizedDescription)")
            return
        }

        refreshSearch()

        if shouldNotifySync {
            syncHandler?()
        }

        if notifyMarkdownArchive {
            markdownArchiveSyncHandler?()
        }
    }

    private func appendChecklistLine(to task: TaskItem, title: String) {
        let entry = "- [ ] \(title)"

        if let note = task.note {
            var document = TaskDocument(markdown: note.content)
            document.body = document.body.isEmpty ? entry : "\(document.body)\n\(entry)"
            note.content = document.markdown
            note.lastModified = Date()
        } else {
            task.note = TaskNote(content: entry)
        }
    }

    private func setChecklistItem(in task: TaskItem, lineIndex: Int, isChecked: Bool) {
        guard let note = task.note else { return }
        var lines = note.content.components(separatedBy: "\n")
        guard lineIndex < lines.count else { return }

        let title = task.checklistItems.first(where: { $0.lineIndex == lineIndex })?.title
            ?? lines[lineIndex]
                .trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "- [ ] ", with: "")
                .replacingOccurrences(of: "- [x] ", with: "")
                .replacingOccurrences(of: "- [X] ", with: "")

        lines[lineIndex] = isChecked ? "- [x] \(title)" : "- [ ] \(title)"
        note.content = lines.joined(separator: "\n")
        note.lastModified = Date()
    }

    private func removeChecklistLine(in task: TaskItem, lineIndex: Int) {
        guard let note = task.note else { return }
        var lines = note.content.components(separatedBy: "\n")
        guard lineIndex < lines.count else { return }

        lines.remove(at: lineIndex)

        if lines.isEmpty {
            task.note = nil
        } else {
            note.content = lines.joined(separator: "\n")
            note.lastModified = Date()
        }
    }

    private func refreshSearch() {
        guard hasActiveSearch else {
            persistedSearchIDs = []
            return
        }

        do {
            persistedSearchIDs = try persistenceQueue.sync {
                try database.searchTaskIDs(matching: searchText)
            }
        } catch {
            persistedSearchIDs = []
            assertionFailure("Search failed: \(error.localizedDescription)")
        }
    }

    private func normalizeListSortOrder() {
        for (index, list) in lists.sorted(by: { $0.sortOrder < $1.sortOrder }).enumerated() {
            list.sortOrder = index
        }
    }

    private func normalizeSubtaskSortOrder(in task: TaskItem) {
        for (index, subtask) in task.subtasks.enumerated() {
            subtask.sortOrder = index
        }
    }

    private func insertTask(
        _ task: TaskItem,
        into list: TaskList?,
        in block: TimeBlock,
        preferredSortOrder: Int
    ) {
        let tasks = list?.items ?? unassignedTasks
        let blockTasks = tasks.filter { $0.block == block }
        let insertionSortOrder = max(0, min(preferredSortOrder, blockTasks.count))

        for existingTask in blockTasks where existingTask.sortOrder >= insertionSortOrder {
            existingTask.sortOrder += 1
        }

        task.sortOrder = insertionSortOrder

        if let list {
            list.items.append(task)
        } else {
            unassignedTasks.append(task)
        }
    }

    private func shiftSortOrderForNewTask(atTopOf list: TaskList?, in block: TimeBlock) {
        let tasks = list?.items ?? unassignedTasks
        for task in tasks where task.block == block {
            task.sortOrder += 1
        }
    }

    private func nextSortOrder(for list: TaskList?, in block: TimeBlock) -> Int {
        let tasks = list?.items ?? unassignedTasks
        return tasks
            .filter { $0.block == block }
            .map(\.sortOrder)
            .max()
            .map { $0 + 1 } ?? 0
    }

    private func normalizeSortOrder(for list: TaskList?, in block: TimeBlock) {
        let tasks = (list?.items ?? unassignedTasks)
            .filter { $0.block == block }
            .sorted { $0.sortOrder < $1.sortOrder }
        applySortOrder(tasks)
    }

    private func applySortOrder(_ tasks: [TaskItem]) {
        for (index, task) in tasks.enumerated() where task.sortOrder != index {
            task.sortOrder = index
        }
    }

    private func applyGlobalSortOrder(_ tasks: [TaskItem]) {
        for (index, task) in tasks.enumerated() {
            task.sortOrder = index
        }
    }

    private static func defaultDatabaseURL() throws -> URL {
        guard let applicationSupportURL = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw StoreError.applicationSupportUnavailable
        }

        return applicationSupportURL
            .appendingPathComponent("today-md", isDirectory: true)
            .appendingPathComponent("today-md.sqlite", isDirectory: false)
    }

}

private enum StoreError: LocalizedError {
    case applicationSupportUnavailable

    var errorDescription: String? {
        switch self {
        case .applicationSupportUnavailable:
            return "The Application Support folder is unavailable."
        }
    }
}
