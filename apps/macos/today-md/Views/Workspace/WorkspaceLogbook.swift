import SwiftUI

struct WorkspaceLogbook: View {
    let tasks: [TaskItem]
    let onOpen: (TaskItem) -> Void

    private struct Entry: Identifiable {
        let task: TaskItem
        let date: Date
        let text: String?
        let index: Int
        var id: String { "\(task.id)-\(index)" }
    }

    private var entries: [Entry] {
        tasks.flatMap { task in
            var events = TaskDocument(markdown: task.note?.content ?? "").updates.enumerated().map {
                Entry(task: task, date: $1.date, text: $1.text, index: $0)
            }
            if task.isDone {
                events.append(Entry(task: task, date: task.plan.completedAt ?? .distantPast, text: nil, index: -1))
            }
            return events
        }.sorted { $0.date > $1.date }
    }

    var body: some View {
        let days = Dictionary(grouping: entries) { entry in
            entry.date == .distantPast ? Date.distantPast : Calendar.current.startOfDay(for: entry.date)
        }
        if days.isEmpty {
            ContentUnavailableView(
                "Logbook", systemImage: "book",
                description: Text("Task updates and completed tasks will appear here."))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Label("Logbook", systemImage: "book")
                        .font(.largeTitle.bold())
                    ForEach(days.keys.sorted(by: >), id: \.self) { day in
                        Text(
                            day == .distantPast
                                ? "Earlier completions"
                                : day.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
                        )
                        .font(.title2.bold())
                        .padding(.top, 30)
                        .padding(.bottom, 12)
                        ForEach(days[day] ?? []) { entry in
                            Button {
                                onOpen(entry.task)
                            } label: {
                                HStack(alignment: .top, spacing: 14) {
                                    if day != .distantPast {
                                        Text(entry.date, style: .time)
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                            .frame(width: 78, alignment: .trailing)
                                    }
                                    Image(
                                        systemName: entry.text == nil
                                            ? "checkmark.circle.fill" : "clock.arrow.circlepath"
                                    )
                                    .foregroundStyle(entry.text == nil ? Color.green : .orange)
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(entry.task.title.isEmpty ? "Untitled" : entry.task.title).font(
                                            .headline)
                                        Text(entry.text ?? "Completed").foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.up.right").foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 14)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
                .frame(maxWidth: 740)
                .padding(32)
                .frame(maxWidth: .infinity)
            }
        }
    }
}
