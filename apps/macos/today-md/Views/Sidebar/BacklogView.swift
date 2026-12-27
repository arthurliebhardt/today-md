import SwiftUI

struct AllTasksView: View {
    let tasks: [TaskItem]
    let selectedTaskIDs: Set<UUID>
    @Binding var doneSectionExpanded: Bool
    @Binding var showsWeek: Bool
    let onSelect: (TaskItem, Bool) -> Void
    let onMove: (UUID, TimeBlock) -> Void
    let onMarkDone: (UUID) -> Void
    let onDelete: (TaskItem) -> Void
    let onToggle: (TaskItem) -> Void
    let onReorderActive: (UUID, UUID?) -> Void

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(tasks.count == 1 ? "1 result" : "\(tasks.count) results")
                    .font(.title2.bold())
                Spacer()
                WeekButton(showsWeek: $showsWeek)
                    .controlSize(.large)
            }
            .padding(.horizontal, 10)
            if tasks.isEmpty {
                ContentUnavailableView.search
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TaskColumnView(
                    tasks: tasks,
                    context: .search,
                    selectedTaskIDs: selectedTaskIDs,
                    doneSectionExpanded: $doneSectionExpanded,
                    onSelect: onSelect,
                    onMove: onMove,
                    onMarkDone: onMarkDone,
                    onDelete: onDelete,
                    onToggle: onToggle,
                    onReorderActive: onReorderActive
                )
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, BoardLayout.inset)
    }
}
