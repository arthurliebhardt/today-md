import AppKit
import SwiftUI

enum MarkdownNoteDraftPersistence {
    @MainActor
    static func flush(
        saveTask: inout DispatchWorkItem?,
        markdownText: String,
        taskID: UUID,
        store: TodayMdStore
    ) {
        saveTask?.cancel()
        saveTask = nil
        store.updateTaskNote(id: taskID, content: markdownText)
    }
}

struct MarkdownEditorView: View {
    @Environment(TodayMdStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    let task: TaskItem
    var workspace: WorkspaceEditorActions?

    @State private var updates: [TaskDocument.Update] = []
    @State private var sourceMode = false
    @State private var selectedExcerpt = ""
    @State private var lastLoggedUpdate = 0
    @FocusState private var editingSource: Bool

    @State private var hoveredToolbarButtonID: String?
    @State private var markdownText = ""
    @State private var editorText = ""
    @State private var saveTask: DispatchWorkItem?
    @State private var suppressAutoContinue = false
    @State private var suppressInlineNormalization = false
    @State private var cachedTextView: NSTextView?

    private var searchQuery: SearchPresentationQuery { SearchPresentationQuery(store.searchText) }
    private var matchingNoteExcerpts: [String] { searchQuery.matchingExcerpts(in: markdownText) }

    var body: some View {
        Group {
            if let workspace {
                workspaceEditor(workspace)
            } else {
                inspectorEditor
            }
        }
        .onAppear {
            loadNoteContent(task.note?.content ?? "")
        }
        .onChange(of: task.note?.content) { _, value in
            let current = value ?? ""
            if current != fullMarkdown {
                saveTask?.cancel()
                saveTask = nil
                loadNoteContent(current)
            }
        }
        .onChange(of: editorText) { oldValue, newValue in
            handleEditorChange(oldValue: oldValue, newValue: newValue)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active, saveTask != nil { flushPendingSave() }
        }
        .onDisappear {
            if saveTask != nil { flushPendingSave() }
        }
    }

    private var inspectorEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Notes")
                .font(.headline)

            if !matchingNoteExcerpts.isEmpty {
                searchMatchesView
            }

            VStack(spacing: 0) {
                mdToolbar
                    .padding(4)
                    .frame(maxWidth: .infinity)
                    .background(Color.primary.opacity(0.035))
                Divider()
                editorView
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.primary.opacity(0.12))
                    .allowsHitTesting(false)
            }
        }
    }

    private var fullMarkdown: String {
        guard workspace != nil else { return markdownText }
        var document = TaskDocument(markdown: "")
        document.body = markdownText
        document.updates = updates
        return document.markdown
    }

    private func workspaceEditor(_ actions: WorkspaceEditorActions) -> some View {
        VStack(spacing: 0) {
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        WorkspaceDocumentHeading(task: task, actions: actions)
                        if !matchingNoteExcerpts.isEmpty { searchMatchesView }
                        if sourceMode {
                            TextEditor(text: Binding(
                                get: { markdownText },
                                set: { markdownText = $0; debouncedSave() }
                            ))
                            .font(.system(size: 14, design: .monospaced))
                            .scrollContentBackground(.hidden)
                            .focused($editingSource)
                            .frame(minHeight: 300)
                            .id("notes")
                        } else {
                            editorView.id("notes")
                        }
                        TaskWorkLogView(taskID: task.id, updates: updates, session: actions.session, save: recordUpdate)
                            .id("log")
                    }
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(.horizontal, 34)
                    .padding(.top, 32)
                    .padding(.bottom, 32)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: actions.session.focus, initial: true) { _, target in
                    switch target {
                    case .notes(task.id):
                        reader.scrollTo("notes", anchor: .top)
                        if sourceMode {
                            editingSource = true
                            actions.session.focus = nil
                        } else {
                            focusEditorIfReady(actions.session)
                        }
                    case .update(task.id):
                        reader.scrollTo("log", anchor: .bottom)
                    default: break
                    }
                }
                .onChange(of: cachedTextView) { _, _ in focusEditorIfReady(actions.session) }
                .onChange(of: lastLoggedUpdate) { _, _ in
                    reader.scrollTo("log", anchor: .bottom)
                }
            }

            WorkspaceGlassBar {
                HStack(spacing: 4) {
                    if !sourceMode {
                        ViewThatFits(in: .horizontal) {
                            workspaceToolbar.fixedSize()
                            compactToolbar
                        }
                        mdDivider
                    }
                    if !selectedExcerpt.isEmpty && !sourceMode {
                        Button {
                            createFollowUp(actions)
                        } label: {
                            Label("Follow-up", systemImage: "arrow.turn.down.right")
                        }
                        .buttonStyle(.borderless)
                        .help("Create a linked Inbox task (⌘⇧Return)")
                    }
                    markdownMenu(actions)
                }
                .controlSize(.small)
            }
            .padding(.bottom, 16)
            .padding(.horizontal, 12)
            .padding(.top, 6)
        }
    }

    private func focusEditorIfReady(_ session: WorkspaceSession) {
        guard session.focus == .notes(task.id), let view = cachedTextView else { return }
        DispatchQueue.main.async {
            guard let window = view.window, session.focus == .notes(task.id) else { return }
            window.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
            session.focus = nil
        }
    }

    private var headingMenu: some View {
        Menu("H") {
            ForEach(1...3, id: \.self) { level in
                Button("Heading \(level)") {
                    performToolbarAction { insertPrefix(String(repeating: "#", count: level) + " ") }
                }
            }
        }
        .font(.system(size: 14, weight: .semibold))
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Heading style")
    }

    private var compactToolbar: some View {
        HStack(spacing: 0) {
            headingMenu
            mdBtn(title: "Bold", icon: "bold", shortcut: "⌘B") { wrapSelection("**") }
            mdBtn(title: "Italic", icon: "italic", shortcut: "⌘I") { wrapSelection("_") }
            mdBtn(title: "Checklist Item", icon: "checkmark.square", shortcut: "⌘⇧T") {
                insertPrefix(MarkdownInlineDisplay.uncheckedChecklistDisplayPrefix)
            }
        }
    }

    private var workspaceToolbar: some View {
        HStack(spacing: 2) {
            headingMenu
            mdDivider
            mdBtn(title: "Bold", icon: "bold", shortcut: "⌘B") { wrapSelection("**") }
            mdBtn(title: "Italic", icon: "italic", shortcut: "⌘I") { wrapSelection("_") }
            mdDivider
            mdBtn(title: "Bullet List", icon: "list.bullet", shortcut: "⌘⇧L") {
                insertPrefix(MarkdownInlineDisplay.bulletDisplayPrefix)
            }
            mdBtn(title: "Checklist Item", icon: "checkmark.square", shortcut: "⌘⇧T") {
                insertPrefix(MarkdownInlineDisplay.uncheckedChecklistDisplayPrefix)
            }
            mdBtn(title: "Inline Code", icon: "chevron.left.forwardslash.chevron.right") { wrapSelection("`") }
            mdBtn(title: "Insert Link", icon: "link") { insertLink() }
        }
    }

    private func markdownMenu(_ actions: WorkspaceEditorActions) -> some View {
        Menu(sourceMode ? "Formatted" : "Markdown") {
            Button(sourceMode ? "Show Formatted Text" : "Edit Markdown Source") {
                if sourceMode { loadNoteContent(fullMarkdown) }
                sourceMode.toggle()
            }
            if !sourceMode {
                Button("Create Follow-up from Selection") { createFollowUp(actions) }
                    .disabled(selectedExcerpt.isEmpty)
                Button("Insert Link") { performToolbarAction { insertLink() } }
                Button("Bullet List") { performToolbarAction { insertPrefix(MarkdownInlineDisplay.bulletDisplayPrefix) } }
                Button("Numbered List") { performToolbarAction { insertNumberedList() } }
                Button("Strikethrough") { performToolbarAction { wrapSelection("~~") } }
            }
            Divider()
            Button("Copy Markdown") {
                flushPendingSave()
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(TodayMdMarkdownArchiveService.renderMarkdown(for: task), forType: .string)
            }
            Button("Export Task…") {
                flushPendingSave()
                TodayMdMarkdownArchiveService.saveTask(task)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 5)
    }

    private func insertLink() {
        let text = cachedTextView?.string ?? editorText
        let label = selectedRange(in: text).map { (text as NSString).substring(with: $0.range) } ?? ""
        let snippet = "[\(label.isEmpty ? "Link" : label)](https://)"
        insertSnippetAtCursor(snippet, caretOffset: (snippet as NSString).length - 1)
    }

    private func createFollowUp(_ actions: WorkspaceEditorActions) {
        let title = selectedExcerpt.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        if saveTask != nil { flushPendingSave() }
        actions.onFollowUp(title)
        if let view = cachedTextView {
            view.setSelectedRange(NSRange(location: NSMaxRange(view.selectedRange()), length: 0))
        }
    }

    private func recordUpdate(_ text: String, replacing index: Int?) {
        if saveTask != nil { flushPendingSave() }
        var document = TaskDocument(markdown: fullMarkdown)
        document.record(text, replacing: index)
        updates = document.updates
        lastLoggedUpdate += 1
        store.updateTaskNote(id: task.id, content: document.markdown, registersUndo: true)
    }

    private var mdToolbar: some View {
        HStack(spacing: 0) {
            mdBtn(title: "Heading 1", label: "H1", shortcut: "⌘1") { insertPrefix("# ") }
            mdBtn(title: "Heading 2", label: "H2", shortcut: "⌘2") { insertPrefix("## ") }
            mdBtn(title: "Heading 3", label: "H3", shortcut: "⌘3") { insertPrefix("### ") }

            mdDivider

            mdBtn(title: "Bold", icon: "bold", shortcut: "⌘B") { wrapSelection("**") }
            mdBtn(title: "Italic", icon: "italic", shortcut: "⌘I") { wrapSelection("_") }
            mdBtn(title: "Strikethrough", icon: "strikethrough", shortcut: "⌘⇧S") { wrapSelection("~~") }
            mdBtn(title: "Code Block", icon: "curlybraces", shortcut: "⌘`") {
                insertSnippetAtCursor("\n```\n\n```\n", caretOffset: 5)
            }

            mdDivider

            mdBtn(title: "Bullet List", icon: "list.bullet", shortcut: "⌘⇧L") {
                insertPrefix(MarkdownInlineDisplay.bulletDisplayPrefix)
            }
            mdBtn(title: "Numbered List", icon: "list.number", shortcut: "⌘⇧O") { insertNumberedList() }
            mdBtn(title: "Checklist Item", icon: "checkmark.square", shortcut: "⌘⇧T") {
                insertPrefix(MarkdownInlineDisplay.uncheckedChecklistDisplayPrefix)
            }
            mdBtn(title: "Divider", icon: "minus", shortcut: "⌘⇧D") { appendAtCursor("\n---\n") }
        }
    }

    private var mdDivider: some View {
        Divider()
            .frame(height: 16)
            .padding(.horizontal, 3)
    }

    private var searchMatchesView: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Search matches")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(Array(matchingNoteExcerpts.enumerated()), id: \.offset) { _, excerpt in
                Text(searchQuery.highlightedText(for: excerpt))
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                    )
            }
        }
    }

    private func mdBtn(
        title: String,
        label: String? = nil,
        icon: String? = nil,
        shortcut: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let buttonID = [title, label, icon].compactMap { $0 }.joined(separator: "-")
        let isHovered = hoveredToolbarButtonID == buttonID

        return Button {
            performToolbarAction(action)
        } label: {
            Group {
                if let icon {
                    Image(systemName: icon)
                } else if let label {
                    Text(label)
                }
            }
            .font(.system(size: workspace == nil ? 12 : 14, weight: .medium))
            .frame(minWidth: workspace == nil ? 24 : 30, maxWidth: 34, minHeight: 28)
            .foregroundStyle(isHovered || workspace != nil ? .primary : .secondary)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(isHovered ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(toolbarHelpText(title: title, shortcut: shortcut))
        .accessibilityLabel(title)
        .accessibilityHint(shortcut.map { "Shortcut \($0)" } ?? "")
        .onHover { hovering in
            if hovering {
                hoveredToolbarButtonID = buttonID
            } else if hoveredToolbarButtonID == buttonID {
                hoveredToolbarButtonID = nil
            }
        }
    }

    private func toolbarHelpText(title: String, shortcut: String?) -> String {
        guard let shortcut else { return title }
        return "\(title)\nShortcut: \(shortcut)"
    }

    private func performToolbarAction(_ action: @escaping () -> Void) {
        let textView = cachedTextView ?? activeTextView
        textView?.window?.makeFirstResponder(textView)
        action()
        DispatchQueue.main.async {
            textView?.window?.makeFirstResponder(textView)
        }
    }

    private func captureActiveEditorTextView() {
        guard let tv = NSApp.keyWindow?.firstResponder as? NSTextView,
              tv.isEditable,
              !tv.isFieldEditor else { return }
        cachedTextView = tv
    }

    private var activeTextView: NSTextView? {
        if let tv = cachedTextView,
           tv.window != nil,
           tv.isEditable,
           !tv.isFieldEditor {
            return tv
        }
        if let tv = NSApp.keyWindow?.firstResponder as? NSTextView,
           tv.isEditable,
           !tv.isFieldEditor {
            cachedTextView = tv
            return tv
        }
        return nil
    }

    private func selectedRange(in text: String) -> (tv: NSTextView, range: NSRange)? {
        guard let tv = activeTextView else { return nil }
        let range = tv.selectedRange()
        let length = (text as NSString).length
        guard range.location != NSNotFound,
              range.location >= 0,
              range.length >= 0,
              range.location <= length,
              range.location + range.length <= length else { return nil }
        return (tv, range)
    }

    private func restoreSelection(_ range: NSRange, in tv: NSTextView?) {
        guard let tv else { return }
        DispatchQueue.main.async {
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(range)
        }
    }

    private func wrapSelection(_ wrapper: String) {
        suppressAutoContinue = true
        let original = activeTextView?.string ?? editorText
        guard let selection = selectedRange(in: original) else {
            editorText += wrapper + wrapper
            return
        }
        let ns = original as NSString
        let range = selection.range
        let wrapperLength = (wrapper as NSString).length

        if range.length > 0 {
            if let enclosingRange = rangeByRemovingWrapper(wrapper, around: range, in: ns) {
                let replacement = ns.substring(with: range)
                let newSelection = NSRange(
                    location: enclosingRange.location,
                    length: range.length
                )
                editorText = ns.replacingCharacters(in: enclosingRange, with: replacement)
                restoreSelection(newSelection, in: selection.tv)
                return
            }

            let selected = ns.substring(with: range)
            let replacement = wrapper + selected + wrapper
            let newSelection = NSRange(location: range.location + wrapperLength, length: range.length)
            editorText = ns.replacingCharacters(in: range, with: replacement)
            restoreSelection(newSelection, in: selection.tv)
        } else {
            let replacement = wrapper + wrapper
            let caret = NSRange(location: range.location + wrapperLength, length: 0)
            editorText = ns.replacingCharacters(in: range, with: replacement)
            restoreSelection(caret, in: selection.tv)
        }
    }

    private func rangeByRemovingWrapper(_ wrapper: String, around range: NSRange, in text: NSString) -> NSRange? {
        let wrapperLength = (wrapper as NSString).length
        guard range.location >= wrapperLength,
              NSMaxRange(range) + wrapperLength <= text.length else {
            return nil
        }

        let leadingRange = NSRange(location: range.location - wrapperLength, length: wrapperLength)
        let trailingRange = NSRange(location: NSMaxRange(range), length: wrapperLength)

        guard text.substring(with: leadingRange) == wrapper,
              text.substring(with: trailingRange) == wrapper else {
            return nil
        }

        return NSRange(location: leadingRange.location, length: range.length + (wrapperLength * 2))
    }

    private func insertPrefix(_ prefix: String) {
        suppressAutoContinue = true
        let original = activeTextView?.string ?? editorText
        guard let selection = selectedRange(in: original) else {
            if editorText.isEmpty || editorText.hasSuffix("\n") {
                editorText += prefix
            } else {
                editorText += "\n" + prefix
            }
            return
        }
        let ns = original as NSString
        let range = selection.range

        if range.length > 0 {
            let selectedText = ns.substring(with: range)
            let prefixed = selectedText
                .components(separatedBy: "\n")
                .map { prefix + $0 }
                .joined(separator: "\n")
            let newSelection = NSRange(location: range.location, length: (prefixed as NSString).length)
            editorText = ns.replacingCharacters(in: range, with: prefixed)
            restoreSelection(newSelection, in: selection.tv)
        } else {
            let lineStart = ns.lineRange(for: NSRange(location: range.location, length: 0)).location
            let insertRange = NSRange(location: lineStart, length: 0)
            let caret = NSRange(location: range.location + (prefix as NSString).length, length: 0)
            editorText = ns.replacingCharacters(in: insertRange, with: prefix)
            restoreSelection(caret, in: selection.tv)
        }
    }

    private func insertNumberedList() {
        suppressAutoContinue = true
        let original = activeTextView?.string ?? editorText
        guard let selection = selectedRange(in: original) else {
            if editorText.isEmpty || editorText.hasSuffix("\n") {
                editorText += "1. "
            } else {
                editorText += "\n1. "
            }
            return
        }

        let ns = original as NSString
        let range = selection.range

        if range.length > 0 {
            let selectedText = ns.substring(with: range)
            let numbered = MarkdownListFormatting.numberLines(in: selectedText)
            let newSelection = NSRange(location: range.location, length: (numbered as NSString).length)
            editorText = ns.replacingCharacters(in: range, with: numbered)
            restoreSelection(newSelection, in: selection.tv)
        } else {
            let lineStart = ns.lineRange(for: NSRange(location: range.location, length: 0)).location
            let insertRange = NSRange(location: lineStart, length: 0)
            let prefix = MarkdownListFormatting.nextNumberedListPrefix(in: original, at: lineStart)
            let caret = NSRange(location: range.location + (prefix as NSString).length, length: 0)
            editorText = ns.replacingCharacters(in: insertRange, with: prefix)
            restoreSelection(caret, in: selection.tv)
        }
    }

    private func appendAtCursor(_ text: String) {
        insertSnippetAtCursor(text)
    }

    private func insertSnippetAtCursor(_ text: String, caretOffset: Int? = nil) {
        suppressAutoContinue = true
        let original = activeTextView?.string ?? editorText
        let insertedLength = (text as NSString).length
        let targetOffset = min(max(caretOffset ?? insertedLength, 0), insertedLength)

        guard let selection = selectedRange(in: original) else {
            editorText += text
            return
        }
        let ns = original as NSString
        let range = selection.range
        let caret = NSRange(location: range.location + targetOffset, length: 0)
        editorText = ns.replacingCharacters(in: range, with: text)
        restoreSelection(caret, in: selection.tv)
    }

    private var editorView: some View {
        ZStack(alignment: .topLeading) {
            if editorText.isEmpty {
                Text("Write a note in Markdown…")
                    .font(.system(size: 14, weight: .regular, design: .rounded))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, workspace == nil ? 14 : 1)
                    .padding(.vertical, workspace == nil ? 12 : 2)
                    .allowsHitTesting(false)
            }

            InlineMarkdownTextEditor(
                text: $editorText,
                expandsToContent: workspace != nil,
                onTextViewReady: { textView in
                    if cachedTextView !== textView {
                        DispatchQueue.main.async { cachedTextView = textView }
                    }
                }
            )
            .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { event in
                guard workspace != nil, let view = event.object as? NSTextView, view === cachedTextView else { return }
                let range = view.selectedRange()
                guard range.location != NSNotFound, NSMaxRange(range) <= (view.string as NSString).length else { return }
                selectedExcerpt = (view.string as NSString).substring(with: range)
            }
            .frame(minHeight: workspace == nil ? 220 : 86, maxHeight: workspace == nil ? .infinity : nil)
            .background(KeyboardShortcutMonitor(handler: handleMarkdownShortcut))
        }
        .frame(maxHeight: workspace == nil ? .infinity : nil, alignment: .top)
    }

    private func autoContinueList(old: String, new: String) {
        guard !suppressAutoContinue else {
            suppressAutoContinue = false
            return
        }

        guard let edit = MarkdownInlineDisplay.editForAutoContinuation(oldDisplay: old, newDisplay: new) else {
            return
        }

        let textView = cachedTextView ?? activeTextView
        suppressAutoContinue = true
        editorText = edit.text
        restoreSelection(NSRange(location: edit.cursorLocation, length: 0), in: textView)
    }

    private func handleMarkdownShortcut(_ event: NSEvent) -> Bool {
        guard let editor = activeTextView,
              editor.window === event.window,
              editor.window?.firstResponder === editor else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard let characters = event.charactersIgnoringModifiers?.lowercased() else { return false }

        if let workspace, flags == [.command, .shift], event.keyCode == 36, !selectedExcerpt.isEmpty {
            createFollowUp(workspace)
            return true
        }
        if flags.isEmpty, event.keyCode == 53, !editor.hasMarkedText() {
            editor.window?.makeFirstResponder(nil)
            return true
        }
        switch (flags, characters) {
        case ([.command], "1"):
            insertPrefix("# ")
            return true
        case ([.command], "2"):
            insertPrefix("## ")
            return true
        case ([.command], "3"):
            insertPrefix("### ")
            return true
        case ([.command], "b"):
            wrapSelection("**")
            return true
        case ([.command], "i"):
            wrapSelection("_")
            return true
        case ([.command, .shift], "s"):
            wrapSelection("~~")
            return true
        case ([.command], "`"):
            insertSnippetAtCursor("\n```\n\n```\n", caretOffset: 5)
            return true
        case ([.command, .shift], "o"):
            insertNumberedList()
            return true
        case ([.command, .shift], "d"):
            appendAtCursor("\n---\n")
            return true
        case ([.command, .shift], "l"):
            insertPrefix(MarkdownInlineDisplay.bulletDisplayPrefix)
            return true
        case ([.command, .shift], "t"):
            insertPrefix(MarkdownInlineDisplay.uncheckedChecklistDisplayPrefix)
            return true
        default:
            return false
        }
    }

    private func debouncedSave() {
        saveTask?.cancel()
        let work = DispatchWorkItem { saveNote() }
        saveTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func saveNote() {
        saveTask = nil
        store.updateTaskNote(id: task.id, content: fullMarkdown)
    }

    private func flushPendingSave() {
        MarkdownNoteDraftPersistence.flush(
            saveTask: &saveTask,
            markdownText: fullMarkdown,
            taskID: task.id,
            store: store
        )
    }

    private func loadNoteContent(_ content: String) {
        let document = TaskDocument(markdown: content)
        updates = workspace == nil ? [] : document.updates
        let displayText = MarkdownInlineDisplay.display(from: workspace == nil ? content : document.body)
        let normalized = MarkdownInlineDisplay.normalizeEditorState(
            text: displayText,
            selection: NSRange(location: (displayText as NSString).length, length: 0)
        )
        markdownText = normalized.markdown
        // An unchanged display string won't trigger onChange. Keep the next user edit.
        suppressInlineNormalization = editorText != normalized.text
        editorText = normalized.text
    }

    private func handleEditorChange(oldValue: String, newValue: String) {
        captureActiveEditorTextView()

        if suppressInlineNormalization {
            suppressInlineNormalization = false
            return
        }

        let textView = cachedTextView ?? activeTextView
        let normalized = MarkdownInlineDisplay.normalizeEditorState(
            text: newValue,
            selection: textView?.selectedRange() ?? NSRange(location: (newValue as NSString).length, length: 0)
        )

        if normalized.text != newValue {
            suppressInlineNormalization = true
            markdownText = normalized.markdown
            debouncedSave()
            editorText = normalized.text
            restoreSelection(normalized.selection, in: textView)
            return
        }

        markdownText = normalized.markdown
        debouncedSave()
        autoContinueList(old: oldValue, new: newValue)
    }
}

enum MarkdownListFormatting {
    struct Edit: Equatable {
        let text: String
        let selection: NSRange
    }

    private struct LineAdjustment {
        let lineStart: Int
        let delta: Int
    }

    private static let indentationWidth = 4
    private static let maximumIndentationLevel = 3

    static func numberLines(in text: String) -> String {
        text
            .components(separatedBy: "\n")
            .enumerated()
            .map { index, line in "\(index + 1). \(line)" }
            .joined(separator: "\n")
    }

    static func indentListLines(in text: String, selection: NSRange) -> Edit? {
        transformListLines(in: text, selection: selection, transform: indentListLine)
    }

    static func outdentListLines(in text: String, selection: NSRange) -> Edit? {
        transformListLines(in: text, selection: selection, transform: outdentListLine)
    }

    static func nextNumberedListPrefix(in text: String, at lineStart: Int) -> String {
        let ns = text as NSString
        guard lineStart > 0 else { return "1. " }

        let previousLineEnd = lineStart - 1
        guard previousLineEnd >= 0 else { return "1. " }

        let previousLineRange = ns.lineRange(for: NSRange(location: previousLineEnd, length: 0))
        let previousLine = ns.substring(with: previousLineRange)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let previousNumber = MarkdownAutoContinuation.numberedListValue(for: previousLine) else {
            return "1. "
        }
        return "\(previousNumber + 1). "
    }

    private static func transformListLines(
        in text: String,
        selection: NSRange,
        transform: (String) -> String?
    ) -> Edit? {
        let ns = text as NSString
        let safeSelection = clamped(selection, in: ns.length)
        guard ns.length > 0 else { return nil }

        let lineSelectionRange = ns.lineRange(for: safeSelection)
        var cursor = lineSelectionRange.location
        var replacement = ""
        var adjustments: [LineAdjustment] = []
        var didChangeAnyLine = false

        while cursor < NSMaxRange(lineSelectionRange) {
            let lineRange = ns.lineRange(for: NSRange(location: cursor, length: 0))
            let line = ns.substring(with: lineRange)
            let (content, lineEnding) = splitLineEnding(from: line)

            let updatedContent = transform(content) ?? content
            let updatedLine = updatedContent + lineEnding
            let delta = (updatedLine as NSString).length - lineRange.length

            replacement += updatedLine
            adjustments.append(LineAdjustment(lineStart: lineRange.location, delta: delta))
            didChangeAnyLine = didChangeAnyLine || delta != 0
            cursor = NSMaxRange(lineRange)
        }

        guard didChangeAnyLine else { return nil }

        let updatedText = ns.replacingCharacters(in: lineSelectionRange, with: replacement)

        if safeSelection.length == 0 {
            let lineStart = lineSelectionRange.location
            let currentLineDelta = adjustments.first?.delta ?? 0
            let updatedCaret = max(lineStart, safeSelection.location + currentLineDelta)
            return Edit(
                text: updatedText,
                selection: NSRange(location: updatedCaret, length: 0)
            )
        }

        let updatedStart = adjustedOffset(for: safeSelection.location, adjustments: adjustments)
        let updatedEnd = adjustedOffset(for: NSMaxRange(safeSelection), adjustments: adjustments)

        return Edit(
            text: updatedText,
            selection: NSRange(location: updatedStart, length: max(updatedEnd - updatedStart, 0))
        )
    }

    private static func indentListLine(_ line: String) -> String? {
        guard isListLine(line) else { return nil }

        let indentation = leadingWhitespace(in: line)
        let currentColumns = indentationColumns(in: indentation)
        let maximumColumns = indentationWidth * maximumIndentationLevel
        guard currentColumns < maximumColumns else { return nil }

        let addedColumns = min(indentationWidth, maximumColumns - currentColumns)
        return String(repeating: " ", count: addedColumns) + line
    }

    private static func outdentListLine(_ line: String) -> String? {
        guard isListLine(line) else { return nil }

        let removablePrefix = removableIndentationPrefix(in: line)
        guard !removablePrefix.isEmpty else { return nil }

        return String(line.dropFirst(removablePrefix.count))
    }

    private static func isListLine(_ line: String) -> Bool {
        let content = String(line.drop(while: { $0 == " " || $0 == "\t" }))
        guard !content.isEmpty else { return false }

        if hasListMarker("☐", in: content) || hasListMarker("☑", in: content) || hasListMarker("•", in: content) {
            return true
        }

        if hasChecklistMarker(in: content) {
            return true
        }

        if hasListMarker("-", in: content) || hasListMarker("*", in: content) || hasListMarker("+", in: content) {
            return true
        }

        return hasOrderedListMarker(in: content)
    }

    private static func hasChecklistMarker(in content: String) -> Bool {
        ["- [ ]", "- [x]", "- [X]"].contains { marker in
            content == marker || content.hasPrefix(marker + " ")
        }
    }

    private static func hasListMarker(_ marker: String, in content: String) -> Bool {
        content == marker || content.hasPrefix(marker + " ")
    }

    private static func hasOrderedListMarker(in content: String) -> Bool {
        guard let dotIndex = content.firstIndex(of: "."),
              content[..<dotIndex].allSatisfy(\.isNumber) else {
            return false
        }

        let remainderStart = content.index(after: dotIndex)
        guard remainderStart <= content.endIndex else { return false }
        let remainder = String(content[remainderStart...])
        return remainder.isEmpty || remainder.first?.isWhitespace == true
    }

    private static func leadingWhitespace(in line: String) -> String {
        String(line.prefix(while: { $0 == " " || $0 == "\t" }))
    }

    private static func indentationColumns(in indentation: String) -> Int {
        indentation.reduce(into: 0) { columns, character in
            columns += character == "\t" ? indentationWidth : 1
        }
    }

    private static func removableIndentationPrefix(in line: String) -> String {
        var removedColumns = 0
        var index = line.startIndex

        while index < line.endIndex, removedColumns < indentationWidth {
            let character = line[index]

            if character == " " {
                removedColumns += 1
            } else if character == "\t" {
                removedColumns += indentationWidth
            } else {
                break
            }

            index = line.index(after: index)
        }

        return String(line[..<index])
    }

    private static func splitLineEnding(from line: String) -> (String, String) {
        let newlineStart = line.firstIndex(where: \.isNewline) ?? line.endIndex
        return (
            String(line[..<newlineStart]),
            String(line[newlineStart...])
        )
    }

    private static func clamped(_ range: NSRange, in length: Int) -> NSRange {
        let location = min(max(range.location, 0), length)
        let end = min(max(range.location + range.length, 0), length)
        return NSRange(location: location, length: max(end - location, 0))
    }

    private static func adjustedOffset(for originalOffset: Int, adjustments: [LineAdjustment]) -> Int {
        adjustments.reduce(originalOffset) { partial, adjustment in
            adjustment.lineStart < originalOffset ? partial + adjustment.delta : partial
        }
    }
}

enum MarkdownAutoContinuation {
    struct Edit: Equatable {
        let text: String
        let cursorLocation: Int
    }

    private enum Decision: Equatable {
        case continueWith(String)
        case exitList
    }

    static func edit(old: String, new: String) -> Edit? {
        guard new.count == old.count + 1,
              let newlineIndex = findInsertedNewline(old: old, new: new) else { return nil }

        let lineStart = new[..<newlineIndex].lastIndex(of: "\n").map { new.index(after: $0) } ?? new.startIndex
        let currentLine = String(new[lineStart..<newlineIndex])
        let priorLine = previousLine(before: lineStart, in: new)
        guard let decision = continuationDecision(for: currentLine, priorLine: priorLine) else { return nil }

        switch decision {
        case .continueWith(let prefix):
            let beforePart = String(new[...newlineIndex])
            let afterNewline = new.index(after: newlineIndex)
            let afterPart = String(new[afterNewline...])

            return Edit(
                text: beforePart + prefix + afterPart,
                cursorLocation: (beforePart as NSString).length + (prefix as NSString).length
            )
        case .exitList:
            let beforePart = String(new[..<lineStart])
            let afterPart = String(new[newlineIndex...])

            return Edit(
                text: beforePart + afterPart,
                cursorLocation: (beforePart as NSString).length + 1
            )
        }
    }

    private static func continuationDecision(for line: String, priorLine: String?) -> Decision? {
        let leadingWhitespace = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPriorLine = priorLine?.trimmingCharacters(in: .whitespacesAndNewlines)

        if isEmptyChecklistMarker(trimmed) {
            if trimmedPriorLine.map(isChecklistAnyLine) == true {
                return .exitList
            }
            return .continueWith(leadingWhitespace + "- [ ] ")
        }
        if isChecklistLine(trimmed) {
            return .continueWith(leadingWhitespace + "- [ ] ")
        }
        if trimmed == "-" {
            if trimmedPriorLine.map(isDashBulletLine) == true {
                return .exitList
            }
            return .continueWith(leadingWhitespace + "- ")
        }
        if trimmed.hasPrefix("- ") {
            return .continueWith(leadingWhitespace + "- ")
        }
        if trimmed == "*" {
            if trimmedPriorLine.map(isStarBulletLine) == true {
                return .exitList
            }
            return .continueWith(leadingWhitespace + "* ")
        }
        if trimmed.hasPrefix("* ") {
            return .continueWith(leadingWhitespace + "* ")
        }
        if trimmed == "+" {
            if trimmedPriorLine.map(isPlusBulletLine) == true {
                return .exitList
            }
            return .continueWith(leadingWhitespace + "+ ")
        }
        if trimmed.hasPrefix("+ ") {
            return .continueWith(leadingWhitespace + "+ ")
        }
        if isEmptyNumberedListMarker(trimmed), let number = numberedListValue(for: trimmed) {
            if trimmedPriorLine.map(isNumberedListLine) == true {
                return .exitList
            }
            return .continueWith(leadingWhitespace + "\(number + 1). ")
        }
        if isNumberedListLine(trimmed), let number = numberedListValue(for: trimmed) {
            return .continueWith(leadingWhitespace + "\(number + 1). ")
        }
        if trimmed == ">" {
            if trimmedPriorLine.map(isQuoteLine) == true {
                return .exitList
            }
            return .continueWith(leadingWhitespace + "> ")
        }
        if trimmed.hasPrefix("> ") {
            return .continueWith(leadingWhitespace + "> ")
        }

        return nil
    }

    private static func isEmptyChecklistMarker(_ line: String) -> Bool {
        line == "- [ ]" || line == "- [x]" || line == "- [X]"
    }

    private static func isChecklistAnyLine(_ line: String) -> Bool {
        isEmptyChecklistMarker(line) || isChecklistLine(line)
    }

    private static func isChecklistLine(_ line: String) -> Bool {
        line.hasPrefix("- [ ] ")
            || line.hasPrefix("- [x] ")
            || line.hasPrefix("- [X] ")
    }

    private static func isDashBulletLine(_ line: String) -> Bool {
        line == "-" || line.hasPrefix("- ")
    }

    private static func isStarBulletLine(_ line: String) -> Bool {
        line == "*" || line.hasPrefix("* ")
    }

    private static func isPlusBulletLine(_ line: String) -> Bool {
        line == "+" || line.hasPrefix("+ ")
    }

    private static func isQuoteLine(_ line: String) -> Bool {
        line == ">" || line.hasPrefix("> ")
    }

    private static func isEmptyNumberedListMarker(_ line: String) -> Bool {
        guard let number = numberedListValue(for: line) else { return false }
        return line == "\(number)."
    }

    private static func isNumberedListLine(_ line: String) -> Bool {
        guard let number = numberedListValue(for: line) else { return false }
        return line == "\(number)." || line.hasPrefix("\(number). ")
    }

    static func numberedListValue(for line: String) -> Int? {
        guard let token = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false).first,
              token.last == "." else { return nil }
        return Int(token.dropLast())
    }

    private static func previousLine(before lineStart: String.Index, in text: String) -> String? {
        guard lineStart > text.startIndex else { return nil }

        let endOfPreviousLine = text.index(before: lineStart)
        let prefix = text[..<endOfPreviousLine]
        let previousLineStart = prefix.lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
        return String(text[previousLineStart..<endOfPreviousLine])
    }

    private static func findInsertedNewline(old: String, new: String) -> String.Index? {
        let oldChars = Array(old)
        let newChars = Array(new)
        guard newChars.count == oldChars.count + 1 else { return nil }

        for i in 0..<newChars.count {
            if i >= oldChars.count || newChars[i] != oldChars[i] {
                guard newChars[i] == "\n" else { return nil }
                return new.index(new.startIndex, offsetBy: i)
            }
        }
        return nil
    }
}
