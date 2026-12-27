import Foundation
import SQLite3
import XCTest

@testable import TodayMdApp

@MainActor
final class WorkspaceTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func makeStore(_ url: URL) -> TodayMdStore {
        TodayMdStore(databaseURL: url, shouldSeedShowcaseData: false)
    }

    func testWorkspaceSplitUsesTheOriginalResponsiveLayoutUntilDragged() {
        XCTAssertEqual(WorkspaceSplitSizing(availableWidth: 750, preferredWidth: nil).listWidth(), 324)
        XCTAssertEqual(WorkspaceSplitSizing(availableWidth: 1000, preferredWidth: nil).listWidth(), 405)
        XCTAssertEqual(WorkspaceSplitSizing(availableWidth: 1400, preferredWidth: nil).listWidth(), 490)
    }

    func testWorkspaceSplitRestoresPointWidthAndConstrainsBothPanes() {
        let wide = WorkspaceSplitSizing(availableWidth: 1200, preferredWidth: 550)
        XCTAssertEqual(wide.listWidth(), 550)
        XCTAssertEqual(wide.listWidth(translation: -60), 490)
        XCTAssertEqual(wide.listWidth(translation: -900), WorkspaceSplitSizing.minimumListWidth)
        let atLimit = wide.listWidth(translation: 900)
        XCTAssertEqual(1200 - atLimit - WorkspaceSplitSizing.dividerWidth, WorkspaceSplitSizing.minimumEditorWidth)

        let narrow = WorkspaceSplitSizing(availableWidth: 820, preferredWidth: wide.preferredWidth)
        XCTAssertEqual(narrow.listWidth(), 459)
        XCTAssertEqual(narrow.listWidth(translation: -20), 439)
        XCTAssertEqual(WorkspaceSplitSizing(availableWidth: 1050, preferredWidth: narrow.preferredWidth).listWidth(), 550)
    }

    func testWorkspaceDefaultAndExplicitViewChoices() {
        XCTAssertEqual(WorkspaceMode.preferred(""), .workspace)
        XCTAssertEqual(WorkspaceMode.preferred("board"), .workspace)
        XCTAssertEqual(WorkspaceMode.preferred("kanban"), .board)
        XCTAssertEqual(WorkspaceMode.preferred("planner"), .planner)
        XCTAssertEqual(WorkspaceMode.preferred("unknown"), .workspace)
    }

    func testCaptureKeepsProseAndResolvesKnownTrailingMetadata() throws {
        let list = TaskList(name: "Web Design")
        func parse(_ text: String) -> WorkspaceCapture? {
            WorkspaceCapture.parse(text, defaultGroup: .later, listID: nil, lists: [list])
        }
        let draft = try XCTUnwrap(parse("Review  pricing 20m #web-design @next"))
        XCTAssertEqual(
            draft, WorkspaceCapture(title: "Review  pricing", group: .upNext, listID: list.id, minutes: 20))
        XCTAssertEqual(parse("Call Mia @week 2h")?.minutes, 120)
        XCTAssertEqual(parse("Book train @inbox")?.group, .inbox)
        XCTAssertEqual(parse("Read #unknown")?.title, "Read #unknown")
        XCTAssertEqual(parse("Set 20m timer")?.title, "Set 20m timer")
        XCTAssertEqual(parse("Meet 0h")?.title, "Meet 0h")
        XCTAssertEqual(parse("Choose 999999999999999999999h")?.minutes, nil)
        XCTAssertNil(parse("\n   "))
    }

    func testWorkLogRoundTripsAndKeepsUnrelatedHeadings() {
        var document = TaskDocument(markdown: "Main body\n\n- [ ] Keep this")
        let when = Date(timeIntervalSince1970: 1_798_350_000)
        document.record("Initial review", at: when)
        document.record("A second\nupdate", at: when)
        document.record("Reviewed findings", replacing: 0)
        XCTAssertEqual(document.updates.map(\.text), ["Reviewed findings", "A second update"])
        XCTAssertEqual(TaskDocument(markdown: document.markdown), document)
        XCTAssertEqual(TaskDocument(markdown: document.markdown + "\n"), document)
        let custom = "## Work log\n\nMy own notes\n- other lines"
        XCTAssertEqual(TaskDocument(markdown: custom).body, custom)
        XCTAssertTrue(TaskDocument(markdown: custom).updates.isEmpty)
        var empty = TaskDocument(markdown: "")
        empty.record("Only an update", at: when)
        XCTAssertEqual(TaskDocument(markdown: empty.markdown), empty)
    }

    func testWorkspaceMetadataAndUpdatesSurviveReloadSearchAndReopen() throws {
        let url = try folder().appendingPathComponent("tasks.sqlite")
        let store = makeStore(url)
        let parent = store.addUnassignedTask(title: "Parent", block: .today)
        let task = try XCTUnwrap(
            store.capture([
                WorkspaceCapture(title: "Feedback", group: .inbox, minutes: 25, sourceTaskID: parent.id)
            ]).first)
        var document = TaskDocument(markdown: "")
        document.record("Found the missing screenshot")
        store.updateTaskNote(id: task.id, content: document.markdown, registersUndo: true)
        store.addChecklistItem(taskID: task.id, title: "Recheck")
        store.toggleTask(id: task.id)
        let restored = makeStore(url)
        let copy = try XCTUnwrap(restored.task(id: task.id))
        XCTAssertEqual(copy.plan, task.plan)
        XCTAssertEqual(copy.workspaceGroup, .inbox)
        XCTAssertNotNil(copy.plan.completedAt)
        XCTAssertEqual(copy.checklistItems.map(\.title), ["Recheck"])
        XCTAssertEqual(
            TaskDocument(markdown: copy.note?.content ?? "").updates.first?.text, "Found the missing screenshot")
        restored.searchText = "screenshot"
        XCTAssertEqual(restored.rankedTasks(restored.allTasks).map(\.id), [task.id])
        restored.toggleTask(id: copy.id)
        XCTAssertNil(copy.plan.completedAt)
    }

    func testBatchValidationReorderingAndUndoAreAtomic() throws {
        let store = makeStore(try folder().appendingPathComponent("tasks.sqlite"))
        let manager = UndoManager()
        manager.groupsByEvent = false
        store.configureUndoManager(manager)
        let first = WorkspaceCapture(title: "One", group: .later)
        let second = WorkspaceCapture(title: "Two", group: .later)
        XCTAssertTrue(
            store.capture([first, WorkspaceCapture(title: "Invalid", group: .later, listID: UUID())]).isEmpty)
        XCTAssertTrue(store.allTasks.isEmpty)
        manager.beginUndoGrouping()
        let rows = store.capture([first, second])
        manager.endUndoGrouping()
        XCTAssertEqual(rows.map(\.title), ["One", "Two"])
        manager.beginUndoGrouping()
        store.planTasks([rows[1].id], in: .later, before: rows[0].id)
        manager.endUndoGrouping()
        XCTAssertEqual(store.allTasks.map(\.title), ["Two", "One"])
        manager.undo()
        XCTAssertEqual(store.allTasks.map(\.title), ["One", "Two"])
        manager.undo()
        XCTAssertTrue(store.allTasks.isEmpty)
    }

    func testWorkspaceAndKanbanShareTasksAndCalendarMovesClearOldPlacements() throws {
        let store = makeStore(try folder().appendingPathComponent("tasks.sqlite"))
        let session = WorkspaceSession()
        let list = store.addList(name: "Work", icon: "briefcase", color: .blue)
        let rows = store.capture([
            WorkspaceCapture(title: "Later", group: .later, listID: list.id),
            WorkspaceCapture(title: "Next", group: .upNext),
            WorkspaceCapture(title: "Inbox", group: .inbox),
            WorkspaceCapture(title: "Backlog", group: .backlog),
        ])
        XCTAssertEqual(session.tasks(store: store, selection: .all).map(\.title), ["Next", "Later"])
        XCTAssertEqual(session.tasks(store: store, selection: .list(list.id)).map(\.title), ["Later"])
        session.page = .backlog
        XCTAssertEqual(session.tasks(store: store, selection: .all).map(\.title), ["Backlog"])
        session.page = .inbox
        XCTAssertEqual(session.tasks(store: store, selection: .all).map(\.title), ["Inbox"])
        XCTAssertEqual(rows[2].block, .backlog)
        store.moveActiveTaskOnBoard(rows[0].id, to: .thisWeek, before: nil)
        XCTAssertEqual(rows[0].workspaceGroup, .thisWeek)
        store.syncTaskBlockWithScheduledDate(id: rows[0].id, scheduledDate: Date())
        XCTAssertEqual(rows[0].workspaceGroup, .upNext)
        store.planTasks([rows[0].id], in: .later)
        XCTAssertTrue(rows[0].isScheduled)
        store.planTasks([rows[0].id], in: .backlog)
        XCTAssertFalse(rows[0].isScheduled)
        store.flushPendingPersistence()
    }

    func testLegacySQLiteAndBackupOpenWithoutChangingExistingLaneOrNote() throws {
        let url = try folder().appendingPathComponent("old.sqlite")
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let id = UUID()
        let sql = """
            CREATE TABLE tasks (id TEXT PRIMARY KEY, list_id TEXT, title TEXT NOT NULL, is_done INTEGER NOT NULL,
                block_raw TEXT NOT NULL, sort_order INTEGER NOT NULL, creation_date REAL NOT NULL, scheduling_state_raw TEXT);
            INSERT INTO tasks VALUES ('\(id.uuidString)', NULL, 'Existing', 0, 'today', 0, 100, 'unscheduled');
            CREATE TABLE task_notes (task_id TEXT PRIMARY KEY, content TEXT NOT NULL, last_modified REAL NOT NULL);
            INSERT INTO task_notes VALUES ('\(id.uuidString)', 'Existing body', 100);
            """
        XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
        let store = makeStore(url)
        let task = try XCTUnwrap(store.task(id: id))
        XCTAssertEqual(task.workspaceGroup, .upNext)
        XCTAssertEqual(task.note?.content, "Existing body")
        let legacy = try JSONEncoder().encode(store.makeArchive())
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("\"plan\""))
        let decoded = try JSONDecoder().decode(TodayMdArchive.self, from: legacy)
        XCTAssertEqual(decoded.instantiate().unassignedTasks.first?.plan, TaskPlan())
        store.setEstimate(id: id, minutes: 15)
        XCTAssertEqual(makeStore(url).task(id: id)?.plan.estimateMinutes, 15)
    }

    func testPlanSurvivesMarkdownRoundTripAndContributesToSyncRevision() throws {
        let root = try folder()
        let store = makeStore(root.appendingPathComponent("tasks.sqlite"))
        let directory = root.appendingPathComponent("Markdown")
        let task = store.addUnassignedTask(title: "Call studio", block: .today)
        let old = try TodayMdObsidianBridge.contentRevisionID(for: store.makeArchive())
        store.setEstimate(id: task.id, minutes: 30)
        XCTAssertNotEqual(old, try TodayMdObsidianBridge.contentRevisionID(for: store.makeArchive()))
        store.planTasks([task.id], in: .later)
        store.setTaskCompletion(id: task.id, isDone: true)
        try TodayMdMarkdownArchiveService.syncNotes(for: [task], to: directory)
        let merged = try XCTUnwrap(
            TodayMdObsidianBridge.mergedArchive(baseArchive: store.makeArchive(), markdownDirectoryURL: directory))
        XCTAssertEqual(
            try TodayMdObsidianBridge.contentRevisionID(for: store.makeArchive()),
            try TodayMdObsidianBridge.contentRevisionID(for: merged))
        let standalone = try XCTUnwrap(
            TodayMdObsidianBridge.mergedArchive(baseArchive: nil, markdownDirectoryURL: directory))
        let copy = try XCTUnwrap(standalone.instantiate().unassignedTasks.first)
        XCTAssertEqual(copy.workspaceGroup, .later)
        XCTAssertEqual(copy.plan.estimateMinutes, 30)
        XCTAssertNotNil(copy.plan.completedAt)
        XCTAssertEqual(copy.id, task.id)
        XCTAssertEqual(copy.title, task.title)
        XCTAssertEqual(copy.isDone, task.isDone)
        XCTAssertEqual(copy.plan.completedAt?.ISO8601Format(), task.plan.completedAt?.ISO8601Format())
    }

    func testDailyOrderAcrossProjectsSurvivesCompletionAndMarkdownReconciliation() throws {
        let root = try folder()
        let store = makeStore(root.appendingPathComponent("tasks.sqlite"))
        let a = store.addList(name: "Studio", icon: "book", color: .green)
        let b = store.addList(name: "Private", icon: "house", color: .blue)
        let rows = store.capture([
            WorkspaceCapture(title: "First", group: .upNext, listID: a.id),
            WorkspaceCapture(title: "Second", group: .upNext, listID: b.id),
            WorkspaceCapture(title: "Third", group: .upNext, listID: a.id),
        ])
        let directory = root.appendingPathComponent("Markdown")
        try TodayMdMarkdownArchiveService.syncNotes(for: rows, to: directory)
        let merged = try XCTUnwrap(
            TodayMdObsidianBridge.mergedArchive(
                baseArchive: store.makeArchive(), markdownDirectoryURL: directory
            ))
        let order = merged.instantiate().lists.flatMap(\.items).sorted(by: taskSort)
        XCTAssertEqual(order.map(\.id), rows.map(\.id))
        XCTAssertEqual(order.map(\.sortOrder), [0, 1, 2])
        store.toggleTask(id: rows[0].id)
        XCTAssertEqual(store.allTasks.filter { !$0.isDone }.map(\.title), ["Second", "Third"])
        store.toggleTask(id: rows[0].id)
        XCTAssertEqual(store.allTasks.map(\.id), rows.map(\.id))
    }

    func testFollowUpReferenceRemapsAcrossProjectAndInboxOnMerge() throws {
        let store = makeStore(try folder().appendingPathComponent("tasks.sqlite"))
        let project = store.addList(name: "Project", icon: "briefcase", color: .blue)
        let parent = try XCTUnwrap(store.addTask(title: "Original", block: .today, listID: project.id))
        let child = try XCTUnwrap(
            store.capture([WorkspaceCapture(title: "Follow-up", group: .inbox, sourceTaskID: parent.id)]).first)
        let duplicate = store.makeArchive().remappedForMerge().instantiate()
        let newParent = try XCTUnwrap(duplicate.lists.first?.items.first)
        let newChild = try XCTUnwrap(duplicate.unassignedTasks.first)
        XCTAssertNotEqual(newParent.id, parent.id)
        XCTAssertNotEqual(newChild.id, child.id)
        XCTAssertEqual(newChild.plan.sourceTaskID, newParent.id)
    }
}
