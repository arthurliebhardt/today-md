import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
enum TodayMdTransferService {
    typealias ImportAuthorization = (TodayMdArchive, ImportMode) -> Bool

    private static var activePanel: NSOpenPanel?

    static func exportData(from store: TodayMdStore) {
        NSApp.activate(ignoringOtherApps: true)

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.title = "Export Tasks"
        panel.message = "Choose where to create the export folder."
        panel.prompt = "Export"

        present(panel) { folderURL in
            guard let folderURL else { return }

            do {
                try exportData(from: store, to: folderURL)
            } catch {
                presentError(title: "Export Failed", error: error)
            }
        }
    }

    static func exportData(from store: TodayMdStore, to folderURL: URL) throws {
        try withSecurityScopedAccess(to: folderURL) {
            let timestamp = Date()
            let exportFolderURL = folderURL.appendingPathComponent(
                defaultExportFolderName(for: timestamp),
                isDirectory: true
            )
            try FileManager.default.createDirectory(
                at: exportFolderURL,
                withIntermediateDirectories: true,
                attributes: nil
            )

            let exportBaseName = defaultExportBasename(for: timestamp)
            let exportURL = exportFolderURL.appendingPathComponent("\(exportBaseName).json")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601

            let data = try encoder.encode(store.makeArchive())
            try data.write(to: exportURL, options: .atomic)

            let markdownFolderURL = exportFolderURL.appendingPathComponent("\(exportBaseName)-markdown", isDirectory: true)
            try TodayMdMarkdownArchiveService.exportNotes(for: store.allTasks, to: markdownFolderURL)
        }
    }

    static func importData(
        into store: TodayMdStore,
        authorization: ImportAuthorization? = nil
    ) {
        NSApp.activate(ignoringOtherApps: true)

        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.title = "Import Tasks"
        panel.message = "Choose the JSON backup file to import."
        panel.prompt = "Import File"

        present(panel) { url in
            guard let url else { return }

            do {
                guard let mode = chooseImportMode() else { return }
                try importData(into: store, from: url, mode: mode, authorization: authorization)
            } catch {
                presentError(title: "Import Failed", error: error)
            }
        }
    }

    static func importData(
        into store: TodayMdStore,
        from url: URL,
        mode: ImportMode,
        authorization: ImportAuthorization? = nil
    ) throws {
        try withSecurityScopedAccess(to: url) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601

            let data = try Data(contentsOf: url)
            let archive = try decoder.decode(TodayMdArchive.self, from: data)
            guard authorization?(archive, mode) ?? true else { return }
            store.applyImport(archive, mode: mode)
        }
    }

    private static func present(_ panel: NSOpenPanel, completion: @escaping (URL?) -> Void) {
        activePanel = panel

        let finish: (NSApplication.ModalResponse) -> Void = { response in
            let url = response == .OK ? panel.url : nil
            activePanel = nil
            completion(url)
        }

        if let window = presentingWindow() {
            window.makeKeyAndOrderFront(nil)
            panel.beginSheetModal(for: window, completionHandler: finish)
            return
        }

        finish(panel.runModal())
    }

    private static func presentingWindow() -> NSWindow? {
        NSApp.orderedWindows.first { window in
            window.isVisible && !(window is NSPanel)
        }
    }

    private static func withSecurityScopedAccess<T>(to url: URL, operation: () throws -> T) throws -> T {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        return try operation()
    }

    private static func chooseImportMode() -> ImportMode? {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Import Tasks"
        alert.informativeText = "Choose whether to merge the imported data into your existing lists or replace everything currently in the app."
        alert.addButton(withTitle: "Merge")
        alert.addButton(withTitle: "Replace Existing")
        alert.addButton(withTitle: "Cancel")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return .merge
        case .alertSecondButtonReturn:
            return .replaceExisting
        default:
            return nil
        }
    }

    private static func presentError(title: String, error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.runModal()
    }

    private static func defaultExportFolderName(for date: Date) -> String {
        "today-md-eport-\(exportDateString(from: date))"
    }

    private static func defaultExportBasename(for date: Date) -> String {
        "today-md-backup-\(exportDateString(from: date))"
    }

    private static func exportDateString(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        return formatter.string(from: date)
    }
}

