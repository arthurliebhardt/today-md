import SwiftUI

struct SidebarView: View {
    @Environment(TodayMdStore.self) private var store
    @EnvironmentObject private var presentationState: AppPresentationState
    @EnvironmentObject private var purchaseManager: TodayMdPurchaseManager
    @Binding var selection: SidebarSelection
    let workspaceMode: WorkspaceMode
    let session: WorkspaceSession
    let move: (UUID, WorkspaceGroup) -> Void

    @State private var editor: ListEditor?
    @State private var nextColor: ListColor = .blue

    private enum ListEditor: Identifiable {
        case create
        case edit(TaskList)

        var id: UUID? {
            switch self {
            case .create: nil
            case .edit(let list): list.id
            }
        }
    }

    private let availableIcons = [
        "checklist", "person", "briefcase", "house", "folder",
        "calendar", "book", "graduationcap", "heart", "star",
        "bolt", "cart", "fork.knife", "leaf", "music.note",
        "gamecontroller", "dumbbell", "airplane", "tag", "paintpalette"
    ]

    var body: some View {
        List {
            if workspaceMode == .workspace {
                ForEach(WorkspacePage.allCases) { page in
                    let count = store.allTasks.filter { !$0.isDone && WorkspacePage.page(for: $0.workspaceGroup) == page }.count
                    sidebarRow(
                        title: page.title,
                        icon: page.icon,
                        color: page == .today ? .orange : .primary,
                        count: page == .logbook ? nil : count,
                        target: .all,
                        page: page
                    )
                    .dropDestination(for: TaskItemTransfer.self) { items, _ in
                        guard page != .logbook, let item = items.first else { return false }
                        move(item.id, page == .today ? .upNext : page.captureGroup)
                        return true
                    }
                }
            } else {
                sidebarRow(
                    title: "All Tasks", icon: "tray.2", color: .primary,
                    count: store.allTasks.filter { !$0.isDone }.count, target: .all
                )
            }

            Section(workspaceMode == .workspace ? "Projects" : "Lists") {
                ForEach(store.lists.sorted(by: { $0.sortOrder < $1.sortOrder })) { list in
                    listRow(list)
                }

                Button(action: presentListCreation) {
                    Label(workspaceMode == .workspace ? "New Project" : "New List", systemImage: "plus")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button(action: { presentationState.presentKeyboardShortcuts() }) {
                HStack {
                    Label("Shortcuts", systemImage: "keyboard")
                    Spacer()
                    Text("⌘/").font(.callout)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Keyboard Shortcuts (⌘/)")
        }
        .navigationSplitViewColumnWidth(min: 182, ideal: BoardLayout.idealSidebarWidth, max: 260)
        .sheet(item: $editor) { mode in
            switch mode {
            case .create:
                ListEditorSheet(icons: availableIcons, isProject: workspaceMode == .workspace, color: nextColor, save: addList)
            case .edit(let list):
                ListEditorSheet(icons: availableIcons, isProject: workspaceMode == .workspace, color: list.listColor, list: list) { name, icon, color in
                    store.updateList(id: list.id, name: name, icon: icon, color: color)
                }
            }
        }
    }

    private func sidebarRow(
        title: String, icon: String, color: Color, count: Int?, target: SidebarSelection, page: WorkspacePage? = nil
    ) -> some View {
        let isSelected = selection == target && !store.hasActiveSearch && (page == nil || session.page == page)
        return Button {
            store.searchText = ""
            if let page { session.page = page }
            selection = target
        } label: {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(color)
                    .frame(width: 20)
                Text(title)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let count, count > 0 {
                    Text(count, format: .number)
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .font(.system(size: 14))
            .frame(minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(count.map { "\($0) open tasks" } ?? "")
        .listRowBackground(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.16) : .clear)
                .padding(.horizontal, 7)
        )
    }

    private func listRow(_ list: TaskList) -> some View {
        sidebarRow(
            title: list.name,
            icon: list.icon,
            color: list.listColor.symbolColor,
            count: list.items.filter { !$0.isDone }.count,
            target: .list(list.id)
        )
        .dropDestination(for: TaskItemTransfer.self) { items, _ in
            for item in items { store.assignTask(id: item.id, toListID: list.id) }
            return !items.isEmpty
        }
        .contextMenu {
            Button(workspaceMode == .workspace ? "Edit Project…" : "Edit List…") {
                editor = .edit(list)
            }
            Menu("Color") {
                ForEach(ListColor.allCases) { color in
                    Button(action: {
                        store.updateList(id: list.id, name: list.name, icon: list.icon, color: color)
                    }) {
                        colorMenuItemLabel(color)
                    }
                }
            }
            Menu("Icon") {
                ForEach(availableIcons, id: \.self) { icon in
                    Button(action: {
                        store.updateList(id: list.id, name: list.name, icon: icon, color: list.listColor)
                    }) {
                        Label(Self.iconLabel(for: icon), systemImage: list.icon == icon ? "checkmark.circle.fill" : icon)
                    }
                }
            }
            Divider()
            Button("Delete", role: .destructive) {
                if case .list(let selectedID) = selection, selectedID == list.id {
                    selection = .all
                }
                store.deleteList(id: list.id)
            }
        }
    }

    private func addList(name: String, icon: String, color: ListColor) {
        guard purchaseManager.authorizeListCreation(
            currentListCount: store.lists.count,
            currentTaskCount: store.allTasks.count
        ) else { return }
        let list = store.addList(name: name, icon: icon, color: color)
        store.searchText = ""
        selection = .list(list.id)
        let colors = ListColor.allCases
        if let index = colors.firstIndex(of: color) {
            nextColor = colors[(index + 1) % colors.count]
        }
    }

    private func presentListCreation() {
        guard purchaseManager.authorizeListCreation(
            currentListCount: store.lists.count,
            currentTaskCount: store.allTasks.count
        ) else { return }
        editor = .create
    }

    fileprivate static func iconLabel(for icon: String) -> String {
        switch icon {
        case "checklist": return "Checklist"
        case "person": return "Personal"
        case "briefcase": return "Work"
        case "house": return "Home"
        case "folder": return "Folder"
        case "calendar": return "Calendar"
        case "book": return "Book"
        case "graduationcap": return "Study"
        case "heart": return "Health"
        case "star": return "Star"
        case "bolt": return "Urgent"
        case "cart": return "Shopping"
        case "fork.knife": return "Food"
        case "leaf": return "Nature"
        case "music.note": return "Music"
        case "gamecontroller": return "Games"
        case "dumbbell": return "Fitness"
        case "airplane": return "Travel"
        case "tag": return "Tagged"
        case "paintpalette": return "Creative"
        default: return icon
        }
    }

    private func colorMenuItemLabel(_ color: ListColor) -> some View {
        Label {
            Text(color.label)
        } icon: {
            Image(nsImage: colorMenuSwatchImage(color))
        }
    }

    private func colorMenuSwatchImage(_ color: ListColor) -> NSImage {
        let size = NSSize(width: 12, height: 12)
        let image = NSImage(size: size)

        image.lockFocus()

        let rect = NSRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(ovalIn: rect)
        let fillColor = NSColor(color.color)
        let strokeOpacity: CGFloat = [.yellow, .black].contains(color) ? 0.22 : 0.08

        fillColor.setFill()
        path.fill()

        NSColor.labelColor.withAlphaComponent(strokeOpacity).setStroke()
        path.lineWidth = 0.5
        path.stroke()

        image.unlockFocus()
        image.isTemplate = false

        return image
    }
}

private struct ListEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let icons: [String]
    let isEditing: Bool
    let isProject: Bool
    let save: (String, String, ListColor) -> Void
    @State private var name: String
    @State private var icon: String
    @State private var color: ListColor

    init(icons: [String], isProject: Bool, color: ListColor, list: TaskList? = nil, save: @escaping (String, String, ListColor) -> Void) {
        self.icons = icons
        self.isProject = isProject
        self.save = save
        isEditing = list != nil
        _name = State(initialValue: list?.name ?? "")
        _icon = State(initialValue: list?.icon ?? "checklist")
        _color = State(initialValue: color)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(isEditing ? (isProject ? "Edit Project" : "Edit List") : (isProject ? "New Project" : "New List")).font(.title2.bold())

            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title2.weight(.medium))
                    .foregroundStyle(color.symbolColor)
                    .frame(width: 38, height: 38)
                    .background(color.symbolColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                TextField(isProject ? "Project name" : "List name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .onSubmit(submit)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Color").font(.headline)
                HStack(spacing: 4) {
                    ForEach(ListColor.allCases) { choice in
                        Button { color = choice } label: {
                            Circle()
                                .fill(choice.color)
                                .frame(width: 22, height: 22)
                                .overlay {
                                    if choice == color {
                                        Image(systemName: "checkmark")
                                            .font(.caption.bold())
                                            .foregroundStyle(choice == .yellow ? .black : .white)
                                    }
                                }
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(choice.label)
                        .accessibilityAddTraits(choice == color ? .isSelected : [])
                        .help(choice.label)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Icon").font(.headline)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 4), count: 10), spacing: 5) {
                    ForEach(icons, id: \.self) { symbol in
                        Button { icon = symbol } label: {
                            Image(systemName: symbol)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(icon == symbol ? color.symbolColor : .primary)
                                .frame(width: 32, height: 32)
                                .background(
                                    (icon == symbol ? color.symbolColor : .primary).opacity(icon == symbol ? 0.16 : 0.04),
                                    in: RoundedRectangle(cornerRadius: 7)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(SidebarView.iconLabel(for: symbol))
                        .accessibilityAddTraits(icon == symbol ? .isSelected : [])
                        .help(SidebarView.iconLabel(for: symbol))
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isEditing ? "Save" : (isProject ? "Create Project" : "Create List"), action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 400)
    }

    private func submit() {
        guard !trimmedName.isEmpty else { return }
        save(trimmedName, icon, color)
        dismiss()
    }
}
