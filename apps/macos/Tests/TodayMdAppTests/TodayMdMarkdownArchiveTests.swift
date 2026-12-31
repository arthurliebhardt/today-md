import Foundation
import XCTest
@testable import TodayMdApp

@MainActor
final class TodayMdMarkdownArchiveTests: XCTestCase {
    private typealias Archive = TodayMdMarkdownArchiveService

    func testNoOpAndReorderingLeaveFilesUntouchedEvenAfterChangingDirectories() throws {
        let directory = try makeDirectory()
        let a = TaskItem(title: "First")
        let saved = Date(timeIntervalSince1970: 1_700_000_000)
        let b = TaskItem(title: "Second", note: TaskNote(content: "A note", lastModified: saved))
        try Archive.syncNotes(for: [a, b], to: directory)
        let before = try snapshot(directory)

        a.sortOrder = 2
        // A different in-memory date can produce the same Markdown timestamp.
        b.note?.lastModified = saved.addingTimeInterval(0.00001)
        try Archive.syncNotes(for: [b, a], to: directory)
        XCTAssertEqual(try snapshot(directory), before)
        let other = try makeDirectory()
        try Archive.syncNotes(for: [a, b], to: other)
        XCTAssertEqual(try snapshot(other).mapValues(\.data), before.mapValues(\.data))
        try Archive.syncNotes(for: [a, b], to: directory)
        XCTAssertEqual(try snapshot(directory), before)
    }

    func testOnlyChangedTaskIsReplacedForCompletionBodyAndMetadata() throws {
        let directory = try makeDirectory()
        let a = TaskItem(title: "One", note: TaskNote(content: "Original"))
        let b = TaskItem(title: "Two", note: TaskNote(content: "Other"))
        try Archive.syncNotes(for: [a, b], to: directory)
        let original = try snapshot(directory)

        func checkChange(_ expected: String, edit: () -> Void) throws {
            let before = try snapshot(directory)
            edit()
            try Archive.syncNotes(for: [a, b], to: directory)
            let after = try snapshot(directory)
            XCTAssertEqual(after.count, 2)
            XCTAssertEqual(after[b.id], original[b.id])
            let output = try XCTUnwrap(after[a.id])
            XCTAssertNotEqual(output.data, before[a.id]?.data)
            XCTAssertTrue(String(decoding: output.data, as: UTF8.self).contains(expected))
        }

        try checkChange("done: true") { a.isDone = true }
        try checkChange("Edited") { a.note?.content = "Edited" }
        try checkChange("lane_raw: \"today\"") { a.block = .today }
        try checkChange("scheduling_state: \"scheduled\"") { a.schedulingState = .scheduled }
        try checkChange("updated_at: \"1970-01-01T00:00:10.000Z\"") {
            a.note?.lastModified = Date(timeIntervalSince1970: 10)
        }
        try checkChange("created_at: \"1970-01-01T00:00:01.000Z\"") {
            a.creationDate = Date(timeIntervalSince1970: 1)
        }
        try checkChange("title: \"ONE\"") { a.title = "ONE" }
    }

    func testListRenameOnlyTouchesItsMembersAndMissingFilesAreRecreated() throws {
        let directory = try makeDirectory()
        let list = TaskList(name: "Work")
        let a = TaskItem(title: "One")
        let b = TaskItem(title: "Two")
        let c = TaskItem(title: "Inbox")
        a.list = list
        b.list = list
        try Archive.syncNotes(for: [a, b, c], to: directory)
        let before = try snapshot(directory)
        list.name = "Studio"
        try Archive.syncNotes(for: [a, b, c], to: directory)
        let renamed = try snapshot(directory)
        XCTAssertEqual(renamed[c.id], before[c.id])
        for id in [a.id, b.id] {
            let file = try XCTUnwrap(renamed[id])
            XCTAssertTrue(String(decoding: file.data, as: UTF8.self).contains("list: \"Studio\""))
        }
        try FileManager.default.removeItem(at: XCTUnwrap(renamed[a.id]?.url))
        try Archive.syncNotes(for: [a, b, c], to: directory)
        let repaired = try snapshot(directory)
        XCTAssertEqual(repaired[a.id]?.data, renamed[a.id]?.data)
        XCTAssertEqual(repaired[b.id], renamed[b.id])
        XCTAssertEqual(repaired[c.id], renamed[c.id])
    }

