import AppKit
import SwiftUI

enum SidebarSelection: Hashable {
    case all
    case list(UUID)
}

extension ListColor {
    // Preserve the chosen swatch in the picker, but keep black symbols visible in dark mode.
    var symbolColor: Color { self == .black ? .primary : color }
}

extension TimeBlock {
    var tint: Color {
        switch self {
        case .today: .orange
        case .thisWeek: .blue
        case .backlog: .secondary
        }
    }
}

enum BoardLayout {
    static let laneSpacing: CGFloat = 12
    static let inset: CGFloat = 18
    static let minimumLaneWidth: CGFloat = 202
    static let minimumInspectorWidth: CGFloat = 360
    static let idealSidebarWidth: CGFloat = 240
    static let minimumWindowWithSidebar = minimumBoardWidth + minimumInspectorWidth + idealSidebarWidth + 1
    static let minimumBoardWidth = CGFloat(TimeBlock.allCases.count) * (minimumLaneWidth + laneSpacing)
        - laneSpacing + 2 * inset

    enum Inspector: Equatable {
        case inline(width: CGFloat)
        case overlay(width: CGFloat)

        var width: CGFloat {
            switch self {
            case .inline(let width), .overlay(let width): width
            }
        }

        var reservedWidth: CGFloat {
            switch self {
            case .inline(let width): width
            case .overlay: 0
            }
        }
    }

    static func inspector(availableWidth: CGFloat, showsWeek: Bool) -> Inspector {
        let preferred = min(
            showsWeek ? 680 : 520,
            max(minimumInspectorWidth, availableWidth * (showsWeek ? 0.42 : 0.34))
        )
        let remaining = availableWidth - minimumBoardWidth
        if remaining >= minimumInspectorWidth {
            return .inline(width: min(preferred, remaining))
        }
        // Keep tasks draggable onto the calendar, even if the lanes have to scroll.
        if showsWeek { return .inline(width: preferred) }
        return .overlay(width: min(460, availableWidth))
    }
}

enum WorkspaceMode: String, CaseIterable, Identifiable {
    case workspace
    // A previous "board" default falls back to Workspace until Kanban is chosen explicitly.
    case board = "kanban"
    case planner

    var id: String { rawValue }

    static func preferred(_ stored: String) -> Self {
        Self(rawValue: stored) ?? .workspace
    }

    var title: String {
        switch self {
        case .workspace:
            return "Workspace"
        case .board:
            return "Kanban"
        case .planner:
            return "Planner"
        }
    }
}

@MainActor
enum TaskVisibilityScope {
    static func tasks(for selection: SidebarSelection, store: TodayMdStore) -> [TaskItem] {
        switch selection {
        case .all:
            return store.allTasks
        case .list(let listID):
            guard let list = store.list(id: listID) else { return [] }
            return list.items.sorted(by: taskSort)
        }
    }
}

enum ContentCalendarVisibilitySelection {
    static func resolvedIdentifiers(from rawValue: String, availableCalendars: [TodayMdCalendarSummary]) -> Set<String> {
        let availableIdentifiers = Set(availableCalendars.map(\.id))
        guard !availableIdentifiers.isEmpty else { return [] }

        let trimmedValue = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedValue.isEmpty else { return availableIdentifiers }

        let selectedIdentifiers = Set(trimmedValue.split(separator: ",").map(String.init))
            .intersection(availableIdentifiers)

        return selectedIdentifiers.isEmpty ? availableIdentifiers : selectedIdentifiers
    }

    static func storedValue(for identifiers: Set<String>, availableCalendars: [TodayMdCalendarSummary]) -> String {
        let availableIdentifiers = Set(availableCalendars.map(\.id))
        guard !availableIdentifiers.isEmpty else { return "" }

        let sanitizedIdentifiers = identifiers.intersection(availableIdentifiers)
        guard !sanitizedIdentifiers.isEmpty, sanitizedIdentifiers.count < availableIdentifiers.count else {
            return ""
        }

        return sanitizedIdentifiers.sorted().joined(separator: ",")
    }
}

struct ShortcutSequenceView: View {
    enum Tone {
        case accent
        case secondary
    }

    let shortcut: String
    var tone: Tone = .accent
    var font: Font = .system(.subheadline, design: .monospaced, weight: .semibold)

    private var tokens: [String] {
        shortcut
            .components(separatedBy: CharacterSet(charactersIn: "-+"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var foregroundColor: Color {
        switch tone {
        case .accent:
            return .blue
        case .secondary:
            return .secondary
        }
    }

    private var backgroundColor: Color {
        switch tone {
        case .accent:
            return Color.blue.opacity(0.10)
        case .secondary:
            return Color.secondary.opacity(0.12)
        }
    }

    private var borderColor: Color {
        switch tone {
        case .accent:
            return Color.blue.opacity(0.18)
        case .secondary:
            return Color.secondary.opacity(0.18)
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                shortcutToken(token)
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private func shortcutToken(_ token: String) -> some View {
        Group {
            if token.caseInsensitiveCompare("cmd") == .orderedSame || token.caseInsensitiveCompare("command") == .orderedSame {
                Image(systemName: "command")
            } else {
                Text(token)
            }
        }
        .font(font)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Capsule()
                .fill(backgroundColor)
        )
        .overlay(
            Capsule()
                .stroke(borderColor, lineWidth: 1)
        )
        .foregroundStyle(foregroundColor)
    }
}
