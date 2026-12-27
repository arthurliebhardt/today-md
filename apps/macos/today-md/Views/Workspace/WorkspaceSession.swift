import AppKit
import SwiftUI

@MainActor @Observable
final class WorkspaceSession {
    enum Focus: Equatable {
        case capture
        case notes(UUID)
        case update(UUID)
    }

    var page: WorkspacePage = .today
    var writing = false
    var focus: Focus?
    var captureDraft = ""
    var updateDrafts: [UUID: String] = [:]
    var collapsed: Set<WorkspaceGroup> = []
    var doneExpanded = true

    func tasks(store: TodayMdStore, selection: SidebarSelection) -> [TaskItem] {
        if store.hasActiveSearch { return store.rankedTasks(store.allTasks) }
        let tasks: [TaskItem]
        switch selection {
        case .list(let id):
            tasks = store.list(id: id)?.items.sorted(by: taskSort) ?? []
        case .all:
            guard page != .logbook else { return [] }
            tasks = store.allTasks.filter { WorkspacePage.page(for: $0.workspaceGroup) == page }
        }
        let open = tasks.filter { !$0.isDone }
        return WorkspaceGroup.allCases.flatMap { group in open.filter { $0.workspaceGroup == group } }
            + tasks.filter(\.isDone)
    }

    func reveal(_ task: TaskItem) {
        collapsed.remove(task.workspaceGroup)
        if task.isDone { doneExpanded = true }
    }
}

struct WorkspaceGlassBar<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer {
                content()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .glassEffect(.regular, in: .capsule)
            }
        } else {
            content()
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
        }
    }
}

struct WorkspaceSearch: ViewModifier {
    @Bindable var store: TodayMdStore
    @Binding var presented: Bool
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        let searchable = content.searchable(
            text: $store.searchText,
            isPresented: $presented,
            placement: .toolbar,
            prompt: "Search tasks and notes"
        )
        if #available(macOS 15, *) {
            searchable
                .searchFocused($focused)
                .onChange(of: presented) { _, value in focused = value }
        } else {
            searchable
        }
    }
}

struct WorkspaceSplitSizing {
    static let dividerWidth: CGFloat = 1
    static let minimumEditorWidth: CGFloat = 360
    static let minimumListWidth: CGFloat = 280

    let availableWidth: CGFloat
    let preferredWidth: Double?

    func listWidth(translation: CGFloat = 0) -> CGFloat {
        let automatic = min(490, max(324, availableWidth * 0.405))
        let maximum = max(0, availableWidth - Self.dividerWidth - Self.minimumEditorWidth)
        func clamp(_ width: CGFloat) -> CGFloat {
            min(maximum, max(Self.minimumListWidth, width))
        }
        // Start at the visible divider even when a smaller window has constrained the saved width.
        let start = clamp(preferredWidth.map { CGFloat($0) } ?? automatic)
        return clamp(start + translation)
    }
}

struct WorkspaceSplit<ListPane: View, Editor: View>: View {
    @AppStorage(TodayMdPreferenceKey.workspaceListWidth) private var preferredWidth: Double?
    @Environment(\.layoutDirection) private var layoutDirection
    @GestureState private var translation: CGFloat = 0
    @State private var hovering = false

    let showsList: Bool
    @ViewBuilder let taskList: () -> ListPane
    @ViewBuilder let editor: () -> Editor

    var body: some View {
        GeometryReader { proxy in
            let sizing = WorkspaceSplitSizing(availableWidth: proxy.size.width, preferredWidth: preferredWidth)
            HStack(spacing: 0) {
                if showsList {
                    taskList()
                        .frame(width: sizing.listWidth(translation: translation))
                    divider(sizing)
                        .frame(width: WorkspaceSplitSizing.dividerWidth)
                        .zIndex(1)
                }
                editor()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
    }

    private func divider(_ sizing: WorkspaceSplitSizing) -> some View {
        let direction: CGFloat = layoutDirection == .rightToLeft ? -1 : 1
        return Rectangle()
            .fill(hovering || translation != 0 ? Color.accentColor : Color(nsColor: .separatorColor))
            .frame(width: WorkspaceSplitSizing.dividerWidth)
            .frame(width: 11)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .resizePointer()
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .updating($translation) { drag, offset, _ in
                        offset = direction * drag.translation.width
                    }
                    .onEnded { drag in
                        let width = sizing.listWidth(translation: direction * drag.translation.width)
                        if width != sizing.listWidth() { preferredWidth = Double(width.rounded()) }
                    }
            )
            .onTapGesture(count: 2) { preferredWidth = nil }
            .help("Drag to resize the task list and editor. Double-click to reset.")
            .accessibilityElement()
            .accessibilityLabel("Task list width")
            .accessibilityValue("\(Int(sizing.listWidth(translation: translation))) points")
            .accessibilityAdjustableAction { action in
                switch action {
                case .increment: preferredWidth = Double(sizing.listWidth(translation: 20))
                case .decrement: preferredWidth = Double(sizing.listWidth(translation: -20))
                @unknown default: break
                }
            }
            .accessibilityAction(named: "Reset width") { preferredWidth = nil }
    }
}

private extension View {
    @ViewBuilder
    func resizePointer() -> some View {
        if #available(macOS 15, *) {
            pointerStyle(.columnResize)
        } else {
            onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() }
                else { NSCursor.pop() }
            }
        }
    }
}
