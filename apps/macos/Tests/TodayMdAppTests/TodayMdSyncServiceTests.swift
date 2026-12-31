import Foundation
import XCTest
@testable import TodayMdApp

@MainActor
final class TodayMdSyncServiceTests: XCTestCase {
    func testDeferredLocalMoveEntersConflictBeforePersistenceCompletes() throws {
        let context = try makeContext(debounceInterval: 5)
        defer {
            context.service.disableSync()
            context.store.flushPendingPersistence()
        }
        let task = createTask(in: context.store, title: "Original")
        try context.service.enableSync(at: context.syncFolderURL)
        let archiveURL = syncArchiveURL(in: context.syncFolderURL)
        try writeArchive(
            at: archiveURL,
            updating: readArchive(at: archiveURL),
            title: "Cloud edit",
            revisionID: "remote-revision",
            updatedByDeviceID: "cloud-device"
        )

        context.store.moveTask(id: task.id, to: .backlog)
        XCTAssertTrue(context.service.hasUnsyncedLocalChanges)
        context.service.syncNow()
        XCTAssertEqual(context.service.status, .conflict)
        XCTAssertEqual(context.store.task(id: task.id)?.block, .backlog)

        context.service.resolveConflict(.keepLocal)
        XCTAssertEqual(context.service.status, .idle)
        XCTAssertEqual(try readArchive(at: archiveURL).lists.first?.tasks.first?.blockRaw, "backlog")
    }

    func testSuccessiveMarkdownFilesMoveTheSameNewTaskWithoutDuplicatingIt() throws {
        let directory = try makeContext().syncFolderURL
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID()
        for (index, list) in ["Unassigned", "Work", "Home"].enumerated() {
            let url = directory.appendingPathComponent("\(index).md")
            let document = "---\ntask_id: \(id)\nlist: \(list)\ntitle: Edit \(index)\n---\nBody"
            try document.write(to: url, atomically: true, encoding: .utf8)
            let modified = Date(timeIntervalSince1970: 1_700_000_000 + Double(index * 10))
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }

        let archive = try XCTUnwrap(TodayMdObsidianBridge.mergedArchive(baseArchive: nil, markdownDirectoryURL: directory))
        XCTAssertEqual(archive.totalTaskCount, 1)
        let task = try XCTUnwrap(archive.lists.first { $0.name == "Home" }?.tasks.first)
        XCTAssertEqual(task.id, id)
        XCTAssertEqual(task.title, "Edit 2")
    }