    func testDeferredMoveFlushUndoAndRedoOnlyUpdateTheMovedTask() throws {
        let directory = try makeDirectory()
        let store = TodayMdStore(
            databaseURL: directory.appendingPathComponent("store.sqlite"),
            shouldSeedShowcaseData: false
        )
        let moved = store.addUnassignedTask(title: "Move", block: .today)
        let other = store.addUnassignedTask(title: "Keep", block: .today)
        store.configureMarkdownArchiveSyncHandler { [unowned store] in
            do {
                try Archive.syncNotes(for: store.allTasks, to: directory)
            } catch {
                XCTFail("Could not mirror tasks: \(error)")
            }
        }
        // Establish the mirror after installing the handler. A clean store no longer flushes.
        try Archive.syncNotes(for: store.allTasks, to: directory)
        let before = try snapshot(directory)
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.configureUndoManager(undo)
        undo.beginUndoGrouping()
        store.moveTask(id: moved.id, to: .backlog)
        undo.endUndoGrouping()
        store.flushPendingPersistence()
        let after = try snapshot(directory)
        let movedFile = try XCTUnwrap(after[moved.id])
        XCTAssertTrue(String(decoding: movedFile.data, as: UTF8.self).contains("lane_raw: \"backlog\""))
        XCTAssertEqual(after[other.id], before[other.id])
        store.flushPendingPersistence()
        XCTAssertEqual(try snapshot(directory), after)

        undo.undo()
        let undone = try snapshot(directory)
        XCTAssertEqual(undone[moved.id]?.data, before[moved.id]?.data)
        XCTAssertEqual(undone[other.id], before[other.id])
        undo.redo()
        let redone = try snapshot(directory)
        XCTAssertEqual(redone[moved.id]?.data, after[moved.id]?.data)
        XCTAssertEqual(redone[other.id], before[other.id])
    }

    func testRenameAndDeleteRetireOnlyStaleFiles() throws {
        let directory = try makeDirectory()
        let a = TaskItem(title: "Old title")
        let b = TaskItem(title: "Delete")
        let c = TaskItem(title: "Keep")
        try Archive.syncNotes(for: [a, b, c], to: directory)
        let before = try snapshot(directory)
        a.title = "New title"
        try Archive.syncNotes(for: [a, c], to: directory)
        let after = try snapshot(directory)
        XCTAssertEqual(after.count, 2)
        XCTAssertEqual(after[c.id], before[c.id])
        XCTAssertTrue(try XCTUnwrap(after[a.id]).url.lastPathComponent.hasPrefix("new-title--"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(before[a.id]).url.path))
        XCTAssertNil(after[b.id])
    }