enum ImportMode {
    case merge
    case replaceExisting
}

@MainActor
enum TodayMdMarkdownArchiveService {
    private static let activationReconcileDebounce: TimeInterval = 1
    private static var lastArchiveWriteRequestedAt: Date?
    private static var lastArchiveWriteAt: Date?

    // Keep an immutable copy of the fields that generate a local file.
    // The sync fingerprint excludes updated_at, so compare it separately.
    private struct LocalFile {
        let filename: String
        let content: MarkdownTaskContent
        let updatedAt: Date
    }

    private static var localMirror: (directory: URL, files: [UUID: LocalFile])?
    private static let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func reconcileArchive(with store: TodayMdStore) throws {
        try importExternalChanges(into: store)
        // Recheck the directory after importing external changes, including
        // new files whose canonical filenames now contain a task ID.
        localMirror = nil
        try syncNotes(for: store.allTasks)
    }

    static func syncArchiveAfterApplicationDidBecomeActive(with store: TodayMdStore) throws {
        guard shouldImportExternalChangesAfterActivation() else { return }
        try reconcileArchive(with: store)
    }

    static func importExternalChanges(into store: TodayMdStore) throws {
        let directoryURL = try archiveDirectoryURL()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: nil
        )

        let currentArchive = store.makeArchive()
        if let mergedArchive = try TodayMdObsidianBridge.mergedArchive(
            baseArchive: currentArchive,
            markdownDirectoryURL: directoryURL
        ) {
            let currentRevision = try TodayMdObsidianBridge.contentRevisionID(for: currentArchive)
            let mergedRevision = try TodayMdObsidianBridge.contentRevisionID(for: mergedArchive)

            if currentRevision != mergedRevision {
                store.applyMarkdownArchive(mergedArchive)
            }
        }
    }

    static func syncNotes(for tasks: [TaskItem]) throws {
        let directoryURL = try archiveDirectoryURL()
        try syncNotes(for: tasks, to: directoryURL)
    }

    static func syncNotes(for tasks: [TaskItem], to directoryURL: URL) throws {
        markArchiveWriteRequested()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: nil
        )
        try writeNotes(tasks, to: directoryURL, includeSyncBaseline: false)
        lastArchiveWriteAt = Date()
    }

    static func exportNotes(for tasks: [TaskItem], to directoryURL: URL) throws {
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: nil
        )
        try writeNotes(tasks, to: directoryURL, includeSyncBaseline: true)
    }

    private static func writeNotes(
        _ tasks: [TaskItem],
        to directoryURL: URL,
        includeSyncBaseline: Bool
    ) throws {
        // A single directory listing detects missing files without opening or
        // statting every note. Generated names are always lowercase.
        let names = try FileManager.default.contentsOfDirectory(atPath: directoryURL.path)
        let volume = try directoryURL.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        var remaining = volume.volumeSupportsCaseSensitiveNames == false
            ? Set(names.lazy.map { $0.lowercased() })
            : Set(names)

        let previous = localMirror?.directory == directoryURL ? localMirror?.files : nil
        // Do not trust a partially written snapshot if any operation throws.
        if previous != nil { localMirror = nil }
        var next: [UUID: LocalFile] = [:]
        if !includeSyncBaseline { next.reserveCapacity(tasks.count) }
        for task in tasks {
            let content = MarkdownTaskContent(task: task)
            let updatedAt = task.note?.lastModified ?? task.creationDate
            if !includeSyncBaseline, let prior = previous?[task.id],
               prior.content == content, prior.updatedAt == updatedAt,
               remaining.remove(prior.filename) != nil {
                next[task.id] = prior
                continue
            }

            let filename = archiveFilename(for: task)
            let url = directoryURL.appendingPathComponent(filename, isDirectory: false)
            let baseline = includeSyncBaseline ? content.revisionID : nil
            let bytes = Data(renderMarkdown(for: task, baseline: baseline).utf8)
            // A cold start, a fresh export or a sync-folder push can find an
            // identical document on disk. Keep its file identity and mtime.
            let exists = remaining.remove(filename) != nil
            if try !exists || Data(contentsOf: url) != bytes {
                try bytes.write(to: url, options: .atomic)
            }
            if !includeSyncBaseline {
                next[task.id] = LocalFile(filename: filename, content: content, updatedAt: updatedAt)
            }
        }

        // Publish renamed notes before deleting old filenames. During local
        // edits leave new external documents for the next reconciliation.
        if !remaining.isEmpty, !includeSyncBaseline, let previous {
            remaining.formIntersection(previous.values.lazy.map(\.filename))
        }
        for filename in remaining where !filename.hasPrefix(".") && filename.lowercased().hasSuffix(".md") {
            let url = directoryURL.appendingPathComponent(filename, isDirectory: false)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isHiddenKey])
            guard values.isRegularFile == true, values.isHidden != true else { continue }
            try FileManager.default.removeItem(at: url)
        }
        if !includeSyncBaseline {
            localMirror = (directoryURL, next)
        }
    }

    private static func shouldImportExternalChangesAfterActivation(
        referenceDate: Date = Date()
    ) -> Bool {
        let debounceReference = lastArchiveWriteRequestedAt ?? lastArchiveWriteAt
        guard let debounceReference else { return true }
        return referenceDate.timeIntervalSince(debounceReference) >= activationReconcileDebounce
    }

    static func markArchiveWriteRequested(referenceDate: Date = Date()) {
        lastArchiveWriteRequestedAt = referenceDate
    }

    static func archivePath() throws -> String {
        try archiveDirectoryURL().path
    }

    static func revealArchiveFolder() throws {
        let directoryURL = try archiveDirectoryURL()
        NSWorkspace.shared.open(directoryURL)
    }

    private static func archiveDirectoryURL() throws -> URL {
        guard let applicationSupportURL = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw MarkdownArchiveError.applicationSupportUnavailable
        }

        let directoryURL = applicationSupportURL
            .appendingPathComponent("today-md", isDirectory: true)
            .appendingPathComponent("Markdown Archive", isDirectory: true)

        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: nil
        )
        return directoryURL
    }

    private static func archiveFilename(for task: TaskItem) -> String {
        let slug = slugify(task.title)
        return "\(slug)--\(task.id.uuidString.lowercased()).md"
    }

    private static func slugify(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let scalars = value.lowercased().unicodeScalars.map { scalar -> String in
            allowed.contains(scalar) ? String(scalar) : "-"
        }

        let collapsed = scalars.joined()
            .replacingOccurrences(of: "-+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))

        let fallback = collapsed.isEmpty ? "untitled-task" : collapsed
        return String(fallback.prefix(60))
    }

    private static func renderMarkdown(for task: TaskItem, baseline: String?) -> String {
        var lines = [
            "---",
            "task_id: \"\(task.id.uuidString)\"",
            "title: \"\(yamlEscaped(task.title))\"",
            "done: \(task.isDone ? "true" : "false")",
            "list: \"\(yamlEscaped(task.list?.name ?? "Unassigned"))\"",
            "list_id: \"\(task.list?.id.uuidString ?? "")\"",
            "lane: \"\(yamlEscaped(task.block.label))\"",
            "lane_raw: \"\(task.block.rawValue)\"",
            "scheduling_state: \"\(task.schedulingState.rawValue)\"",
            "created_at: \"\(iso8601String(from: task.creationDate))\"",
            "updated_at: \"\(iso8601String(from: task.note?.lastModified ?? task.creationDate))\"",
            "---",
            "",
            task.note?.content ?? ""
        ]

        if let baseline {
            lines.insert("today_md_baseline: \"\(baseline)\"", at: 1)
        }
        return lines.joined(separator: "\n")
    }

    private static func yamlEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func iso8601String(from date: Date) -> String {
        timestampFormatter.string(from: date)
    }
}

private enum MarkdownArchiveError: LocalizedError {
    case applicationSupportUnavailable

    var errorDescription: String? {
        switch self {
        case .applicationSupportUnavailable:
            return "The Application Support folder is unavailable."
        }
    }
}