    func testPlainMarkdownImportRemainsStableAcrossReadsAndMacPaths() throws {
        let first = try makeContext()
        let second = try makeContext()
        let modifiedAt = Date(timeIntervalSince1970: 1_700_000_000)
        var archives: [TodayMdArchive] = []
        for context in [first, second] {
            let directory = context.syncFolderURL.appendingPathComponent("Markdown Archive")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("new-task.md")
            try "---\nlist: Work\n---\n\n# New task\n\nBody".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: file.path)
            for _ in 0..<2 {
                archives.append(try XCTUnwrap(TodayMdObsidianBridge.mergedArchive(baseArchive: nil, markdownDirectoryURL: directory)))
            }
        }
        let firstTask = try XCTUnwrap(archives.first?.lists.first?.tasks.first)
        let expectedRevision = try TodayMdObsidianBridge.contentRevisionID(for: archives[0])
        for archive in archives {
            let task = try XCTUnwrap(archive.lists.first?.tasks.first)
            XCTAssertEqual(task.id, firstTask.id)
            XCTAssertEqual(task.creationDate, modifiedAt)
            XCTAssertEqual(try TodayMdObsidianBridge.contentRevisionID(for: archive), expectedRevision)
        }
    }

    func testEnableSyncCreatesSyncSnapshotAndMarkdownArchive() throws {
        let context = try makeContext()
        _ = createTask(in: context.store, title: "Write release notes", note: "# Notes")

        try context.service.enableSync(at: context.syncFolderURL)

        let archiveURL = syncArchiveURL(in: context.syncFolderURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: archiveURL.path))

        let archive = try readArchive(at: archiveURL)
        XCTAssertNotNil(archive.syncRevisionID)
        XCTAssertEqual(archive.syncVersionVector?.count, 1)

        let markdownDirectoryURL = context.syncFolderURL.appendingPathComponent("Markdown Archive", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: markdownDirectoryURL.path))

        let markdownFiles = try FileManager.default.contentsOfDirectory(
            at: markdownDirectoryURL,
            includingPropertiesForKeys: nil
        )
        XCTAssertEqual(markdownFiles.filter { $0.pathExtension == "md" }.count, 1)
        XCTAssertEqual(context.service.markdownArchivePath, markdownDirectoryURL.path)
    }

    func testEnableSyncExportsTaskWithoutNoteToMarkdownArchive() throws {
        let context = try makeContext()
        _ = createTask(in: context.store, title: "Title only")

        try context.service.enableSync(at: context.syncFolderURL)

        let markdownDirectoryURL = context.syncFolderURL.appendingPathComponent("Markdown Archive", isDirectory: true)
        let markdownFiles = try FileManager.default.contentsOfDirectory(
            at: markdownDirectoryURL,
            includingPropertiesForKeys: nil
        )

        XCTAssertEqual(markdownFiles.filter { $0.pathExtension == "md" }.count, 1)
    }

    func testPushingCompletionPreservesUnchangedCloudMarkdown() throws {
        let context = try makeContext(debounceInterval: 100)
        defer { context.service.disableSync() }
        let changed = createTask(in: context.store, title: "Complete this")
        let other = createTask(in: context.store, title: "Leave this alone", note: "Original")
        try context.service.enableSync(at: context.syncFolderURL)
        let untouched = try markdownFile(in: context.syncFolderURL, taskID: other.id)
        let contents = try Data(contentsOf: untouched)
        let marker = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: marker], ofItemAtPath: untouched.path)

        context.store.toggleTask(id: changed.id)
        context.service.syncNow()

        XCTAssertEqual(context.service.status, .idle)
        XCTAssertEqual(try Data(contentsOf: untouched), contents)
        let attributes = try FileManager.default.attributesOfItem(atPath: untouched.path)
        XCTAssertEqual(attributes[.modificationDate] as? Date, marker)
        let updated = try markdownFile(in: context.syncFolderURL, taskID: changed.id)
        let text = try String(contentsOf: updated, encoding: .utf8)
        XCTAssertTrue(text.contains("done: true"))
        XCTAssertTrue(text.contains("today_md_baseline: \"\(MarkdownTaskContent(task: changed).revisionID)\""))
    }

    func testExistingLegacyRemoteSnapshotPopulatesEmptyStoreWithoutShowcaseSeedData() throws {
        let sourceContext = try makeContext()
        _ = createTask(in: sourceContext.store, title: "Cloud task", note: "Pulled from remote")
        let sourceArchive = sourceContext.store.makeArchive()

        let destinationContext = try makeContext()
        try writeLegacyArchive(sourceArchive, to: syncArchiveURL(in: destinationContext.syncFolderURL))

        try destinationContext.service.enableSync(at: destinationContext.syncFolderURL)

        XCTAssertEqual(destinationContext.store.allTasks.count, 1)
        XCTAssertEqual(destinationContext.store.allTasks.first?.title, "Cloud task")
        XCTAssertFalse(destinationContext.store.lists.contains(where: { $0.name == "Private" || $0.name == "Work" }))
    }

    func testLocalMutationSchedulesDebouncedPushWithNewRevision() throws {
        let context = try makeContext(debounceInterval: 0.05)
        let task = createTask(in: context.store, title: "Initial title")

        try context.service.enableSync(at: context.syncFolderURL)
        let initialArchive = try readArchive(at: syncArchiveURL(in: context.syncFolderURL))

        context.store.updateTaskTitle(id: task.id, title: "Updated title")

        XCTAssertTrue(waitUntil(timeout: 2) {
            guard let latestRevision = try? self.readArchive(at: self.syncArchiveURL(in: context.syncFolderURL)).syncRevisionID else {
                return false
            }
            return latestRevision != initialArchive.syncRevisionID
        })

        let updatedArchive = try readArchive(at: syncArchiveURL(in: context.syncFolderURL))
        XCTAssertEqual(updatedArchive.lists.first?.tasks.first?.title, "Updated title")
        XCTAssertNotEqual(updatedArchive.syncRevisionID, initialArchive.syncRevisionID)
    }

    func testLaunchTimeMutationWhileSyncLifecycleIsPausedEntersConflictInsteadOfBeingPulledOver() throws {
        let context = try makeContext(debounceInterval: 0.05)
        let task = createTask(in: context.store, title: "Original")

        try context.service.enableSync(at: context.syncFolderURL)
        context.service.setSyncLifecycleActive(false)

        context.store.updateTaskTitle(id: task.id, title: "Launch-time edit")

        XCTAssertTrue(context.service.hasUnsyncedLocalChanges)
        XCTAssertFalse(waitUntil(timeout: 0.2) {
            guard let remoteTitle = try? self.readArchive(
                at: self.syncArchiveURL(in: context.syncFolderURL)
            ).lists.first?.tasks.first?.title else {
                return false
            }
            return remoteTitle == "Launch-time edit"
        })

        let archiveURL = syncArchiveURL(in: context.syncFolderURL)
        let remoteArchive = try readArchive(at: archiveURL)
        try writeArchive(
            at: archiveURL,
            updating: remoteArchive,
            title: "Cloud edit",
            revisionID: "remote-revision-2",
            updatedByDeviceID: "cloud-device"
        )

        context.service.setSyncLifecycleActive(true)

        XCTAssertEqual(context.service.status, .conflict)
        XCTAssertNotNil(context.service.conflict)
        XCTAssertEqual(context.store.allTasks.first?.title, "Launch-time edit")
        XCTAssertEqual(try readArchive(at: archiveURL).lists.first?.tasks.first?.title, "Cloud edit")
    }

    func testConcurrentSiblingRevisionConflictsInsteadOfPullingOverLastPushedEdit() throws {
        let context = try makeContext(debounceInterval: 5)
        let task = createTask(in: context.store, title: "Original")

        try context.service.enableSync(at: context.syncFolderURL)
        let archiveURL = syncArchiveURL(in: context.syncFolderURL)
        let baseArchive = try readArchive(at: archiveURL)
        let baseVersionVector = try XCTUnwrap(baseArchive.syncVersionVector)

        var siblingVersionVector = baseVersionVector
        siblingVersionVector["mac-b", default: 0] += 1
        let siblingArchiveURL = context.rootURL.appendingPathComponent("mac-b-sibling.json")
        try writeArchive(
            at: siblingArchiveURL,
            updating: baseArchive,
            title: "Mac B edit",
            revisionID: "mac-b-revision",
            updatedByDeviceID: "mac-b",
            versionVector: siblingVersionVector
        )

        context.store.updateTaskTitle(id: task.id, title: "Mac A edit")
        context.service.syncNow()

        let macAArchive = try readArchive(at: archiveURL)
        let macAVersionVector = try XCTUnwrap(macAArchive.syncVersionVector)
        XCTAssertEqual(macAArchive.lists.first?.tasks.first?.title, "Mac A edit")
        XCTAssertFalse(context.service.hasUnsyncedLocalChanges)

        try Data(contentsOf: siblingArchiveURL).write(to: archiveURL, options: .atomic)
        context.service.syncNow()

        XCTAssertEqual(context.service.status, .conflict)
        XCTAssertNotNil(context.service.conflict)
        XCTAssertEqual(context.store.allTasks.first?.title, "Mac A edit")
        XCTAssertEqual(try readArchive(at: archiveURL).lists.first?.tasks.first?.title, "Mac B edit")

        context.service.resolveConflict(.keepLocal)

        let resolvedArchive = try readArchive(at: archiveURL)
        let resolvedVersionVector = try XCTUnwrap(resolvedArchive.syncVersionVector)
        XCTAssertEqual(resolvedArchive.lists.first?.tasks.first?.title, "Mac A edit")
        XCTAssertEqual(context.service.status, .idle)
        for (deviceID, counter) in macAVersionVector {
            XCTAssertGreaterThanOrEqual(resolvedVersionVector[deviceID, default: 0], counter)
        }
        for (deviceID, counter) in siblingVersionVector {
            XCTAssertGreaterThanOrEqual(resolvedVersionVector[deviceID, default: 0], counter)
        }
    }

    func testDescendantRemoteRevisionPullsWithoutFalseConflict() throws {
        let context = try makeContext(debounceInterval: 5)
        let task = createTask(in: context.store, title: "Original")

        try context.service.enableSync(at: context.syncFolderURL)
        context.store.updateTaskTitle(id: task.id, title: "Mac A edit")
        context.service.syncNow()

        let archiveURL = syncArchiveURL(in: context.syncFolderURL)
        let macAArchive = try readArchive(at: archiveURL)
        var descendantVersionVector = try XCTUnwrap(macAArchive.syncVersionVector)
        descendantVersionVector["mac-b", default: 0] += 1
        try writeArchive(
            at: archiveURL,
            updating: macAArchive,
            title: "Mac B later edit",
            revisionID: "mac-b-descendant",
            updatedByDeviceID: "mac-b",
            versionVector: descendantVersionVector
        )

        context.service.syncNow()

        XCTAssertEqual(context.service.status, .idle)
        XCTAssertNil(context.service.conflict)
        XCTAssertEqual(context.store.allTasks.first?.title, "Mac B later edit")
    }

    func testRemoteNewerPullsWhenNoLocalChanges() throws {
        let context = try makeContext(debounceInterval: 5)
        _ = createTask(in: context.store, title: "Local title")

        try context.service.enableSync(at: context.syncFolderURL)

        let archiveURL = syncArchiveURL(in: context.syncFolderURL)
        let initialArchive = try readArchive(at: archiveURL)
        try writeArchive(
            at: archiveURL,
            updating: initialArchive,
            title: "Cloud title",
            revisionID: "remote-revision-2",
            updatedByDeviceID: "cloud-device"
        )

        context.service.syncNow()

        XCTAssertEqual(context.store.allTasks.first?.title, "Cloud title")
        XCTAssertEqual(context.service.status, .idle)
    }

    func testRemoteMarkdownEditPullsWhenMarkdownArchiveIsNewerThanJSONSnapshot() throws {
        let context = try makeContext(debounceInterval: 5)
        let task = createTask(in: context.store, title: "Local title", note: "Original note")

        try context.service.enableSync(at: context.syncFolderURL)

        let markdownDirectoryURL = context.syncFolderURL.appendingPathComponent("Markdown Archive", isDirectory: true)
        let markdownFiles = try FileManager.default.contentsOfDirectory(
            at: markdownDirectoryURL,
            includingPropertiesForKeys: nil
        )
        let markdownURL = try XCTUnwrap(markdownFiles.first(where: { $0.pathExtension == "md" }))

        let updatedMarkdown = """
        ---
        task_id: "\(task.id.uuidString)"
        title: "Edited in Obsidian"
        done: true
        list: "Remote"
        lane: "Backlog"
        lane_raw: "backlog"
        scheduling_state: "scheduled"
        created_at: "\(iso8601String(from: task.creationDate))"
        updated_at: "2000-01-01T00:00:00Z"
        ---

        New body from Obsidian
        """
        try updatedMarkdown.write(to: markdownURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(5)],
            ofItemAtPath: markdownURL.path
        )

        context.service.syncNow()

        let updatedTask = try XCTUnwrap(context.store.allTasks.first)
        XCTAssertEqual(updatedTask.title, "Edited in Obsidian")
        XCTAssertEqual(updatedTask.list?.name, "Remote")
        XCTAssertEqual(updatedTask.block, .backlog)
        XCTAssertTrue(updatedTask.isDone)
        XCTAssertTrue(updatedTask.isScheduled)
        XCTAssertEqual(updatedTask.note?.content, "New body from Obsidian")
    }

    func testMarkdownOnlyTaskInSyncFolderCreatesTaskWithoutJSONSnapshot() throws {
        let context = try makeContext()
        let markdownDirectoryURL = context.syncFolderURL.appendingPathComponent("Markdown Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: markdownDirectoryURL, withIntermediateDirectories: true)

        let markdownURL = markdownDirectoryURL.appendingPathComponent("new-obsidian-task.md")
        let markdown = """
        ---
        title: "Inbox from Obsidian"
        list: "Obsidian"
        lane_raw: "today"
        done: false
        scheduling_state: "unscheduled"
        created_at: "2026-03-26T10:00:00Z"
        ---

        - [ ] First imported checkbox
        """
        try markdown.write(to: markdownURL, atomically: true, encoding: .utf8)

        try context.service.enableSync(at: context.syncFolderURL)

        let importedTask = try XCTUnwrap(context.store.allTasks.first)
        XCTAssertEqual(importedTask.title, "Inbox from Obsidian")
        XCTAssertEqual(importedTask.list?.name, "Obsidian")
        XCTAssertEqual(importedTask.block, .today)
        XCTAssertEqual(importedTask.note?.content, "- [ ] First imported checkbox")
        XCTAssertEqual(context.store.allTasks.count, 1)

        context.service.syncNow()
        XCTAssertEqual(context.store.allTasks.first?.id, importedTask.id)
        XCTAssertEqual(context.store.lists.first?.id, importedTask.list?.id)
        context.store.updateTaskTitle(id: importedTask.id, title: "Edited locally")
        context.service.syncNow()
        XCTAssertEqual(context.service.status, .idle)
        XCTAssertNil(context.service.conflict)
        let savedArchive = try readArchive(at: syncArchiveURL(in: context.syncFolderURL))
        XCTAssertEqual(savedArchive.lists.first?.tasks.first?.title, "Edited locally")
        XCTAssertEqual(savedArchive.lists.first?.tasks.first?.id, importedTask.id)

        let markdownFiles = try FileManager.default.contentsOfDirectory(at: markdownDirectoryURL, includingPropertiesForKeys: nil)
        let exportedMarkdown = try String(contentsOf: XCTUnwrap(markdownFiles.first), encoding: .utf8)
        XCTAssertTrue(exportedMarkdown.contains(importedTask.id.uuidString))
    }

    func testRemoteNewerWithUnsyncedLocalChangesEntersConflict() throws {
        let context = try makeContext(debounceInterval: 5)
        let task = createTask(in: context.store, title: "Original")

        try context.service.enableSync(at: context.syncFolderURL)

        context.store.updateTaskTitle(id: task.id, title: "Local edit")

        let archiveURL = syncArchiveURL(in: context.syncFolderURL)
        let remoteArchive = try readArchive(at: archiveURL)
        try writeArchive(
            at: archiveURL,
            updating: remoteArchive,
            title: "Cloud edit",
            revisionID: "remote-revision-2",
            updatedByDeviceID: "cloud-device"
        )

        context.service.syncNow()

        XCTAssertEqual(context.service.status, .conflict)
        XCTAssertNotNil(context.service.conflict)
        XCTAssertEqual(context.store.allTasks.first?.title, "Local edit")
        XCTAssertEqual(try readArchive(at: archiveURL).lists.first?.tasks.first?.title, "Cloud edit")
    }

    func testKeepLocalConflictResolutionBacksUpCloudVersionAndPushesLocalVersion() throws {
        let context = try makeContext(debounceInterval: 5)
        let task = createTask(in: context.store, title: "Original")

        try context.service.enableSync(at: context.syncFolderURL)

        context.store.updateTaskTitle(id: task.id, title: "Local edit")

        let archiveURL = syncArchiveURL(in: context.syncFolderURL)
        let remoteArchive = try readArchive(at: archiveURL)
        try writeArchive(
            at: archiveURL,
            updating: remoteArchive,
            title: "Cloud edit",
            revisionID: "remote-revision-2",
            updatedByDeviceID: "cloud-device"
        )

        context.service.syncNow()
        context.service.resolveConflict(.keepLocal)

        XCTAssertEqual(context.service.status, .idle)
        XCTAssertNil(context.service.conflict)
        XCTAssertEqual(try readArchive(at: archiveURL).lists.first?.tasks.first?.title, "Local edit")

        let backupDirectoryURL = context.syncFolderURL.appendingPathComponent("Conflict Backups", isDirectory: true)
        let backupFiles = try FileManager.default.contentsOfDirectory(at: backupDirectoryURL, includingPropertiesForKeys: nil)
        XCTAssertEqual(backupFiles.filter { $0.pathExtension == "json" }.count, 1)
    }

    func testUseRemoteConflictResolutionBacksUpLocalVersionAndPullsCloudVersion() throws {
        let context = try makeContext(debounceInterval: 5)
        let task = createTask(in: context.store, title: "Original")

        try context.service.enableSync(at: context.syncFolderURL)

        context.store.updateTaskTitle(id: task.id, title: "Local edit")

        let archiveURL = syncArchiveURL(in: context.syncFolderURL)
        let remoteArchive = try readArchive(at: archiveURL)
        try writeArchive(
            at: archiveURL,
            updating: remoteArchive,
            title: "Cloud edit",
            revisionID: "remote-revision-2",
            updatedByDeviceID: "cloud-device"
        )

        context.service.syncNow()
        context.service.resolveConflict(.useRemote)

        XCTAssertEqual(context.service.status, .idle)
        XCTAssertNil(context.service.conflict)
        XCTAssertEqual(context.store.allTasks.first?.title, "Cloud edit")

        let backupDirectoryURL = context.syncFolderURL.appendingPathComponent("Conflict Backups", isDirectory: true)
        let backupFiles = try FileManager.default.contentsOfDirectory(at: backupDirectoryURL, includingPropertiesForKeys: nil)
        XCTAssertEqual(backupFiles.filter { $0.pathExtension == "json" }.count, 1)
    }

    func testCorruptRemoteJSONLeavesLocalDataUntouchedAndSetsError() throws {
        let context = try makeContext(debounceInterval: 5)
        _ = createTask(in: context.store, title: "Stable title")

        try context.service.enableSync(at: context.syncFolderURL)

        let archiveURL = syncArchiveURL(in: context.syncFolderURL)
        try Data("not-json".utf8).write(to: archiveURL, options: .atomic)

        context.service.syncNow()

        XCTAssertEqual(context.service.status, .error)
        XCTAssertNotNil(context.service.lastError)
        XCTAssertEqual(context.store.allTasks.first?.title, "Stable title")
    }

    func testInvalidBookmarkDisablesSyncUntilFolderIsChosenAgain() throws {
        let context = try makeContext()

        let invalidState: [String: Any] = [
            "deviceID": UUID().uuidString.lowercased(),
            "bookmarkData": Data([0x01, 0x02, 0x03]).base64EncodedString(),
            "lastKnownFolderPath": context.syncFolderURL.path,
            "lastSyncedRevision": NSNull(),
            "lastSyncAt": NSNull(),
            "lastError": NSNull(),
            "syncEnabled": true,
            "hasUnsyncedLocalChanges": false,
            "status": SyncStatus.idle.rawValue
        ]
        let defaultsData = try JSONSerialization.data(withJSONObject: invalidState, options: [.sortedKeys])
        context.defaults.set(defaultsData, forKey: "today-md.sync.state")

        let service = TodayMdSyncService(
            userDefaults: context.defaults,
            debounceInterval: 0.05
        )
        service.attach(store: context.store)
        service.syncNow()

        XCTAssertFalse(service.syncEnabled)
        XCTAssertEqual(service.status, .error)
        XCTAssertNotNil(service.lastError)
    }

    func testDelayedMarkdownDeletionDoesNotResurrectTaskOnEitherMac() throws {
        let source = try makeContext(debounceInterval: 100)
        let receiver = try makeContext(debounceInterval: 100)
        defer { source.service.disableSync(); receiver.service.disableSync() }
        let task = createTask(in: source.store, title: "Delete me")
        try source.service.enableSync(at: source.syncFolderURL)
        let file = try markdownFile(in: source.syncFolderURL, taskID: task.id)
        let staleMarkdown = try Data(contentsOf: file)

        source.store.deleteTask(id: task.id)
        source.service.syncNow()
        // The provider delivers the JSON snapshot before the file deletion.
        try staleMarkdown.write(to: file)
        source.service.syncNow()
        XCTAssertNil(source.store.task(id: task.id))
        try receiver.service.enableSync(at: source.syncFolderURL)
        XCTAssertNil(receiver.store.task(id: task.id))

        _ = createTask(in: receiver.store, title: "Unrelated edit")
        receiver.service.syncNow()
        try staleMarkdown.write(to: file)
        receiver.service.syncNow()
        XCTAssertNil(receiver.store.task(id: task.id))
        let saved = try readArchive(at: syncArchiveURL(in: source.syncFolderURL))
        XCTAssertFalse(saved.lists.flatMap(\.tasks).contains { $0.id == task.id })
    }

    func testDelayedMarkdownEditSurvivesNewerUnrelatedSnapshot() throws {
        let context = try makeContext(debounceInterval: 100)
        defer { context.service.disableSync() }
        let task = createTask(in: context.store, title: "Original")
        let other = createTask(in: context.store, title: "Other task")
        try context.service.enableSync(at: context.syncFolderURL)
        let file = try markdownFile(in: context.syncFolderURL, taskID: task.id)
        let externalEdit = try String(contentsOf: file, encoding: .utf8)
            .replacingOccurrences(of: "title: \"Original\"", with: "title: \"External edit\"")
        context.store.updateTaskTitle(id: other.id, title: "Later unrelated edit")
        context.service.syncNow()
        try externalEdit.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: file.path)

        context.service.syncNow()
        XCTAssertEqual(context.service.status, .idle)
        XCTAssertEqual(context.store.task(id: task.id)?.title, "External edit")
        XCTAssertEqual(context.store.task(id: other.id)?.title, "Later unrelated edit")
        context.store.updateTaskTitle(id: other.id, title: "Push imported edit")
        context.service.syncNow()
        XCTAssertEqual(context.service.status, .idle)
        let saved = try readArchive(at: syncArchiveURL(in: context.syncFolderURL))
        XCTAssertEqual(saved.lists.flatMap(\.tasks).first { $0.id == task.id }?.title, "External edit")
    }

    func testStaleUneditedMarkdownDoesNotRevertNewerTaskEvenWithNewMtime() throws {
        let context = try makeContext(debounceInterval: 100)
        defer { context.service.disableSync() }
        let task = createTask(in: context.store, title: "Original")
        try context.service.enableSync(at: context.syncFolderURL)
        let oldFile = try markdownFile(in: context.syncFolderURL, taskID: task.id)
        let staleMarkdown = try Data(contentsOf: oldFile)
        context.store.updateTaskTitle(id: task.id, title: "New title")
        context.service.syncNow()
        let currentFile = try markdownFile(in: context.syncFolderURL, taskID: task.id)
        try staleMarkdown.write(to: currentFile)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: currentFile.path)

        context.service.syncNow()
        XCTAssertEqual(context.service.status, .idle)
        XCTAssertEqual(context.store.task(id: task.id)?.title, "New title")
    }

    func testConcurrentMarkdownAndJSONEditsConflictAndPreserveBothVersions() throws {
        let context = try makeContext(debounceInterval: 100)
        defer { context.service.disableSync() }
        let task = createTask(in: context.store, title: "Original")
        try context.service.enableSync(at: context.syncFolderURL)
        let oldFile = try markdownFile(in: context.syncFolderURL, taskID: task.id)
        let externalEdit = try String(contentsOf: oldFile, encoding: .utf8)
            .replacingOccurrences(of: "title: \"Original\"", with: "title: \"External edit\"")
        context.store.updateTaskTitle(id: task.id, title: "JSON edit")
        context.service.syncNow()
        let currentFile = try markdownFile(in: context.syncFolderURL, taskID: task.id)
        try externalEdit.write(to: currentFile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: currentFile.path)

        context.service.syncNow()
        XCTAssertEqual(context.service.status, .conflict)
        XCTAssertEqual(context.store.task(id: task.id)?.title, "JSON edit")
        context.service.resolveConflict(.useRemote)
        XCTAssertEqual(context.service.status, .idle)
        XCTAssertEqual(context.store.task(id: task.id)?.title, "External edit")
        let backups = try FileManager.default.contentsOfDirectory(at: context.syncFolderURL.appendingPathComponent("Conflict Backups"), includingPropertiesForKeys: nil)
        let titles = try backups.map { try readArchive(at: $0).lists.first?.tasks.first?.title }
        XCTAssertTrue(titles.contains("JSON edit"))
        context.service.syncNow()
        XCTAssertEqual(context.service.status, .idle)
        let saved = try readArchive(at: syncArchiveURL(in: context.syncFolderURL))
        XCTAssertEqual(saved.lists.first?.tasks.first?.title, "External edit")
    }

    func testUseRemoteBacksUpLocalEditsMadeAfterConflictDetection() throws {
        let context = try makeContext(debounceInterval: 100)
        defer { context.service.disableSync() }
        let task = createTask(in: context.store, title: "Original")
        try context.service.enableSync(at: context.syncFolderURL)
        let archiveURL = syncArchiveURL(in: context.syncFolderURL)
        context.store.updateTaskTitle(id: task.id, title: "Local edit")
        try writeArchive(at: archiveURL, updating: readArchive(at: archiveURL), title: "Cloud edit", revisionID: "remote", updatedByDeviceID: "other")
        context.service.syncNow()
        XCTAssertEqual(context.service.status, .conflict)
        context.store.updateTaskTitle(id: task.id, title: "Latest local edit")
        context.service.resolveConflict(.useRemote)

        let backups = try FileManager.default.contentsOfDirectory(at: context.syncFolderURL.appendingPathComponent("Conflict Backups"), includingPropertiesForKeys: nil)
        let backup = try readArchive(at: XCTUnwrap(backups.first))
        XCTAssertEqual(backup.lists.first?.tasks.first?.title, "Latest local edit")
        XCTAssertEqual(context.store.task(id: task.id)?.title, "Cloud edit")
    }

    func testLegacyMarkdownEditOlderThanSnapshotIsPreservedAsConflict() throws {
        let context = try makeContext(debounceInterval: 100)
        defer { context.service.disableSync() }
        let task = createTask(in: context.store, title: "Original")
        try context.service.enableSync(at: context.syncFolderURL)
        let file = try markdownFile(in: context.syncFolderURL, taskID: task.id)
        let legacyEdit = try String(contentsOf: file, encoding: .utf8)
            .components(separatedBy: "\n")
            .filter { !$0.hasPrefix("today_md_baseline:") }
            .joined(separator: "\n")
            .replacingOccurrences(of: "title: \"Original\"", with: "title: \"Legacy edit\"")
        try legacyEdit.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: file.path)
        context.service.syncNow()

        XCTAssertEqual(context.service.status, .conflict)
        XCTAssertEqual(context.store.task(id: task.id)?.title, "Original")
        context.service.resolveConflict(.useRemote)
        XCTAssertEqual(context.store.task(id: task.id)?.title, "Legacy edit")
        context.service.syncNow()
        XCTAssertEqual(context.service.status, .idle)
    }

    func testUndoDeletionRestoresTaskAcrossSyncAndRestart() throws {
        let context = try makeContext(debounceInterval: 100)
        defer { context.service.disableSync() }
        let task = createTask(in: context.store, title: "Restore me")
        try context.service.enableSync(at: context.syncFolderURL)
        let undo = UndoManager()
        undo.groupsByEvent = false
        context.store.configureUndoManager(undo)
        undo.beginUndoGrouping()
        context.store.deleteTask(id: task.id)
        undo.endUndoGrouping()
        context.service.syncNow()
        XCTAssertNil(context.store.task(id: task.id))
        undo.undo()
        context.service.syncNow()
        XCTAssertEqual(context.service.status, .idle)

        let receiver = try makeContext(debounceInterval: 100)
        defer { receiver.service.disableSync() }
        try receiver.service.enableSync(at: context.syncFolderURL)
        XCTAssertEqual(receiver.store.task(id: task.id)?.title, "Restore me")
    }

    private func markdownFile(in folder: URL, taskID: UUID) throws -> URL {
        let files = try FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent("Markdown Archive"), includingPropertiesForKeys: nil)
        return try XCTUnwrap(files.first { $0.lastPathComponent.contains(taskID.uuidString.lowercased()) })
    }

    private func makeContext(debounceInterval: TimeInterval = 0.05) throws -> TestContext {
        let fileManager = FileManager.default
        let rootURL = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)

        let defaultsSuiteName = "today-md.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuiteName)!
        defaults.removePersistentDomain(forName: defaultsSuiteName)

        addTeardownBlock {
            defaults.removePersistentDomain(forName: defaultsSuiteName)
            try? fileManager.removeItem(at: rootURL)
        }

        let store = TodayMdStore(
            databaseURL: rootURL.appendingPathComponent("today-md.sqlite"),
            shouldSeedShowcaseData: false
        )
        let service = TodayMdSyncService(
            userDefaults: defaults,
            debounceInterval: debounceInterval
        )
        service.attach(store: store)

        return TestContext(
            rootURL: rootURL,
            syncFolderURL: rootURL.appendingPathComponent("Sync Folder", isDirectory: true),
            defaults: defaults,
            store: store,
            service: service
        )
    }

    @discardableResult
    private func waitUntil(timeout: TimeInterval, condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }

            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }

        return condition()
    }

    private func createTask(in store: TodayMdStore, title: String, note: String? = nil) -> TaskItem {
        let list = store.addList(name: "Sync", icon: "arrow.triangle.2.circlepath", color: .blue)
        let task = store.addTask(title: title, block: .today, listID: list.id)!
        if let note {
            store.updateTaskNote(id: task.id, content: note)
        }
        return task
    }

    private func syncArchiveURL(in folderURL: URL) -> URL {
        folderURL.appendingPathComponent("today-md-sync.json", isDirectory: false)
    }

    private func readArchive(at url: URL) throws -> TodayMdArchive {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(TodayMdArchive.self, from: Data(contentsOf: url))
    }

    private func writeLegacyArchive(_ archive: TodayMdArchive, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        let data = try encoder.encode(archive)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "syncRevisionID")
        json.removeValue(forKey: "syncUpdatedAt")
        json.removeValue(forKey: "syncUpdatedByDeviceID")
        json.removeValue(forKey: "syncVersionVector")

        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let legacyData = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        try legacyData.write(to: url, options: .atomic)
    }

    private func writeArchive(
        at url: URL,
        updating archive: TodayMdArchive,
        title: String,
        revisionID: String,
        updatedByDeviceID: String,
        versionVector: [String: Int]? = nil
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        let data = try encoder.encode(archive)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["syncRevisionID"] = revisionID
        json["syncUpdatedAt"] = iso8601String(from: Date())
        json["syncUpdatedByDeviceID"] = updatedByDeviceID
        if let versionVector {
            json["syncVersionVector"] = versionVector
        }

        if var lists = json["lists"] as? [[String: Any]],
           var firstList = lists.first,
           var tasks = firstList["tasks"] as? [[String: Any]],
           var firstTask = tasks.first {
            firstTask["title"] = title
            tasks[0] = firstTask
            firstList["tasks"] = tasks
            lists[0] = firstList
            json["lists"] = lists
        } else if var tasks = json["unassignedTasks"] as? [[String: Any]],
                  var firstTask = tasks.first {
            firstTask["title"] = title
            tasks[0] = firstTask
            json["unassignedTasks"] = tasks
        }

        let updatedData = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        try updatedData.write(to: url, options: .atomic)
    }

    private func iso8601String(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

private struct TestContext {
    let rootURL: URL
    let syncFolderURL: URL
    let defaults: UserDefaults
    let store: TodayMdStore
    let service: TodayMdSyncService
}
