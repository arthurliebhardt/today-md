import Foundation

/// Only store refinements to the three existing lanes. Older tasks need no migration of their lane.
struct TaskPlan: Codable, Equatable {
    enum Placement: String, Codable {
        case later, inbox
    }

    var placement: Placement?
    var estimateMinutes: Int?
    var completedAt: Date?
    var sourceTaskID: UUID?

    var nonEmpty: TaskPlan? { self == TaskPlan() ? nil : self }
}

extension TaskPlan {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        placement = try values.decodeIfPresent(Placement.self, forKey: .placement)
        let minutes = try values.decodeIfPresent(Int.self, forKey: .estimateMinutes)
        estimateMinutes = minutes.flatMap { (1...1440).contains($0) ? $0 : nil }
        completedAt = try values.decodeIfPresent(Date.self, forKey: .completedAt)
        sourceTaskID = try values.decodeIfPresent(UUID.self, forKey: .sourceTaskID)
    }
}

enum WorkspaceGroup: String, CaseIterable, Identifiable {
    case upNext, later, thisWeek, backlog, inbox

    var id: String { rawValue }
    var title: String {
        switch self {
        case .upNext: "Up next"
        case .later: "Later"
        case .thisWeek: "This Week"
        case .backlog: "Backlog"
        case .inbox: "Inbox"
        }
    }

    var block: TimeBlock {
        switch self {
        case .upNext, .later: .today
        case .thisWeek: .thisWeek
        case .backlog, .inbox: .backlog
        }
    }

    var placement: TaskPlan.Placement? {
        switch self {
        case .later: .later
        case .inbox: .inbox
        default: nil
        }
    }

    var icon: String { self == .inbox ? "tray" : block.icon }
}

extension TaskItem {
    var workspaceGroup: WorkspaceGroup {
        switch block {
        case .today: plan.placement == .later ? .later : .upNext
        case .thisWeek: .thisWeek
        case .backlog: plan.placement == .inbox ? .inbox : .backlog
        }
    }
}

enum WorkspacePage: String, CaseIterable, Identifiable {
    case inbox, today, thisWeek, backlog, logbook

    var id: String { rawValue }
    var title: String {
        switch self {
        case .inbox: "Inbox"
        case .today: "Today"
        case .thisWeek: "This Week"
        case .backlog: "Backlog"
        case .logbook: "Logbook"
        }
    }

    var icon: String {
        switch self {
        case .inbox: "tray"
        case .today: "sun.max.fill"
        case .thisWeek: "calendar"
        case .backlog: "square.3.layers.3d"
        case .logbook: "book"
        }
    }

    var captureGroup: WorkspaceGroup {
        switch self {
        case .inbox, .logbook: .inbox
        case .today: .later
        case .thisWeek: .thisWeek
        case .backlog: .backlog
        }
    }

    static func page(for group: WorkspaceGroup) -> Self {
        switch group {
        case .inbox: .inbox
        case .upNext, .later: .today
        case .thisWeek: .thisWeek
        case .backlog: .backlog
        }
    }
}

struct WorkspaceCapture: Equatable {
    var title: String
    var group: WorkspaceGroup
    var listID: UUID?
    var minutes: Int?
    var sourceTaskID: UUID?

    static func parse(_ raw: String, defaultGroup: WorkspaceGroup, listID: UUID?, lists: [TaskList]) -> Self? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var draft = Self(title: trimmed, group: defaultGroup, listID: listID)
        var words = trimmed.split(whereSeparator: \.isWhitespace)
        // Only consume unambiguous trailing tokens. Unknown tags and ordinary prose stay intact.
        while words.count > 1, let word = words.last?.lowercased() {
            if let group = tags[word] {
                draft.group = group
            } else if word.hasPrefix("#") {
                let matches = lists.filter {
                    $0.name.lowercased().replacingOccurrences(of: " ", with: "-") == word.dropFirst()
                }
                guard matches.count == 1 else { break }
                draft.listID = matches[0].id
            } else if let minutes = parseDuration(word) {
                draft.minutes = minutes
            } else {
                break
            }
            words.removeLast()
            if let end = words.last?.endIndex { draft.title = String(trimmed[..<end]) }
        }
        return draft
    }

    static let tags: [String: WorkspaceGroup] = [
        "@next": .upNext, "@today": .later, "@later": .later,
        "@week": .thisWeek, "@backlog": .backlog, "@inbox": .inbox,
    ]

    private static func parseDuration(_ text: String) -> Int? {
        guard let suffix = text.last, suffix == "m" || suffix == "h",
            let value = Int(text.dropLast()), (1...1440).contains(value)
        else { return nil }
        let minutes = value * (suffix == "h" ? 60 : 1)
        return minutes <= 1440 ? minutes : nil
    }

    static func duration(_ minutes: Int) -> String {
        let hours = minutes / 60
        let remainder = minutes % 60
        if hours == 0 { return "\(minutes)m" }
        return remainder == 0 ? "\(hours)h" : "\(hours)h \(remainder)m"
    }
}

/// A log is ordinary, searchable Markdown at the end of the task. Unrecognized text
/// stays in the editor, including user-authored sections with the same heading.
struct TaskDocument: Equatable {
    struct Update: Equatable {
        let date: Date
        var text: String
    }

    var body: String
    var updates: [Update] = []
    private static let heading = "## Work log\n\n"

    init(markdown: String) {
        body = markdown
        guard let heading = markdown.range(of: Self.heading, options: .backwards) else { return }
        let prefix = markdown[..<heading.lowerBound]
        guard prefix.isEmpty || prefix.hasSuffix("\n\n") else { return }
        var entries: [Update] = []
        let lines = markdown[heading.upperBound...].trimmingCharacters(in: .newlines)
        for line in lines.split(separator: "\n", omittingEmptySubsequences: false) {
            guard line.hasPrefix("- "), let space = line.dropFirst(2).firstIndex(of: " "),
                let date = try? Date(
                    String(line[line.index(line.startIndex, offsetBy: 2)..<space]), strategy: .iso8601)
            else {
                return
            }
            entries.append(Update(date: date, text: String(line[line.index(after: space)...])))
        }
        guard !entries.isEmpty else { return }
        updates = entries
        body = String(prefix.dropLast(2))
    }

    var markdown: String {
        guard !updates.isEmpty else { return body }
        let lines = updates.map { "- \($0.date.ISO8601Format()) \($0.text)" }
        return (body.isEmpty ? "" : body + "\n\n") + Self.heading + lines.joined(separator: "\n")
    }

    mutating func record(_ text: String, at date: Date = Date(), replacing index: Int? = nil) {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return }
        if let index {
            guard updates.indices.contains(index) else { return }
            updates[index].text = line
        } else {
            updates.append(Update(date: date, text: line))
        }
    }
}
