import SwiftUI

enum ChecklistDraftPersistence {
    @MainActor
    static func commit(_ draft: inout String, taskID: UUID, store: TodayMdStore) {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        store.addChecklistItem(taskID: taskID, title: trimmed)
        draft = ""
    }
}

struct ChecklistSection: View {
    @Environment(TodayMdStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    let task: TaskItem

    @State private var newItemTitle = ""
    @State private var isExpanded = true

    private var items: [MarkdownChecklistItem] { task.checklistItems }

    private var doneCount: Int { items.filter(\.isChecked).count }
    private var activeItems: [MarkdownChecklistItem] { items.filter { !$0.isChecked } }
    private var doneItems: [MarkdownChecklistItem] { items.filter { $0.isChecked } }
    private var searchQuery: SearchPresentationQuery { SearchPresentationQuery(store.searchText) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 10)
                        Text("Checklist")
                            .font(.headline)
                    }
                }
                .buttonStyle(.plain)
                Spacer()
                if !items.isEmpty {
                    ProgressView(value: Double(doneCount), total: Double(items.count))
                        .progressViewStyle(.linear)
                        .tint(.green)
                        .frame(width: 68)
                        .accessibilityLabel("Checklist progress")
                    Text("\(doneCount)/\(items.count)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if isExpanded {
                ForEach(activeItems) { item in
                    checkRow(item)
                }

                ForEach(doneItems) { item in
                    checkRow(item)
                }

                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .frame(width: 18)
                        .foregroundStyle(.secondary)
                    TextField("Add checklist item", text: $newItemTitle)
                        .textFieldStyle(.plain)
                        .onSubmit { commitDraftItem() }
                }
                .padding(.vertical, 4)
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .inactive, .background:
                commitDraftItem()
            case .active:
                break
            @unknown default:
                break
            }
        }
        .onDisappear {
            commitDraftItem()
        }
    }

    private func checkRow(_ item: MarkdownChecklistItem) -> some View {
        HStack(spacing: 8) {
            Button {
                store.toggleChecklistItem(taskID: task.id, lineIndex: item.lineIndex)
            } label: {
                Image(systemName: item.isChecked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .frame(width: 18)
                    .foregroundStyle(item.isChecked ? .green : .secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(item.isChecked ? "Uncheck \(item.title)" : "Check \(item.title)")

            Text(searchQuery.highlightedText(for: item.title))
                .strikethrough(item.isChecked)
                .foregroundStyle(item.isChecked ? .secondary : .primary)

            Spacer()

            Button {
                store.removeChecklistItem(taskID: task.id, lineIndex: item.lineIndex)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(item.title)")
            .help("Remove checklist item")
        }
        .padding(.vertical, 2)
    }

    private func commitDraftItem() {
        ChecklistDraftPersistence.commit(&newItemTitle, taskID: task.id, store: store)
    }
}