    func testCleanupPreservesHiddenFilesDirectoriesAndOtherExtensions() throws {
        let directory = try makeDirectory()
        let folder = directory.appendingPathComponent("folder.md", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let files = [folder.appendingPathComponent("nested.md"),
                     directory.appendingPathComponent(".hidden.md"),
                     directory.appendingPathComponent("other.txt")]
        for file in files { try Data("keep".utf8).write(to: file) }
        try Archive.syncNotes(for: [], to: directory)
        for file in files { XCTAssertEqual(try Data(contentsOf: file), Data("keep".utf8)) }
    }

    func testCaseOnlyFilenameChangeDoesNotRemoveTheLiveNote() throws {
        let directory = try makeDirectory()
        let task = TaskItem(title: "Reading")
        try Archive.exportNotes(for: [task], to: directory)
        let original = try XCTUnwrap(snapshot(directory)[task.id])
        let uppercased = directory.appendingPathComponent(original.url.lastPathComponent.uppercased())
        try FileManager.default.moveItem(at: original.url, to: uppercased)
        try Archive.exportNotes(for: [task], to: directory)
        XCTAssertEqual(try Data(contentsOf: original.url), original.data)
    }

    func testUnrelatedLocalSavePreservesPendingExternalChanges() throws {
        let directory = try makeDirectory()
        let a = TaskItem(title: "External", note: TaskNote(content: "Original"))
        let b = TaskItem(title: "Local")
        try Archive.syncNotes(for: [a, b], to: directory)
        let file = try XCTUnwrap(snapshot(directory)[a.id])
        let edit = String(decoding: file.data, as: UTF8.self)
            .replacingOccurrences(of: "Original", with: "From Obsidian")
        try edit.write(to: file.url, atomically: true, encoding: .utf8)
        let added = directory.appendingPathComponent("new-task.md")
        try "# New task".write(to: added, atomically: true, encoding: .utf8)
        b.isDone = true
        try Archive.syncNotes(for: [a, b], to: directory)
        XCTAssertEqual(try String(contentsOf: file.url, encoding: .utf8), edit)
        XCTAssertEqual(try String(contentsOf: added, encoding: .utf8), "# New task")
    }

    func testReconciliationOfOneExternalEditDoesNotChangeOtherNoteTimestamps() throws {
        let directory = try makeDirectory()
        let saved = Date(timeIntervalSince1970: 1_700_000_000)
        let a = TaskItem(title: "Keep", creationDate: saved, note: TaskNote(content: "Keep", lastModified: saved))
        let b = TaskItem(title: "Edit", creationDate: saved, note: TaskNote(content: "Old text", lastModified: saved))
        try Archive.syncNotes(for: [a, b], to: directory)
        let before = try snapshot(directory)
        let edit = try XCTUnwrap(before[b.id])
        let updated = String(decoding: edit.data, as: UTF8.self)
            .replacingOccurrences(of: "Old text", with: "New text")
        try updated.write(to: edit.url, atomically: true, encoding: .utf8)

        let merged = try XCTUnwrap(TodayMdObsidianBridge.mergedArchive(
            baseArchive: TodayMdArchive(lists: [], unassignedTasks: [a, b]),
            markdownDirectoryURL: directory
        ))
        let tasks = merged.instantiate().unassignedTasks
        XCTAssertEqual(tasks.first { $0.id == a.id }?.note?.lastModified, saved)
        XCTAssertEqual(tasks.first { $0.id == b.id }?.note?.content, "New text")
        try Archive.syncNotes(for: tasks, to: directory)
        XCTAssertEqual(try snapshot(directory)[a.id], before[a.id])
    }

    func testFailedRenameKeepsOldFileAndRetriesEarlierWrites() throws {
        let directory = try makeDirectory()
        let a = TaskItem(title: "First")
        let b = TaskItem(title: "Original")
        try Archive.syncNotes(for: [a, b], to: directory)
        let before = try snapshot(directory)

        let blocked = directory.appendingPathComponent("blocked--\(b.id.uuidString.lowercased()).md")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        a.isDone = true
        b.title = "Blocked"
        XCTAssertThrowsError(try Archive.syncNotes(for: [a, b], to: directory))
        let oldFile = try XCTUnwrap(before[b.id])
        XCTAssertEqual(try Data(contentsOf: oldFile.url), oldFile.data)

        try FileManager.default.removeItem(at: blocked)
        a.isDone = false
        try Archive.syncNotes(for: [a, b], to: directory)
        let after = try snapshot(directory)
        XCTAssertEqual(after[a.id]?.data, before[a.id]?.data)
        XCTAssertEqual(after[b.id]?.url.lastPathComponent, blocked.lastPathComponent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldFile.url.path))
    }

    func testExportsKeepUnchangedFilesAndRefreshChangedBaselines() throws {
        let directory = try makeDirectory()
        let a = TaskItem(title: "Change")
        let b = TaskItem(title: "Keep")
        try Archive.exportNotes(for: [a, b], to: directory)
        let before = try snapshot(directory)
        try Archive.exportNotes(for: [a, b], to: directory)
        XCTAssertEqual(try snapshot(directory), before)
        a.isDone = true
        try Archive.exportNotes(for: [a, b], to: directory)
        let after = try snapshot(directory)
        XCTAssertEqual(after[b.id], before[b.id])
        let updated = try XCTUnwrap(after[a.id])
        let text = String(decoding: updated.data, as: UTF8.self)
        XCTAssertTrue(text.contains("today_md_baseline: \"\(MarkdownTaskContent(task: a).revisionID)\""))
        XCTAssertTrue(text.contains("done: true"))
        try Archive.syncNotes(for: [a, b], to: directory)
        let local = try XCTUnwrap(snapshot(directory)[a.id])
        XCTAssertFalse(String(decoding: local.data, as: UTF8.self).contains("today_md_baseline:"))
    }

    private struct FileSnapshot: Equatable {
        let url: URL
        let data: Data
        let inode: UInt64
        let modified: Date
    }

    private func snapshot(_ directory: URL) throws -> [UUID: FileSnapshot] {
        let manager = FileManager.default
        var files: [UUID: FileSnapshot] = [:]
        for url in try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where url.pathExtension == "md" {
            let name = url.deletingPathExtension().lastPathComponent
            let id = try XCTUnwrap(UUID(uuidString: String(name.suffix(36))))
            let attrs = try manager.attributesOfItem(atPath: url.path)
            let file = FileSnapshot(
                url: url,
                data: try Data(contentsOf: url),
                inode: try XCTUnwrap(attrs[.systemFileNumber] as? UInt64),
                modified: try XCTUnwrap(attrs[.modificationDate] as? Date)
            )
            XCTAssertNil(files.updateValue(file, forKey: id), "Duplicate files for \(id)")
        }
        return files
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }
}
