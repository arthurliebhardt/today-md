import SwiftUI

struct BoardView: View {
    let tasks: (TimeBlock) -> [TaskItem]
    let doneSectionExpanded: (TimeBlock) -> Binding<Bool>
    let selectedTaskIDs: Set<UUID>
    @Binding var focusedBlock: TimeBlock?
    let onSelect: (TaskItem, Bool) -> Void
    let onAdd: (String, TimeBlock) -> Void
    let onMove: (UUID, TimeBlock) -> Void
    let onMoveToDone: (UUID, TimeBlock) -> Void
    let onReorderInBlock: (UUID, TimeBlock, UUID?) -> Void
    let onDelete: (TaskItem) -> Void
    let onToggle: (TaskItem) -> Void
    let showsListBadge: Bool
    @Binding var showsWeek: Bool

    @State private var collapsed: Set<TimeBlock> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isFocusTodayActive: Bool {
        collapsed.contains(.backlog) && collapsed.contains(.thisWeek)
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                TimelineView(.everyMinute) { context in
                    Text(context.date, format: .dateTime.weekday(.wide).day().month(.wide))
                        .font(.system(size: 23, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                Spacer(minLength: 4)
                Button {
                    if isFocusTodayActive {
                        collapsed.removeAll()
                    } else {
                        focusedBlock = .today
                        collapsed = [.thisWeek, .backlog]
                    }
                } label: {
                    Label(
                        isFocusTodayActive ? "Show All Lanes" : "Focus Today",
                        systemImage: isFocusTodayActive ? "rectangle.3.group" : "scope"
                    )
                }
                .help(isFocusTodayActive ? "Expand This Week and Backlog" : "Collapse This Week and Backlog")
                WeekButton(showsWeek: $showsWeek)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .padding(.horizontal, BoardLayout.inset)

            GeometryReader { proxy in
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: BoardLayout.laneSpacing) {
                        ForEach(TimeBlock.allCases) { block in
                            lane(block)
                        }
                    }
                    .frame(width: max(BoardLayout.minimumBoardWidth, proxy.size.width) - 2 * BoardLayout.inset,
                           height: proxy.size.height)
                    .padding(.horizontal, BoardLayout.inset)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: collapsed)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
        }
        .padding(.vertical, BoardLayout.inset)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func lane(_ block: TimeBlock) -> some View {
        let items = tasks(block)
        let isCollapsed = collapsed.contains(block)
        return LaneView(
            block: block,
            count: items.filter { !$0.isDone }.count,
            isFocused: focusedBlock == block,
            isCollapsed: isCollapsed,
            toggleCollapse: {
                if isCollapsed {
                    collapsed.remove(block)
                    focusedBlock = block
                } else {
                    collapsed.insert(block)
                    if focusedBlock == block { focusedBlock = .today }
                }
            },
            onFocus: { focusedBlock = block },
            onMove: { onMove($0, block) }
        ) {
            TaskColumnView(
                tasks: items,
                context: .board(showsList: showsListBadge),
                selectedTaskIDs: selectedTaskIDs,
                doneSectionExpanded: doneSectionExpanded(block),
                onSelect: onSelect,
                onMove: onMove,
                onMarkDone: { onMoveToDone($0, block) },
                onDelete: onDelete,
                onToggle: onToggle,
                onReorderActive: { onReorderInBlock($0, block, $1) },
                onAdd: { onAdd($0, block) }
            )
        }
    }
}

private struct LaneView<Content: View>: View {
    let block: TimeBlock
    let count: Int
    let isFocused: Bool
    let isCollapsed: Bool
    let toggleCollapse: () -> Void
    let onFocus: () -> Void
    let onMove: (UUID) -> Void
    @ViewBuilder let content: () -> Content

    @State private var targeted = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Group {
            if isCollapsed {
                Button(action: toggleCollapse) {
                    VStack(spacing: 12) {
                        icon
                        countLabel
                        Spacer()
                        Image(systemName: "chevron.left").foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 16)
                    .frame(width: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Expand \(block.label), \(count) open tasks")
                .help("Expand \(block.label)")
            } else {
                VStack(spacing: 0) {
                    header
                    content()
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture(perform: onFocus)
            }
        }
        .background {
            shape.fill(Color.primary.opacity(0.045))
            if isFocused { shape.fill(block.tint.opacity(0.045)) }
            if targeted { shape.fill(block.tint.opacity(0.12)) }
        }
        .overlay {
            shape.strokeBorder(
                borderColor,
                lineWidth: targeted ? 2 : 1
            )
            .allowsHitTesting(false)
        }
        .dropDestination(for: TaskItemTransfer.self) { items, _ in
            for item in items { onMove(item.id) }
            return !items.isEmpty
        } isTargeted: { targeted = $0 }
    }

    private var borderColor: Color {
        if targeted { return block.tint }
        if contrast == .increased { return .primary.opacity(0.45) }
        return isFocused ? block.tint.opacity(0.25) : .primary.opacity(0.055)
    }

    private var header: some View {
        HStack(spacing: 8) {
            icon
            Text(block.label)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
            countLabel
            Spacer(minLength: 0)
            if block != .today {
                Button(action: toggleCollapse) {
                    Image(systemName: "chevron.right.2")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Collapse \(block.label)")
                .accessibilityLabel("Collapse \(block.label)")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(height: 48)
    }

    private var icon: some View {
        Image(systemName: block.icon)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(block.tint)
            .frame(width: 20)
            .accessibilityHidden(true)
    }

    private var countLabel: some View {
        Text(count, format: .number)
            .font(.callout.weight(.medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .frame(minWidth: 21, minHeight: 20)
            .background((isFocused ? block.tint : .primary).opacity(isFocused ? 0.18 : 0.055), in: Capsule())
            .accessibilityLabel("\(count) open tasks")
    }
}

struct WeekButton: View {
    @Binding var showsWeek: Bool

    var body: some View {
        Toggle(isOn: $showsWeek) {
            Label("Week", systemImage: "calendar")
        }
        .toggleStyle(.button)
        .help(showsWeek ? "Hide the week calendar" : "Show the week calendar")
    }
}
