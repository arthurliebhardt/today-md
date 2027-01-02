// Run this interactive test in a dedicated macOS desktop session.
// macOS Accessibility driver for the built app. This script never links into Today MD.
import AppKit
import ApplicationServices
import Carbon.HIToolbox

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func waitFor(_ label: String, _ condition: () -> Bool) throws {
    let end = Date().addingTimeInterval(6)
    while !condition() {
        if Date() > end { throw Failure("Timed out waiting for \(label)") }
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
}

func attribute<T>(_ node: AXUIElement, _ name: String) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(node, name as CFString, &value) == .success else { return nil }
    return value as? T
}

func find(_ node: AXUIElement, label: String, role: String) -> AXUIElement? {
    let name: String? = attribute(node, "AXDescription")
    let kind: String? = attribute(node, "AXRole")
    if name == label && kind == role { return node }
    let children: [AXUIElement] = attribute(node, "AXChildren") ?? []
    for child in children {
        if let match = find(child, label: label, role: role) { return match }
    }
    return nil
}

struct Snapshot: Decodable {
    struct Block: Decodable, Equatable {
        let start: Int
        let minutes: Int
        let calendar: String?
        let key: String?
    }
    struct Task: Decodable {
        let title: String, note: String, lane: String
        let done: Bool, starred: Bool
        let list: UInt64?
        let block: Block?
    }
    let tasks: [Task]
}

func pump(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

final class Session {
    let running: NSRunningApplication
    let app: AXUIElement
    let board: URL
    let bundle: URL
    var tasks: [Snapshot.Task] {
        guard let data = try? Data(contentsOf: board) else { return [] }
        return (try? JSONDecoder().decode(Snapshot.self, from: data).tasks) ?? []
    }

    init(_ directory: URL, fresh: Bool = false, home: URL? = nil) throws {
        board = directory.appendingPathComponent("workspace.json")
        // New workspaces open in Workspace. These checks start on the board.
        let preferences = directory.appendingPathComponent("preferences.json")
        if !fresh && !FileManager.default.fileExists(atPath: preferences.path) {
            try Data(#"{"layout":"Board"}"#.utf8).write(to: preferences)
        }
        let config = NSWorkspace.OpenConfiguration()
        config.environment = ["TODAY_MD_HOME": directory.path].merging(home.map { ["CFFIXED_USER_HOME": $0.path, "HOME": $0.path] } ?? [:]) { $1 }
        config.createsNewApplicationInstance = true
        bundle = URL(fileURLWithPath: CommandLine.arguments.dropFirst(2).first ?? "dist/Today MD.app")
        var launched: NSRunningApplication?
        var problem: Error?
        NSWorkspace.shared.openApplication(at: bundle, configuration: config) {
            launched = $0
            problem = $1
        }
        try waitFor("Today MD launch") { launched != nil || problem != nil }
        if let problem { throw problem }
        guard let process = launched else { throw Failure("Could not launch Today MD") }
        guard process.bundleURL?.resolvingSymlinksInPath().path == bundle.resolvingSymlinksInPath().path else {
            throw Failure("Launch Services selected a different bundle")
        }
        running = process
        app = AXUIElementCreateApplication(process.processIdentifier)
        print("Started \(bundle.path), PID \(process.processIdentifier), workspace \(directory.path)")
        print("Shutdown via NSRunningApplication.terminate(), fallback TERM for the verified test PID.")
    }

    func close() throws {
        guard !running.isTerminated else { return }
        guard running.bundleURL?.resolvingSymlinksInPath().path == bundle.resolvingSymlinksInPath().path else {
            throw Failure("Cannot confirm ownership of PID \(running.processIdentifier)")
        }
        running.terminate()
        try waitFor("exit of PID \(running.processIdentifier)") { running.isTerminated }
        print("Verified exit of PID \(running.processIdentifier)")
    }

    func window() -> AXUIElement? {
        let windows: [AXUIElement] = attribute(app, "AXWindows") ?? []
        return windows.first
    }

    // An open sheet comes first. The page behind it can have the same fields.
    func item(_ label: String, role: String = "AXButton") -> AXUIElement? {
        let windows: [AXUIElement] = attribute(app, "AXWindows") ?? []
        for window in windows {
            let children: [AXUIElement] = attribute(window, "AXChildren") ?? []
            for child in children where (attribute(child, "AXRole") as String?) == "AXSheet" {
                if let node = find(child, label: label, role: role) { return node }
            }
        }
        for window in windows {
            if let node = find(window, label: label, role: role) { return node }
        }
        return nil
    }

    func hasText(_ text: String) -> Bool {
        func contains(_ el: AXUIElement) -> Bool {
            if let value: String = attribute(el, "AXValue"), value == text { return true }
            let children: [AXUIElement] = attribute(el, "AXChildren") ?? []
            return children.contains(where: contains)
        }
        return window().map(contains) ?? false
    }

    func cardPoint(_ label: String) throws -> CGPoint {
        try waitFor(label) { self.item(label) != nil }
        guard let element = item(label),
              let pos: AXValue = attribute(element, "AXPosition"), let size: AXValue = attribute(element, "AXSize")
        else { throw Failure("No geometry for \(label)") }
        var point = CGPoint.zero
        var dims = CGSize.zero
        AXValueGetValue(pos, .cgPoint, &point)
        AXValueGetValue(size, .cgSize, &dims)
        point.x += dims.width * 0.5
        point.y += min(dims.height * 0.5, 20)
        var hit: AXUIElement?
        var pid: pid_t = 0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
              let hit, AXUIElementGetPid(hit, &pid) == .success, pid == running.processIdentifier
        else { throw Failure("Target outside app for \(label)") }
        return point
    }

    func rect(_ label: String) throws -> CGRect {
        try waitFor(label) { self.item(label) != nil }
        guard let element = item(label),
              let pos: AXValue = attribute(element, "AXPosition"), let size: AXValue = attribute(element, "AXSize")
        else { throw Failure("No geometry for \(label)") }
        var point = CGPoint.zero
        var dims = CGSize.zero
        AXValueGetValue(pos, .cgPoint, &point)
        AXValueGetValue(size, .cgSize, &dims)
        return CGRect(origin: point, size: dims)
    }

    func doubleClickTime(at point: CGPoint) throws {
        var element: AXUIElement?
        var pid: pid_t=0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
              let element, AXUIElementGetPid(element, &pid) == .success, pid == running.processIdentifier
        else {throw Failure("Expected a time slot in the test window")}
        for click in 1...2 {
            for kind in [CGEventType.leftMouseDown,.leftMouseUp] {
                guard running.isActive,
                      let event=CGEvent(mouseEventSource:nil,mouseType:kind,mouseCursorPosition:point,mouseButton:.left)
                else {throw Failure("Guest window inactive during time selection")}
                event.setIntegerValueField(.mouseEventClickState,value:Int64(click))
                event.post(tap:.cghidEventTap)
                pump(0.055)
            }
        }
    }

    func drag(from start: CGPoint, to end: CGPoint) throws {
        for p in [start,end] {
            var hit: AXUIElement?
            var pid: pid_t = 0
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit) == .success,
                  let hit, AXUIElementGetPid(hit, &pid) == .success, pid == running.processIdentifier
            else { throw Failure("Drag outside the guest app at \(p)") }
        }
        for i in -1...19 {
            let f = max(0,min(1,CGFloat(i)/18))
            let point = CGPoint(x:start.x+(end.x-start.x)*f,y:start.y+(end.y-start.y)*f)
            let type: CGEventType = i<0 ? .mouseMoved : i==0 ? .leftMouseDown : i==19 ? .leftMouseUp : .leftMouseDragged
            guard running.isActive, let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            else { throw Failure("Lost the guest app while dragging") }
            e.setIntegerValueField(.mouseEventClickState,value:1)
            e.post(tap: .cghidEventTap)
            pump(0.026)
        }
        pump(0.3)
    }

    func replace(_ label: String, with text: String) throws {
        try focus(label)
        try key(0,flags:.maskCommand)
        try key(0,text:text)
        try waitFor("field \(label) updated") { self.field(label) == text }
    }

    func block(_ title: String) -> Snapshot.Block? {
        tasks.first(where: { $0.title == title })?.block
    }

    func card(_ label: String, modifiers: CGEventFlags = [], dropOn: String? = nil) throws {
        let start = try cardPoint(label)
        let end = try dropOn.map(cardPoint) ?? start
        func post(_ type: CGEventType, at p: CGPoint) throws {
            guard running.isActive,
                  let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
            else { throw Failure("Lost test window during \(label)") }
            event.flags = modifiers
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.post(tap: .cghidEventTap)
            pump(0.035)
        }
        try post(.mouseMoved, at: start)
        try post(.leftMouseDown, at: start)
        if dropOn != nil {
            for i in 1...20 {
                let f = CGFloat(i) / 20
                try post(.leftMouseDragged, at: CGPoint(x: start.x + (end.x - start.x) * f,
                                                        y: start.y + (end.y - start.y) * f))
            }
        }
        try post(.leftMouseUp, at: end)
        pump(0.25)
    }

    func click(_ point: CGPoint) throws {
        var element: AXUIElement?
        var target: pid_t = 0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
              let element, AXUIElementGetPid(element, &target) == .success, target == running.processIdentifier
        else { throw Failure("Click outside the test app at \(point)") }
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            else { throw Failure("Could not create a click") }
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.post(tap: .cghidEventTap)
            pump(0.04)
        }
        pump(0.16)
    }

    func clickMarker(_ token: String) throws {
        guard let editor = item("Markdown notes", role: "AXTextArea"),
              let text: String = attribute(editor, "AXValue")
        else { throw Failure("Missing note editor") }
        let found = (text as NSString).range(of: token)
        var range = CFRange(location: found.location, length: 5)
        var value: CFTypeRef?
        guard found.location != NSNotFound, let input = AXValueCreate(.cfRange, &range),
              AXUIElementCopyParameterizedAttributeValue(editor, "AXBoundsForRange" as CFString, input, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID()
        else { throw Failure("Cannot locate the Markdown marker for \(token)") }
        var rect = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &rect), rect.width > 0 else {
            throw Failure("No visible bounds for Markdown marker \(token)")
        }
        print("Marker \(token) at \(rect)")
        try click(CGPoint(x: rect.midX, y: rect.midY))
    }

    var searchText: String? {
        guard let field = item("Search", role: "AXTextField") else { return nil }
        return attribute(field, "AXValue")
    }

    func press(_ label: String) throws {
        try waitFor(label) { self.item(label) != nil }
        guard let button = item(label), AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
            throw Failure("Cannot press \(label)")
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
    }

    func field(_ label: String, _ role: String = "AXTextField") -> String? {
        guard let element = item(label, role: role) else { return nil }
        return attribute(element, "AXValue")
    }

    func focus(_ label: String, _ role: String = "AXTextField") throws {
        try waitFor(label) { self.item(label, role: role) != nil }
        guard let field = item(label, role: role),
              AXUIElementSetAttributeValue(field, "AXFocused" as CFString, kCFBooleanTrue) == .success
        else { throw Failure("Cannot focus \(label)") }
        pump(0.05)
    }

    func selectNoteText(_ range: CFRange) throws {
        try focus("Markdown notes", "AXTextArea")
        var selection = range
        guard let field = item("Markdown notes", role: "AXTextArea"),
              let value = AXValueCreate(.cfRange, &selection),
              AXUIElementSetAttributeValue(field, "AXSelectedTextRange" as CFString, value) == .success
        else { throw Failure("Cannot select note text") }
    }

    var selectedNoteText: String? {
        guard let field = item("Markdown notes", role: "AXTextArea") else { return nil }
        return attribute(field, "AXSelectedText")
    }

    func resize(_ width: CGFloat, _ height: CGFloat) throws {
        guard let window = window() else { throw Failure("Missing board window") }
        var size = CGSize(width: width, height: height)
        var point = CGPoint(x: 60, y: 38)
        guard let value = AXValueCreate(.cgSize, &size), let origin = AXValueCreate(.cgPoint, &point),
              AXUIElementSetAttributeValue(window, "AXSize" as CFString, value) == .success,
              AXUIElementSetAttributeValue(window, "AXPosition" as CFString, origin) == .success
        else { throw Failure("Could not resize board") }
        pump(0.4)
    }

    var panelWidth: Int? {
        guard let grip = item("Task details width", role: "AXSplitter"),
              let value: NSNumber = attribute(grip, "AXValue") else { return nil }
        return value.intValue
    }

    func dragDivider(by dx: CGFloat) throws {
        // Let the sheet dismissal animation finish before hit testing.
        pump(0.45)
        guard running.isActive, let grip = item("Task details width", role: "AXSplitter"),
              let pos: AXValue = attribute(grip, "AXPosition"), let size: AXValue = attribute(grip, "AXSize")
        else { throw Failure("No active divider") }
        var point = CGPoint.zero
        var dims = CGSize.zero
        AXValueGetValue(pos, .cgPoint, &point)
        AXValueGetValue(size, .cgSize, &dims)
        point.x += dims.width / 2
        point.y += dims.height / 2
        var element: AXUIElement?
        var target: pid_t = 0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
              let element, AXUIElementGetPid(element, &target) == .success, target == running.processIdentifier
        else { throw Failure("Divider is outside the tested app") }
        func send(_ type: CGEventType, _ fraction: CGFloat) throws {
            let location = CGPoint(x: point.x + dx * fraction, y: point.y)
            guard running.isActive, let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                mouseCursorPosition: location, mouseButton: .left)
            else { throw Failure("Lost the test window during the drag") }
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            // Mouse drags require normal window hit testing on the isolated desktop.
            event.post(tap: .cghidEventTap)
            pump(0.04)
        }
        try send(.mouseMoved, 0)
        try send(.leftMouseDown, 0)
        for i in 1...8 { try send(.leftMouseDragged, CGFloat(i) / 8) }
        try send(.leftMouseUp, 1)
        pump(0.2)
        print("Dragged from \(point) by \(dx). Panel width now \(panelWidth ?? -1).")
    }

    func snapshot(_ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["TODAY_MD_TEST_CAPTURE_DIR"] else { return }
        guard running.isActive, let window = window(),
              let pos: AXValue = attribute(window, "AXPosition"), let size: AXValue = attribute(window, "AXSize")
        else { throw Failure("Cannot capture inactive board") }
        var point = CGPoint.zero
        var dims = CGSize.zero
        AXValueGetValue(pos, .cgPoint, &point)
        AXValueGetValue(size, .cgSize, &dims)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        let region = [point.x, point.y, dims.width, dims.height].map { String(Int($0)) }.joined(separator: ",")
        process.arguments = ["-x", "-R", region, dir + "/" + name + ".png"]
        pump(0.35)
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure("Screenshot failed") }
    }

    // Send keyboard events only to this instance. Never write to the system clipboard.
    func key(_ code: CGKeyCode, text: String = "", flags: CGEventFlags = []) throws {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else {
                throw Failure("Could not construct a keyboard event")
            }
            if !text.isEmpty {
                let characters = Array(text.utf16)
                event.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: characters)
            }
            event.flags = flags
            event.postToPid(running.processIdentifier)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.12))
    }

    func type(_ text: String) throws {
        for character in text { try key(0, text: String(character)) }
    }
}

func checkWorkflow(_ s: Session) throws {
    try s.resize(1320, 757)
    try s.snapshot("board")
    try s.press("Settings")
    try s.press("Dark")
    try s.press("Close")
    try s.snapshot("board-dark")
    try s.press("Settings")
    try s.press("System")
    try s.press("Close")
    pump(0.35)
    let first = "Edit Polish the onboarding flow"
    let third = "Edit Pick up film rolls"
    let kyoto = "Edit Plan the Kyoto trip"
    let original = try Data(contentsOf: s.board)
    try s.press(first)
    try s.card(third, modifiers: .maskShift)
    try waitFor("range selection") { s.hasText("3 selected") && s.item("Clear selection") != nil }
    try s.card(kyoto, modifiers: .maskCommand)
    try waitFor("cross-lane selection") { s.hasText("4 selected") }
    try s.snapshot("selection")
    try s.key(2, flags: [.maskCommand, .maskShift])
    try waitFor("four completed") { s.tasks.filter(\.done).count == 6 }
    try s.key(6, flags: .maskCommand)
    try waitFor("one undo restores the entire group") { (try? Data(contentsOf: s.board)) == original }
    try s.press("Show done in Today")
    try waitFor("completed lane") { s.item("Reopen Review the weekly plan") != nil }
    try s.snapshot("done")
    try s.press("Reopen Review the weekly plan")
    try waitFor("one task reopened") { s.tasks.filter(\.done).count == 1 }
    try s.key(6, flags: .maskCommand)
    try waitFor("restored completed task") { s.tasks.filter(\.done).count == 2 }
    try s.press("Hide done in Today")
    try s.card(first, modifiers: .maskCommand)
    try s.card("Edit Send notes to the team", modifiers: .maskCommand)
    try waitFor("two selected") { s.hasText("2 selected") }
    try s.card(first, dropOn: "Show done in This Week")
    try waitFor("group dropped into another lane's Done section") {
        s.tasks.filter { $0.done && $0.lane == "Week" }.count == 2
    }
    try s.press("Show done in This Week")
    try waitFor("dragged cards in Done") { s.item("Reopen Send notes to the team") != nil }
    try s.key(6, flags: .maskCommand)
    try waitFor("one undo restores dropped cards") { (try? Data(contentsOf: s.board)) == original }
    try s.press("Hide done in This Week")
    try s.press("Focus This Week lane")
    try s.key(45, flags: .maskCommand)
    try waitFor("new task in focused lane") { s.item("Lane: This Week") != nil }
    try s.press("Cancel")
    pump(0.35)
    try s.key(0, flags: .maskCommand)
    try waitFor("select all in focused lane") { s.hasText("3 selected") && s.item("Open Plan the Kyoto trip") != nil }
    try s.press("Move…")
    try s.key(125)
    try s.key(36)
    try waitFor("move all three to Today") { s.tasks.filter { !$0.done && $0.lane == "Today" }.count == 7 }
    try s.key(6, flags: .maskCommand)
    try waitFor("undo batch move") { (try? Data(contentsOf: s.board)) == original }
    try s.press("Focus This Week lane")
    try s.key(0, flags: .maskCommand)
    try s.press("List…")
    try s.key(125)
    try s.key(36)
    try waitFor("assign selection to Inbox") { s.tasks.filter { $0.lane == "Week" && $0.list == nil }.count == 3 }
    try s.key(6, flags: .maskCommand)
    try waitFor("undo list assignment") { (try? Data(contentsOf: s.board)) == original }
    try s.press("Focus This Week lane")
    try s.key(0, flags: .maskCommand)
    try s.key(51)
    try waitFor("confirmation for the selection") { s.hasText("Delete 3 selected tasks?") }
    try s.key(53)
    try waitFor("cancel preserves selection") { s.item("Clear selection") != nil && s.tasks.count == 12 }
    try s.key(51)
    try waitFor("confirmation before deleting sample tasks") { s.hasText("Delete 3 selected tasks?") }
    try s.key(36)
    try waitFor("batch delete") { s.tasks.count == 9 }
    try s.key(6, flags: .maskCommand)
    try waitFor("undo deletion restores original order and content") { (try? Data(contentsOf: s.board)) == original }
    try s.key(0, flags: .maskCommand)
    try s.press("Clear selection")
    try s.resize(960, 660)
    try s.card(first, modifiers: .maskCommand)
    try s.card(third, modifiers: .maskShift)
    try waitFor("compact selection actions") { s.hasText("3 selected") && s.item("Mark done") != nil && s.panelWidth == nil }
    try s.snapshot("compact-selection")
    try s.press("Mark done")
    try waitFor("compact completion") { s.tasks.filter(\.done).count == 5 }
    try s.key(6, flags: .maskCommand)
    try waitFor("compact undo") { (try? Data(contentsOf: s.board)) == original }
    try s.resize(1320, 757)
    try s.key(44, flags: .maskCommand)
    try waitFor("shortcut reference") { s.hasText("Keyboard Shortcuts") }
    try s.snapshot("keyboard")
    try s.key(53)
    pump(0.35)
    try s.key(3, flags: .maskCommand)
    try s.key(0, text: "train")
    try waitFor("matching checklist excerpt") { s.item(kyoto) != nil && s.hasText("- [ ] Book train tickets") }
    try s.snapshot("search")
    try s.key(0, flags: .maskCommand)
    try s.key(0, text: "travel")
    try waitFor("text selection stays in search field") { s.searchText == "travel" && s.hasText("2 results") }
    try s.press(kyoto)
    try s.key(0, flags: .maskCommand)
    try waitFor("select all search matches") { s.hasText("2 selected") && s.item("Open Explore the Dolomites") != nil }
    try s.key(53)
    try s.key(53)
    try waitFor("original board restored") { s.searchText == "" && s.item(first) != nil }
    guard try Data(contentsOf: s.board) == original else { throw Failure("Board changed after undo") }
}

func checkMarkdown(_ s: Session) throws {
    try s.press("New task (⌘N)")
    try s.key(0, text: "Prepare the studio handoff")
    try s.key(48)
    let example = "# Studio launch\n\nSend **final artwork** to Zoë before _Friday_.\n\nCheck the [design brief](brief.md) and `tokens.json`.\n\n- [x] Review colors\n- [ ] Export assets"
    // Send short chunks so the event source does not truncate Unicode text.
    let lines = example.components(separatedBy: "\n")
    for (i, line) in lines.enumerated() {
        if !line.isEmpty {
            for start in stride(from: 0, to: line.count, by: 16) {
                try s.key(0, text: String(line.dropFirst(start).prefix(16)))
            }
        }
        if i < lines.count - 1 { try s.key(36, flags: .maskShift) }
    }
    try s.press("Markdown")
    try waitFor("styled note has exact original bytes") { s.field("Markdown notes", "AXTextArea") == example }
    try s.press("Notes")
    try waitFor("live Markdown and checklist") { s.item("Export assets") != nil }
    try s.focus("Task title")
    try s.snapshot("markdown")
    try s.press("Cancel")
    pump(0.35)
    try s.press("New task (⌘N)")
    try s.key(0, text: "Draft")
    try s.key(48)
    try s.key(0, text: "1. Call Zoë")
    try s.key(36)
    try waitFor("number continuation") { s.field("Markdown notes", "AXTextArea") == "1. Call Zoë\n2. " }
    try s.key(0, text: "Follow up")
    try s.key(48)
    try waitFor("indent a list") { s.field("Markdown notes", "AXTextArea")?.hasSuffix("\n    2. Follow up") == true }
    try s.key(48, flags: .maskShift)
    try waitFor("outdent a list") { s.field("Markdown notes", "AXTextArea")?.hasSuffix("\n2. Follow up") == true }
    try s.key(0, flags: .maskCommand)
    try s.key(17, flags: [.maskCommand, .maskShift])
    try waitFor("checklist shortcut") { s.item("Call Zoë") != nil && s.item("Follow up") != nil }
    try s.press("Markdown")
    try s.selectNoteText(CFRange(location: 11, length: 3))
    try s.key(11, flags: .maskCommand)
    try waitFor("Unicode bold shortcut") { s.field("Markdown notes", "AXTextArea")?.contains("**Zoë**") == true }
    try s.key(6, flags: .maskCommand)
    try waitFor("undo Unicode bold") { s.field("Markdown notes", "AXTextArea")?.contains("**") == false }
    try s.press("Notes")
    try s.press("Remove step Follow up")
    try s.press("Markdown")
    try waitFor("delete a checklist line") { s.field("Markdown notes", "AXTextArea") == "- [ ] Call Zoë" }
    try s.selectNoteText(CFRange(location: 14, length: 0))
    try s.key(2, flags: [.maskCommand, .maskShift])
    try waitFor("divider shortcut while writing") { s.field("Markdown notes", "AXTextArea") == "- [ ] Call Zoë\n---\n" }
    try s.key(19, flags: .maskCommand)
    try waitFor("heading shortcut inside a note") { s.field("Markdown notes", "AXTextArea")?.hasSuffix("## ") == true }
    try s.press("Cancel")
    pump(0.35)
}

func checkDetails(_ s: Session) throws {
    try s.resize(1320, 757)
    try s.press("Edit Plan the Kyoto trip")
    try waitFor("docked notes and checklist") {
        s.item("Expand note") != nil && s.item("Find a ryokan") != nil &&
        s.item("Task details width", role: "AXSplitter") != nil && s.item("Show sidebar") != nil &&
        s.field("Markdown notes", "AXTextArea") == "Start with a quiet morning in Arashiyama."
    }
    try s.snapshot("task")
    try s.selectNoteText(CFRange(location: 13, length: 5))
    try waitFor("the word quiet selected") { s.selectedNoteText == "quiet" }
    try s.press("Expand note")
    try waitFor("expanded editor") { s.item("Restore note size") != nil }
    try s.snapshot("expanded")
    print("Selected after expansion: \(String(describing: s.selectedNoteText))")
    try waitFor("selection after expansion") { s.selectedNoteText == "quiet" }
    try s.key(53)
    try waitFor("return to panel") { s.panelWidth == 380 && s.item("Expand note") != nil }
    try waitFor("selection after returning to the board") { s.selectedNoteText == "quiet" }
    try s.key(0, text: "peaceful")
    try s.press("Expand note")
    try waitFor("expanded edit") { s.field("Markdown notes", "AXTextArea")?.contains("peaceful morning") == true }
    try s.key(6, flags: .maskCommand)
    try waitFor("undo after expanding") { s.field("Markdown notes", "AXTextArea")?.contains("quiet morning") == true }
    try s.key(53)
    try waitFor("restored editor after undo") { s.panelWidth == 380 }
    try s.key(6, flags: [.maskCommand, .maskShift])
    try waitFor("redo after collapse") { s.field("Markdown notes", "AXTextArea")?.contains("peaceful morning") == true }
    try s.key(6, flags: .maskCommand)
    try waitFor("original text restored") { s.field("Markdown notes", "AXTextArea")?.contains("quiet morning") == true }
    try s.dragDivider(by: -40)
    try s.snapshot("wider")
    try waitFor("resized panel") { s.panelWidth == 420 }
    try s.press("Markdown")
    try waitFor("complete source") { s.field("Markdown notes", "AXTextArea")?.contains("- [ ] Find a ryokan") == true }
    try s.snapshot("source")
    try s.press("Notes")
    try s.press("Find a ryokan")
    try waitFor("checkbox saved") { s.tasks[4].note.contains("- [x] Find a ryokan") }
    try s.focus("Markdown notes", "AXTextArea")
    try s.key(0, flags: .maskCommand)
    try s.key(0, text: "Kyoto at dawn 🌅")
    try s.press("Edit Send notes to the team")
    try waitFor("switching saves the previous note and selects the next task") {
        s.field("Task title") == "Send notes to the team" &&
        s.tasks[4].note.hasPrefix("Kyoto at dawn 🌅\n\n- [x] Compare flights") &&
        s.tasks[4].note.contains("- [x] Find a ryokan")
    }
    try s.focus("Markdown notes", "AXTextArea")
    try s.key(6, flags: .maskCommand)
    guard s.field("Markdown notes", "AXTextArea") == "Include the timeline and a link to the prototype."
    else { throw Failure("Undo crossed between notes") }
    try s.key(0, flags: .maskCommand)
    try s.key(0, text: "Share the revised timeline.")
    try waitFor("idle save") { s.tasks[1].note == "Share the revised timeline." }
    try s.key(6, flags: .maskCommand)
    try waitFor("undo within a note") { s.tasks[1].note == "Include the timeline and a link to the prototype." }
    try s.key(6, flags: [.maskCommand, .maskShift])
    try waitFor("redo within a note") { s.tasks[1].note == "Share the revised timeline." }
    try s.focus("Add a step")
    try s.key(0, text: "Share draft")
    try s.key(36)
    try waitFor("added step") { s.item("Share draft") != nil && s.tasks[1].note.contains("- [ ] Share draft") }
    try s.press("Markdown")
    try s.key(0, flags: .maskCommand)
    try s.press("Bold")
    try waitFor("Markdown formatting") { s.tasks[1].note.hasPrefix("**Share the revised timeline.") }
    try s.press("Notes")
    try s.key(53)
    try waitFor("restore left sidebar") { s.item("Settings") != nil && s.item("Expand note") == nil }
    try s.resize(980, 670)
    try s.press("Edit Plan the Kyoto trip")
    try waitFor("narrow window sheet") {
        s.item("Expand note") != nil && s.item("Task details width", role: "AXSplitter") == nil &&
        s.field("Markdown notes", "AXTextArea") == "Kyoto at dawn 🌅"
    }
    try s.snapshot("narrow")
    try s.press("Close")
    try s.resize(1320, 757)
    try waitFor("return to wide board") { s.item("Settings") != nil }
    try s.press("Edit Plan the Kyoto trip")
    try waitFor("restored split after narrowing") { s.panelWidth == 420 }
    try s.focus("Task title")
    try s.key(0, flags: .maskCommand)
    try s.key(51)
    try s.press("Edit Draft the project brief")
    try waitFor("invalid title blocks switching") { s.item("Discard unsaved edits") != nil && s.field("Task title") == "" }
    try s.focus("Task title")
    try s.key(0, text: "Plan the Kyoto trip")
    try s.press("Close")
    try waitFor("valid title allows closing") { s.panelWidth == nil }

    // The test owns this temporary workspace. Simulate an outside writer
    // without changing the JSON model, then recover the pending draft.
    try s.press("Edit Draft the project brief")
    let before = try Data(contentsOf: s.board)
    let external = before + Data([10])
    try external.write(to: s.board, options: .atomic)
    try s.focus("Markdown notes", "AXTextArea")
    try s.key(0, flags: .maskCommand)
    try s.key(0, text: "Keep the original design sketches.")
    try waitFor("recoverable autosave conflict") { s.item("Retry save") != nil }
    guard try Data(contentsOf: s.board) == external,
          s.field("Markdown notes", "AXTextArea") == "Keep the original design sketches."
    else { throw Failure("A conflict discarded unsaved text or replaced the outside edit") }
    try s.snapshot("conflict")
    try before.write(to: s.board, options: .atomic)
    try s.press("Retry save")
    try waitFor("successful retry") {
        s.item("Retry save") == nil && s.tasks[5].note == "Keep the original design sketches."
    }
    try s.key(3, flags: .maskCommand)
    try s.type("Arashiyama")
    try waitFor("search with panel open") { s.searchText == "Arashiyama" }
    try s.key(0, flags: .maskCommand)
    try s.key(0, text: "Kyoto")
    try waitFor("changed search") { s.searchText == "Kyoto" }
    try s.key(36)
    try waitFor("open from keyboard search") { s.field("Task title") == "Plan the Kyoto trip" }
    try s.key(53)
    try waitFor("closing preserves search") { s.panelWidth == nil && s.searchText == "Kyoto" }
    try s.key(53)
    try waitFor("leave search") { s.searchText == "" && s.item("Add to This Week") != nil }
}

struct NoteSnapshot: Equatable {
    let data: Data
    let inode: UInt64
    let modified: Date
}

func snapshotNotes(_ folder: URL) throws -> [String: NoteSnapshot] {
    let manager = FileManager.default
    var notes = [String: NoteSnapshot]()
    for file in try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        where file.pathExtension.lowercased() == "md" {
        let attrs = try manager.attributesOfItem(atPath: file.path)
        notes[file.lastPathComponent] = NoteSnapshot(data: try Data(contentsOf: file),
            inode: (attrs[.systemFileNumber] as! NSNumber).uint64Value, modified: attrs[.modificationDate] as! Date)
    }
    return notes
}

func checkArchive(_ folder: URL) throws {
    let dir = folder.appendingPathComponent("Archive check")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    let vault = dir.appendingPathComponent("Markdown Archive")
    let s = try Session(dir)
    defer { try? s.close() }
    try waitFor("mirrored board") {
        s.item("Edit Plan the Kyoto trip") != nil && (try? snapshotNotes(vault).count) == 12
    }
    try s.resize(1320, 757)
    try s.press("Settings")
    try waitFor("archive controls") { s.item("Refresh Markdown Archive") != nil && s.item("Open Markdown Archive") != nil }
    try s.snapshot("archive-settings")
    try s.press("Close")
    pump(0.35)
    let before = try snapshotNotes(vault)
    guard let name = before.keys.first(where: { $0.hasPrefix("plan-the-kyoto-trip--") }) else { throw Failure("Missing trip note") }
    let file = vault.appendingPathComponent(name)
    try s.press("Check Find a ryokan")
    try waitFor("checklist on disk") { (try? String(contentsOf: file, encoding: .utf8))?.contains("- [x] Find a ryokan") == true }
    let local = try snapshotNotes(vault)
    guard local.keys == before.keys && before.filter({ local[$0.key] != $0.value }).map(\.key) == [name] else {
        throw Failure("Checklist should change only the trip note")
    }
    print("Checklist changed 1 of 12 Markdown files.")
    try s.press("Edit Plan the Kyoto trip")
    let edited = try String(contentsOf: file, encoding: .utf8)
        .replacingOccurrences(of: "Start with a quiet morning in Arashiyama.", with: "Meet at Kyoto Station.")
        .replacingOccurrences(of: "title: \"Plan the Kyoto trip\"", with: "title: Kyoto itinerary")
        .replacingOccurrences(of: "- [ ] Book train tickets", with: "- [x] Book train tickets")
        .replacingOccurrences(of: "today_md_format: 2", with: "today_md_format: 2\ntags:\n  - holiday")
    try Data(edited.utf8).write(to: file, options: .atomic)
    let external = try snapshotNotes(vault)
    try waitFor("live refresh of open task without reactivation") {
        s.field("Task title") == "Kyoto itinerary" &&
        s.field("Markdown notes", "AXTextArea") == "Meet at Kyoto Station." &&
        s.tasks[4].note.contains("- [x] Book train tickets")
    }
    try s.snapshot("archive-update")
    guard try snapshotNotes(vault) == external else { throw Failure("Refreshing rewrote external edits") }
    try s.press("Close")
    let created = vault.appendingPathComponent("New plans.md")
    try Data("# Book a studio\n- [ ] Ask Zoë".utf8).write(to: created)
    try waitFor("imported new Markdown file") {
        s.tasks.count == 13 && s.item("Edit Book a studio") != nil
    }
    try s.press("Edit Book a studio")
    try s.focus("Markdown notes", "AXTextArea")
    try s.key(0, flags: .maskCommand)
    try s.key(0, text: "Local plan")
    let simultaneous = try String(contentsOf: created, encoding: .utf8)
        .replacingOccurrences(of: "# Book a studio", with: "External plan")
    try Data(simultaneous.utf8).write(to: created, options: .atomic)
    try waitFor("overlapping edits keep the local draft") {
        s.item("Keep both") != nil && s.field("Markdown notes", "AXTextArea") == "Local plan"
    }
    try s.snapshot("archive-conflict")
    try s.press("Keep both")
    try waitFor("both notes preserved") {
        s.tasks.count == 14 && s.tasks.contains(where: { $0.note.hasPrefix("Local plan") }) &&
        s.tasks.contains(where: { $0.note.hasPrefix("External plan") })
    }
    guard try String(contentsOf: created, encoding: .utf8) == simultaneous else { throw Failure("Overwrote outside change") }
    try s.close()
    let existing = try snapshotNotes(vault)
    let reopened = try Session(dir)
    defer { try? reopened.close() }
    try waitFor("reopen existing archive") { reopened.item("Edit Kyoto itinerary") != nil && reopened.tasks.count == 14 }
    try reopened.key(15, flags: [.maskCommand, .maskShift])
    pump(0.6)
    try reopened.close()
    guard try snapshotNotes(vault) == existing else { throw Failure("No-op refresh touched a file") }
    print("Verified live refresh, new files, conflict recovery and 0 of 14 files changed after relaunch.")
}

func checkBoardEntry(_ folder: URL) throws {
    let dir = folder.appendingPathComponent("Board quick entry")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    let vault = dir.appendingPathComponent("Markdown Archive")
    let s = try Session(dir)
    defer { try? s.close() }
    do {
        try waitFor("focus control") { s.item("Focus Today") != nil && s.tasks.count == 12 }
        try s.resize(1320, 757)
        let before = try snapshotNotes(vault)
        try s.press("Collapse This Week")
        try waitFor("one collapsed lane") { s.item("Expand This Week") != nil && s.item("Add to Backlog") != nil }
        try s.press("Focus Today")
        try waitFor("focused board") { s.item("Show all lanes") != nil && s.item("Add to Backlog") == nil }
        try s.snapshot("focus-today")
        guard try snapshotNotes(vault) == before else { throw Failure("Folding a lane touched Markdown") }
        try s.card("Edit Send notes to the team", dropOn: "Expand This Week")
        try waitFor("collapsed drop destination") {
            s.tasks.first(where: { $0.title == "Send notes to the team" })?.lane == "Week"
        }
        try s.key(6, flags: .maskCommand)
        try waitFor("undo folded drop") { s.tasks[1].lane == "Today" }
        try s.key(3, flags: [.maskCommand, .maskShift])
        try waitFor("all lanes") { s.item("Add to This Week") != nil }
        try s.press("Add to This Week")
        try s.key(0, text: "Studio pickup")
        try waitFor("lane entry has focus") { s.field("Task in This Week") == "Studio pickup" && s.panelWidth == nil }
        try s.snapshot("inline-entry")
        try s.key(36)
        try waitFor("Return inserts one Week task") {
            s.tasks.count == 13 && s.tasks[0].title == "Studio pickup" && s.tasks[0].lane == "Week"
        }
        try s.press("Add to Backlog")
        try s.key(0, text: "Discard this")
        try s.key(53)
        try waitFor("Escape discards the inline title") { s.field("Task in Backlog") == nil && s.tasks.count == 13 }
        try s.press("Add to Today")
        try s.key(0, text: "Longer plan")
        try s.press("Open full editor")
        try waitFor("title in full editor") { s.field("Task title") == "Longer plan" && s.item("Lane: Today") != nil }
        try s.press("Cancel")
        pump(0.45)
        let file = vault.appendingPathComponent("Train.md")
        let note = "# Morning train\nMeet Zoë at the station.\n- [x] Sent agenda\n- [ ] Call Zoë\nLeave at nine.\n\n- [ ] Bring tickets"
        try Data(note.utf8).write(to: file)
        try s.press("Edit Morning train")
        try waitFor("open steps first") {
            guard let a = try? s.cardPoint("Call Zoë"), let b = try? s.cardPoint("Sent agenda") else { return false }
            return a.y < b.y
        }
        try s.snapshot("checklist")
        try s.press("Collapse checklist")
        try waitFor("checklist closed") { s.item("Expand checklist") != nil && s.item("Call Zoë") == nil }
        try s.snapshot("checklist-folded")
        try s.clickMarker("- [ ] Call Zoë")
        let checked = note.replacingOccurrences(of: "- [ ] Call Zoë", with: "- [x] Call Zoë")
        try waitFor("inline click saves exactly one check") { s.tasks.last?.note == checked }
        try s.key(6, flags: .maskCommand)
        try waitFor("undo marker") { s.tasks.last?.note == note }
        try s.press("Markdown")
        try s.clickMarker("- [ ] Bring tickets")
        let last = note.replacingOccurrences(of: "- [ ] Bring tickets", with: "- [x] Bring tickets")
        try waitFor("source marker writes Markdown") {
            s.tasks.last?.note == last && (try? String(contentsOf: file, encoding: .utf8))?.hasSuffix(last) == true
        }
        try s.press("Notes")
        try s.press("Expand checklist")
        try s.press("Close")
        try s.press("Focus Today")
        try s.close()
        let reopened = try Session(dir)
        defer { try? reopened.close() }
        try waitFor("saved view after reopening") {
            reopened.item("Show all lanes") != nil && reopened.tasks.count == 14 && reopened.tasks.last?.note == last
        }
        try reopened.close()
        print("Board entry, pinned lanes, collapsed drop, persistence and both inline editor modes passed.")
    } catch {
        try? s.snapshot("failed-board")
        throw error
    }
}

extension Session {
    var statusItem: AXUIElement? {
        guard let extras: AXUIElement = attribute(app, "AXExtrasMenuBar") else { return nil }
        let items: [AXUIElement] = attribute(extras, "AXChildren") ?? []
        return items.first(where: { item in
            let role: String? = attribute(item, "AXRole")
            return role == "AXMenuBarItem"
        })
    }

    func pressStatus() throws {
        try waitFor("menu bar icon") { self.statusItem != nil }
        guard let item = statusItem, AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
        else { throw Failure("Cannot press the status item") }
        pump(0.35)
    }

    func toggleSetting(_ title: String) throws {
        let element = item(title, role: "AXCheckBox") ?? item(title, role: "AXSwitch") ?? item(title)
        guard let element, AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else {
            throw Failure("No switch for \(title)")
        }
        pump(0.25)
        let url = board.deletingLastPathComponent().appendingPathComponent("preferences.json")
        if let values = try? JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String:Any] {
            print("Toggled", title, "menu", values["menu_bar"] ?? "-", "key", values["global_shortcut"] ?? "-", "hover", values["edge_preview"] ?? "-")
        }
    }

    var captureTitle: String? { field("Add a task to Today") }

    func clickCaptureField() throws {
        guard let field = item("Add a task to Today", role: "AXTextField"),
              let origin: AXValue = attribute(field, "AXPosition"), let size: AXValue = attribute(field, "AXSize")
        else { throw Failure("No visible Quick Add field") }
        var point = CGPoint.zero
        var dims = CGSize.zero
        AXValueGetValue(origin, .cgPoint, &point)
        AXValueGetValue(size, .cgSize, &dims)
        try click(CGPoint(x: point.x + 8, y: point.y + dims.height / 2))
    }

    func captureSnapshot(_ name: String, full: Bool = false) throws {
        guard let dir = ProcessInfo.processInfo.environment["TODAY_MD_TEST_CAPTURE_DIR"] else { return }
        let windows: [AXUIElement] = attribute(app, "AXWindows") ?? []
        let panel = windows.first { find($0, label: "Add a task to Today", role: "AXTextField") != nil }
        var args = ["-x"]
        if !full, let panel, let origin: AXValue = attribute(panel, "AXPosition"), let size: AXValue = attribute(panel, "AXSize") {
            var point = CGPoint.zero
            var dims = CGSize.zero
            AXValueGetValue(origin, .cgPoint, &point)
            AXValueGetValue(size, .cgSize, &dims)
            let crop = CGRect(origin: point, size: dims).insetBy(dx: -24, dy: -36).intersection(CGDisplayBounds(CGMainDisplayID()))
            let region = [crop.minX, crop.minY, crop.width, crop.height].map { String(Int($0)) }.joined(separator: ",")
            args += ["-R", region]
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = args + [dir + "/" + name + ".png"]
        pump(0.3)
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Failure("Could not capture \(name)") }
    }

    func visibleControls() -> [String] {
        func labels(_ element: AXUIElement) -> [String] {
            let role: String = attribute(element, "AXRole") ?? ""
            let name: String = attribute(element, "AXDescription") ?? ""
            let title: String = attribute(element, "AXTitle") ?? ""
            let children: [AXUIElement] = attribute(element, "AXChildren") ?? []
            let label = name.isEmpty ? title : name
            return (label.isEmpty ? [] : ["\(role) \(label)"]) + children.flatMap(labels)
        }
        let windows: [AXUIElement] = attribute(app, "AXWindows") ?? []
        return windows.flatMap(labels)
    }
}

func guestKey(_ code: CGKeyCode, modifiers: CGEventFlags = []) throws {
    guard FileManager.default.fileExists(atPath: "/Volumes/My Shared Files/inbox") else {
        throw Failure("Global keyboard check must be run inside the Tart guest")
    }
    for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        else { throw Failure("Could not create guest key") }
        event.flags = down ? modifiers : []
        event.post(tap: .cghidEventTap)
        pump(0.1)
    }
}

func testSystemShortcut() throws {
    try guestKey(27, modifiers: [.maskCommand, .maskShift])
}

// Do not target Today MD by PID for this check. Typing must follow the
// guest's real keyboard focus after the system-wide shortcut.
func typeInFloatingPanel(_ s: Session) throws {
    guard FileManager.default.fileExists(atPath: "/Volumes/My Shared Files/inbox"),
          s.captureTitle != nil else { throw Failure("No guest Quick Add panel") }
    if let input = s.item("Add a task to Today", role: "AXTextField") {
        let focused: Bool = attribute(input, "AXFocused") ?? false
        print("Guest field focus", focused, "app active", s.running.isActive, "modifier flags", NSEvent.modifierFlags.rawValue)
    }
    // Send ordinary, unmodified US key positions for 'postcard'.
    for key: CGKeyCode in [35, 31, 1, 17, 8, 0, 15, 2] {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)
            else { throw Failure("Cannot create guest typing event") }
            event.flags = []
            event.post(tap: .cghidEventTap)
            pump(0.026)
        }
    }
    pump(0.25)
    print("Capture text received from the guest keyboard:", s.captureTitle ?? "no field")
}

// Exercise the actual registration failure without relying on a second
// installation of Today MD or changing any shortcuts in System Settings.
func checkShortcutCollision(_ s: Session) throws {
    try s.toggleSetting("Global Quick Add shortcut")
    do {
        var reservation: EventHotKeyRef?
        let token = EventHotKeyID(signature: 0x544d5458, id: 8)
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_Minus), UInt32(cmdKey | shiftKey),
                                         token, GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &reservation)
        guard status == noErr, let reservation else { throw Failure("Could not reserve guest hotkey \(status)") }
        defer { UnregisterEventHotKey(reservation) }
        try s.toggleSetting("Global Quick Add shortcut")
        try waitFor("hotkey conflict visible in settings") {
            s.hasText("Shortcut unavailable. Free it in the other app, then turn this switch off and on to retry.")
        }
        try s.snapshot("shortcut-conflict")
        try s.toggleSetting("Global Quick Add shortcut")
    }
    try s.toggleSetting("Global Quick Add shortcut")
    try waitFor("hotkey available again") { s.hasText("Press Shift-Command-Minus in any app to add a task to Today.") }
    print("Hotkey contention, release and retry passed.")
}

func testMovePointer(_ x: CGFloat, _ y: CGFloat) throws {
    guard let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                              mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)
    else { throw Failure("Could not move guest pointer") }
    event.post(tap: .cghidEventTap)
    pump(0.45)
}

func checkCapture(_ folder: URL) throws {
    guard FileManager.default.fileExists(atPath: "/Volumes/My Shared Files/inbox") else {
        throw Failure("System input checks require the isolated Tart guest")
    }
    let dir = folder.appendingPathComponent("Menu and keyboard capture")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    let vault = dir.appendingPathComponent("Markdown Archive")
    let s = try Session(dir)
    defer { try? s.close() }
    do {
        try waitFor("open board") { s.item("Focus Today") != nil && s.tasks.count == 12 }
        try s.resize(1320, 757)
        try s.press("Settings")
        try s.press("Menu Bar & Quick Add")
        try waitFor("capture settings") { s.item("Back to Settings") != nil }
        try s.snapshot("capture-settings")
        try s.toggleSetting("Show in menu bar")
        try waitFor("menu bar item removed") { s.statusItem == nil }
        try s.toggleSetting("Show in menu bar")
        try waitFor("menu bar item added") { s.statusItem != nil }
        try s.press("Back to Settings")
        try s.press("Close")
        pump(0.45)
        let baseline = try snapshotNotes(vault)
        try s.pressStatus()
        try waitFor("today menu") { s.captureTitle != nil && s.item("Finish Send notes to the team") != nil }
        try s.captureSnapshot("menu-bar")
        try s.press("Quick Add list: No List")
        try s.key(125)
        try s.key(125)
        try s.key(36)
        try waitFor("choose the Work list") { s.item("Quick Add list: Work") != nil }
        try s.key(0, text: "Send receipts")
        try waitFor("menu keyboard focus") { s.captureTitle == "Send receipts" }
        try s.captureSnapshot("menu-entry")
        try s.key(36)
        try waitFor("menu submission") {
            s.tasks.count == 13 && s.tasks.first?.title == "Send receipts" && s.tasks.first?.list == 1 &&
            s.tasks.first?.lane == "Today" && s.captureTitle == ""
        }
        let added = try snapshotNotes(vault)
        guard added.count == 13 && baseline.allSatisfy({ added[$0.key] == $0.value }) else {
            throw Failure("Adding a menu task changed other Markdown files")
        }
        try s.press("Finish Send receipts")
        try waitFor("menu completion") { s.tasks.first?.done == true && s.item("Finish Send receipts") == nil }
        let done = try snapshotNotes(vault)
        guard done.keys == added.keys && done.filter({ added[$0.key] != $0.value }).count == 1 else {
            throw Failure("Expected one Markdown change from the menu")
        }
        try s.press("Open Send notes to the team in Today MD")
        try waitFor("menu navigates to task") { s.captureTitle == nil && s.field("Task title") == "Send notes to the team" }
        try s.press("Close")
        try s.pressStatus()
        try s.key(0, text: "Save for later")
        try waitFor("menu draft") { s.captureTitle == "Save for later" }
        try s.card("All Tasks")
        try waitFor("outside click dismisses the menu") { s.captureTitle == nil }
        try s.pressStatus()
        try waitFor("reopen keeps unsent draft") { s.captureTitle == "Save for later" }
        try guestKey(53)
        try waitFor("cancel menu draft") { s.captureTitle == nil && s.tasks.count == 13 }
        try s.key(13, flags: .maskCommand)
        try waitFor("menu keeps the process alive with its board closed") {
            s.item("Focus Today") == nil && !s.running.isTerminated && s.statusItem != nil
        }
        print("Menu item, settings, list assignment, one-file completion, task navigation and closing the board passed.")
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
            throw Failure("Guest Finder unavailable")
        }
        _ = finder.activate(options: [])
        try waitFor("a different active app in the guest") { finder.isActive && !s.running.isActive }
        let mid = CGDisplayBounds(CGMainDisplayID()).midX
        try testMovePointer(mid, 2)
        var previewIssue: Error?
        do {
            try waitFor("passive top-edge preview") { s.captureTitle != nil && finder.isActive }
            try s.captureSnapshot("edge-preview")
            print("Top edge preview appeared without activating Today MD.")
        } catch {
            previewIssue = error
            print("Preview failed", error, "Guest mouse", NSEvent.mouseLocation, "Finder active", finder.isActive)
            try? s.captureSnapshot("failed-preview", full: true)
        }
        try testMovePointer(mid, 420)
        try waitFor("preview hides without taking focus") { s.captureTitle == nil && finder.isActive }
        try testMovePointer(mid, 2)
        try waitFor("top-edge preview can reopen") { s.captureTitle != nil }
        try s.clickCaptureField()
        try typeInFloatingPanel(s)
        try testMovePointer(mid, 420)
        try waitFor("clicked preview stays open while editing") { s.captureTitle == "postcard" }
        try guestKey(53)
        try waitFor("cancel clicked preview") { finder.isActive && s.captureTitle == nil && s.tasks.count == 13 }
        print("Dismissal preserves the draft. Clicking the preview receives input, Escape cancels it.")
        try testSystemShortcut()
        try waitFor("global shortcut opens Quick Add") { s.captureTitle != nil }
        try typeInFloatingPanel(s)
        try waitFor("typing from a different foreground app") { s.captureTitle == "postcard" }
        try s.captureSnapshot("quick-add")
        try guestKey(36)
        try waitFor("quick task persisted with the board closed") {
            s.tasks.count == 14 && s.tasks.first?.title == "postcard" && s.tasks.first?.lane == "Today" && s.tasks.first?.list == nil &&
            s.captureTitle == nil && s.item("Focus Today") == nil && finder.isActive
        }
        let after = try snapshotNotes(vault)
        guard after.count == 14 && done.allSatisfy({ after[$0.key] == $0.value }) else {
            throw Failure("Quick Add rewrote other Markdown notes")
        }
        try testSystemShortcut()
        try waitFor("second Quick Add") { s.captureTitle == "" }
        try s.key(0, text: "Cancel draft")
        try guestKey(53)
        try waitFor("Escape cancels Quick Add") { s.captureTitle == nil && s.tasks.count == 14 }
        try s.pressStatus()
        try waitFor("menu accessible with board closed") { s.item("Finish postcard") != nil }
        try s.press("Open Today MD")
        try waitFor("workspace restored") { s.item("Edit postcard") != nil && s.running.isActive }
        try s.press("Settings")
        try s.press("Menu Bar & Quick Add")
        try checkShortcutCollision(s)
        try s.toggleSetting("Top-edge preview")
        try s.toggleSetting("Global Quick Add shortcut")
        try s.press("Close")
        try testMovePointer(mid, 2)
        guard s.captureTitle == nil else { throw Failure("Disabled top edge still opens a preview") }
        try testMovePointer(mid, 420)
        try s.pressStatus()
        try s.press("Quit Today MD")
        try waitFor("menu quit") { s.running.isTerminated }
        print("Verified exit of PID \(s.running.processIdentifier)")
        let reopened = try Session(dir)
        defer { try? reopened.close() }
        try waitFor("captured tasks survive quit") {
            reopened.tasks.count == 14 && reopened.tasks.first?.title == "postcard" &&
                reopened.tasks[1].title == "Send receipts" && reopened.tasks[1].done
        }
        try reopened.press("Settings")
        try reopened.press("Menu Bar & Quick Add")
        try reopened.toggleSetting("Show in menu bar")
        try reopened.press("Close")
        pump(0.35)
        try reopened.key(13, flags: .maskCommand)
        try waitFor("close exits with the menu bar disabled") { reopened.running.isTerminated }
        print("Verified exit of PID \(reopened.running.processIdentifier)")
        try reopened.close()
        guard try snapshotNotes(vault) == after else { throw Failure("Relaunch touched the archive") }
        if let previewIssue { throw previewIssue }
        print("Preview, global shortcut, cancel, quit, reopen and archive checks passed.")
    } catch {
        try? s.captureSnapshot("failed-capture", full: true)
        print("Test app controls at failure", s.visibleControls().suffix(42))
        if s.captureTitle != nil { try? s.key(53) }
        if s.item("Back to Settings") != nil { try? s.press("Close") }
        throw error
    }
}

func localDay(_ date: Date = Date()) -> Int {
    Int(date.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT(for: date))) / 86400
}

func dayText(_ day: Int) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(secondsFromGMT: 0)
    f.dateFormat = "yyyy-MM-dd"
    return f.string(from: Date(timeIntervalSince1970:Double(day)*86400))
}

func checkPlanner(_ folder: URL) throws {
    let dir = folder.appendingPathComponent("Calendar planner")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    let vault = dir.appendingPathComponent("Markdown Archive")
    let s = try Session(dir)
    defer { try? s.close() }
    do {
        let today = localDay()
        let monday = today - (today + 3) % 7
        try waitFor("Calendar planner control") { s.item("Calendar planner") != nil && s.tasks.count == 12 }
        try s.resize(1320,757)
        let initial = try snapshotNotes(vault)
        try s.key(20, flags: .maskCommand)
        try waitFor("planner task shelf") { s.item("New time block") != nil && s.item("New planner task") != nil }
        try s.snapshot("planner-empty")
        try s.press("Next week")
        try waitFor("calendar moved ahead") { s.item("Add block \(dayText(monday+7))") != nil }
        try s.press("Previous week")
        try waitFor("back to Monday") { s.item("Add block \(dayText(monday))") != nil }
        try s.press("Calendar settings")
        try waitFor("calendar opt-in") { s.item("Connect macOS Calendar") != nil }
        try s.snapshot("calendar-local")
        try s.press("30m")
        try s.press("Close")
        pump(0.4)
        guard try snapshotNotes(vault) == initial else { throw Failure("Calendar navigation changed a note") }
        let first = "Polish the onboarding flow"
        let head = try s.rect("Add block \(dayText(monday+1))")
        let source = try s.cardPoint("Plan \(first)")
        try s.doubleClickTime(at:CGPoint(x:head.midX,y:head.maxY+205))
        try waitFor("double click takes the date and length from the grid") {
            s.field("Block date")==dayText(monday+1) && s.field("Block minutes")=="30"
        }
        try s.key(53)
        pump(0.4)
        guard s.tasks.count == 12 else {throw Failure("Cancelling new block created a task")}
        try s.drag(from:source,to:CGPoint(x:head.midX,y:head.maxY+205))
        pump(0.6); print("Dropped block length", s.block(first)?.minutes ?? -1)
        try waitFor("drop reserves the 45 minute estimate") { s.block(first)?.minutes == 45 }
        guard let slot = s.block(first), slot.start/1440 == monday+1, slot.start%15 == 0 else {
            throw Failure("Wrong day or grid precision")
        }
        let after = try snapshotNotes(vault)
        let changed = after.filter { initial[$0.key] != $0.value }
        guard changed.count == 1, let file = changed.first,
              String(decoding:file.value.data,as:UTF8.self).contains("today_md_minutes: 45") else {
            throw Failure("Scheduling should update exactly one note")
        }
        let box = try s.rect("Time block \(first)")
        let destination = try s.rect("Add block \(dayText(monday+3))")
        print("Time block", box, "day target",destination)
        try s.drag(from:CGPoint(x:box.midX,y:box.midY),to:CGPoint(x:destination.midX,y:box.midY+33))
        try waitFor("block moved two days and half an hour") { s.block(first)?.start == slot.start+2*1440+30 }
        let moved = try s.rect("Time block \(first)")
        try s.drag(from:CGPoint(x:moved.midX,y:moved.maxY-3),to:CGPoint(x:moved.midX,y:moved.maxY+29))
        try waitFor("resize lower edge") { s.block(first)?.minutes == 75 }
        let longer = try s.rect("Time block \(first)")
        try s.drag(from:CGPoint(x:longer.midX,y:longer.minY+3),to:CGPoint(x:longer.midX,y:longer.minY-13))
        try waitFor("resize upper edge") { s.block(first)?.minutes == 90 }
        try s.key(6,flags:.maskCommand)
        try waitFor("undo resize") { s.block(first)?.minutes == 75 }
        try s.key(6,flags:[.maskCommand,.maskShift])
        try waitFor("redo resize") { s.block(first)?.minutes == 90 }
        print("Drag, move, both resize handles, undo, redo and selective Markdown writes passed.")
        func plan(_ title: String, _ day: Int, _ time: String, _ duration: String) throws {
            try s.press("Schedule \(title)")
            try s.replace("Block date", with: dayText(day))
            try s.replace("Block start", with: time)
            try s.press(duration)
            try s.press("Schedule")
            try waitFor("scheduled \(title)") { s.block(title) != nil && s.field("Block start") == nil }
            pump(0.35)
        }
        try plan("Send notes to the team",monday,"08:30","1h")
        try plan("Plan the Kyoto trip",monday+2,"10:00","1h 30m")
        try plan("Pick up film rolls",monday+4,"09:00","1h")
        try plan("Book a climbing session",monday+5,"11:00","1h 30m")
        try s.press("Add block \(dayText(monday+1))")
        try s.replace("Task title", with:"Review designs")
        try s.replace("Block start",with:"25:00")
        try s.press("Schedule")
        try waitFor("invalid time warning") { s.hasText("Use YYYY-MM-DD and a 24-hour time such as 09:30.") && s.tasks.count == 12 }
        try s.replace("Block start",with:"09:15")
        try s.press("1h")
        try s.snapshot("schedule-editor")
        try s.press("Schedule")
        try waitFor("new scheduled task") { s.tasks.count == 13 && s.block("Review designs")?.minutes == 60 }
        pump(0.4)
        try s.snapshot("calendar-planner")
        try s.key(43,flags:.maskCommand)
        try s.press("Dark")
        try s.press("Close")
        pump(0.4)
        try s.snapshot("planner-dark")
        try s.key(43,flags:.maskCommand)
        try s.press("System")
        try s.press("Close")
        pump(0.4)
        try s.press("Toggle task shelf")
        try waitFor("hidden task shelf") { s.item("New planner task")==nil && s.item("Time block Review designs") != nil }
        try s.press("Toggle task shelf")
        try s.press("Time block Review designs")
        try s.press("Next free")
        guard let time = s.field("Block start"), time >= "08:00", time <= "19:00" else { throw Failure("Invalid next free time") }
        try s.press("Remove block")
        try waitFor("time block deletion confirmation") { s.hasText("Remove this time block?") }
        try s.key(36)
        try waitFor("removed only the block") { s.block("Review designs") == nil && s.tasks.count == 13 }
        pump(0.4)
        try s.press("Board view")
        try s.key(13,flags:[.maskCommand,.maskShift])
        try waitFor("upcoming seven days") {
            s.item("Add on \(dayText(today))") != nil && s.item("Add on \(dayText(today+6))") != nil
        }
        try s.card("Edit Review designs",dropOn:"Add on \(dayText(today+1))")
        try waitFor("agenda auto finds a free slot tomorrow") { s.block("Review designs").map { $0.start/1440 == today+1 } == true }
        try s.snapshot("upcoming-week")
        try s.press("Next week")
        try waitFor("agenda advances a week") { s.item("Add on \(dayText(today+7))") != nil }
        try s.press("Go to today")
        try s.resize(900,600)
        try waitFor("compact task shelf beside agenda") { s.item("New planner task") != nil && s.item("Close week") != nil }
        try s.snapshot("week-compact")
        try s.press("Open planner")
        try s.snapshot("planner-compact")
        let expected = try snapshotNotes(vault)
        try s.close()
        let again = try Session(dir)
        defer { try? again.close() }
        try waitFor("reopen the planner with saved times") { again.item("Calendar settings") != nil && again.block(first)?.minutes == 90 }
        try again.close()
        guard try snapshotNotes(vault) == expected else { throw Failure("Reopen rewrote scheduled notes") }
        print("Planner, precise time editing, free time, unscheduling, week view, compact layout and relaunch passed.")
    } catch {
        try? s.captureSnapshot("failed-planner",full:true)
        print("Planner controls",s.visibleControls().suffix(38))
        if s.field("Block start") != nil || s.item("Connect macOS Calendar") != nil { try? s.key(53) }
        throw error
    }
}

// These checks never run in a standard launch. Both app bundles and their
// test data must be on the isolated macOS guest.
func guestCalendarPrompt(for name: String) -> Bool {
    guard FileManager.default.fileExists(atPath:"/Volumes/My Shared Files/inbox") else { return false }
    let candidates = NSWorkspace.shared.runningApplications.filter {
        ["com.apple.CoreServicesUIAgent","com.apple.UserNotificationCenter","com.apple.SecurityAgent",
         "com.apple.usernotificationsui","com.apple.tccd","com.apple.SystemUIServer",
         "com.today-md.blood","com.today-md.guest-calendar-fixture"].contains($0.bundleIdentifier ?? "")
    }
    func inspect(_ node: AXUIElement, depth: Int, words: inout [String], accept: inout AXUIElement?) {
        guard depth<10 else {return}
        let role:String = attribute(node,"AXRole") ?? ""
        for key in ["AXTitle","AXDescription","AXValue"] {
            guard let text: String = attribute(node,key), !text.isEmpty else {continue}
            words.append(text.lowercased())
            if role == "AXButton" && ["allow full access","allow full calendar access","allow"].contains(text.lowercased()) { accept = node }
        }
        let nodes:[AXUIElement] = attribute(node,"AXChildren") ?? []
        for child in nodes { inspect(child,depth:depth+1,words:&words,accept:&accept) }
    }
    for candidate in candidates {
        let process=AXUIElementCreateApplication(candidate.processIdentifier)
        AXUIElementSetMessagingTimeout(process,0.25)
        let windows:[AXUIElement] = attribute(process,"AXWindows") ?? []
        for w in windows {
            var words=[String](),accept:AXUIElement?
            inspect(w,depth:0,words:&words,accept:&accept)
            let message=words.joined(separator:" ")
            // macOS names the app by its file name, which a test run may change.
            let tested = URL(fileURLWithPath: CommandLine.arguments.dropFirst(2).first ?? "dist/Today MD.app")
                .deletingPathExtension().lastPathComponent.lowercased()
            let expected = name=="Today MD" ? (message.contains("today md") || message.contains(tested))
                : (message.contains("calendar fixture") || message.contains("calendarfixture"))
            if let accept,expected,message.contains("calendar"), message.contains("access") {
                if AXUIElementPerformAction(accept,kAXPressAction as CFString) == .success {
                    print("Approved fixture-only Calendar access in the guest for",name)
                    return true
                }
            }
        }
    }
    return false
}

final class Fixture {
    let name=UUID().uuidString
    let bundle:URL
    let out:URL
    var file:URL { out.appendingPathComponent("fixture-\(name).txt") }
    init() throws {
        guard let app = ProcessInfo.processInfo.environment["TODAY_MD_FIXTURE_APP"],
              let results = ProcessInfo.processInfo.environment["TODAY_MD_TEST_CAPTURE_DIR"],
              results.hasPrefix("/Volumes/My Shared Files/results/calendar-"),
              app.hasPrefix(NSHomeDirectory()+"/Applications/CodexTests/PlannerFixture."),
              FileManager.default.fileExists(atPath:"/Volumes/My Shared Files/inbox")
        else { throw Failure("Not an isolated calendar fixture") }
        bundle=URL(fileURLWithPath:app)
        out=URL(fileURLWithPath:results)
    }
    @discardableResult func perform(_ action: String) throws -> [String:Any] {
        let config=NSWorkspace.OpenConfiguration()
        config.arguments=["--tart-only",action,name,out.path]
        config.createsNewApplicationInstance=true
        config.activates=false
        let result=out.appendingPathComponent("fixture-\(action).json")
        guard !FileManager.default.fileExists(atPath:result.path) else {throw Failure("Unexpected prior fixture file")}
        var launched:NSRunningApplication?,problem:Error?
        NSWorkspace.shared.openApplication(at:bundle,configuration:config) { launched=$0; problem=$1 }
        try waitFor("fixture launch"){ launched != nil || problem != nil }
        guard let process=launched, process.bundleURL?.resolvingSymlinksInPath().path==bundle.resolvingSymlinksInPath().path else {
            throw Failure("Guest calendar fixture launch failed \(String(describing:problem))")
        }
        print("Fixture PID \(process.processIdentifier) in \(bundle.path) for \(action), stop with terminate()")
        defer {
            if !process.isTerminated && process.bundleURL?.resolvingSymlinksInPath().path==bundle.resolvingSymlinksInPath().path {
                _=process.terminate()
                try? waitFor("fixture quit"){process.isTerminated}
            }
            print("Fixture exit \(process.processIdentifier)",process.isTerminated)
        }
        let deadline=Date().addingTimeInterval(22)
        var accepted=false
        while !process.isTerminated && Date()<deadline {
            pump(0.18)
            if action=="seed" && !accepted && !process.isTerminated { accepted=guestCalendarPrompt(for:"Calendar Fixture") }
        }
        guard process.isTerminated else { throw Failure("Calendar helper did not exit") }
        let obj=try JSONSerialization.jsonObject(with: Data(contentsOf:result)) as! [String:Any]
        guard obj["ok"] as? Bool == true else {throw Failure("Calendar fixture \(action) failed: \(obj["error"] ?? "no details")")}
        return obj
    }
}
func checkEventKit(_ folder: URL) throws {
    let fixture = try Fixture()
    let dir = folder.appendingPathComponent("Calendar connection")
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
    var s = try Session(dir)
    defer { try? s.close() }
    defer {
        if FileManager.default.fileExists(atPath:fixture.file.path),
           !FileManager.default.fileExists(atPath:fixture.out.appendingPathComponent("fixture-cleanup.json").path) {
            do { try fixture.perform("cleanup") } catch { print("Cleanup issue",error) }
        }
    }
    do {
        try waitFor("calendar launch"){s.item("Calendar planner") != nil}
        try s.resize(1320,757)
        let seed = try fixture.perform("seed")
        guard let calendarName=seed["title"] as? String,seed["blocks"] as? Int == 0 else {throw Failure("Failed to prepare local test calendar")}
        let identifier = try String(contentsOf:fixture.file,encoding:.utf8)
        print("Created isolated calendar",calendarName)
        _=s.running.activate(options:[])
        try s.press("Calendar planner")
        try s.press("Calendar settings")
        try s.press("Connect macOS Calendar")
        let until=Date().addingTimeInterval(18)
        var permission=false
        let toggle="Toggle calendar "+calendarName
        while s.item(toggle)==nil && Date()<until {
            if !permission { permission=guestCalendarPrompt(for:"Today MD") }
            pump(0.25)
        }
        guard s.item(toggle) != nil else { throw Failure("New calendar is missing from settings") }
        try s.snapshot("connected-calendars")
        try s.press(toggle)
        try s.press("Close")
        pump(0.35)
        guard s.item("Calendar event Design review")==nil else {throw Failure("Calendar visibility filter ignored")}
        try s.press("Calendar settings")
        try s.press("Show all calendars")
        let prefs=dir.appendingPathComponent("calendar-settings.json")
        func destination() throws -> String? {
            let obj=try JSONSerialization.jsonObject(with: Data(contentsOf:prefs)) as? [String:Any]
            return obj?["destination"] as? String
        }
        let choices=s.visibleControls().filter{$0.contains("Toggle calendar ")}.count
        for i in 0...choices {
            try s.press("Choose destination calendar")
            try s.key(115)
            for _ in 0...i {try s.key(125)}
            try s.key(36)
            pump(0.3)
            if try destination()==identifier {break}
        }
        guard try destination()==identifier else { throw Failure("Did not select the synthetic calendar. Refusing to write.") }
        try s.press("Close")
        pump(0.4)
        try waitFor("meetings and all-day event") {
            s.item("Calendar event Design review") != nil && s.item("Calendar event Studio sync") != nil && s.item("All day Team offsite") != nil
        }
        try s.snapshot("calendar-meetings")
        let a=try s.rect("Calendar event Design review"),b=try s.rect("Calendar event Studio sync")
        guard !a.intersects(b) else { throw Failure("Overlapping meetings obscured one another") }
        try s.press("Calendar event Design review")
        try waitFor("safe inspection") { s.hasText("Studio 2") && s.item("Remove block")==nil }
        try s.snapshot("read-only-event")
        try s.press("Done")
        pump(0.4)
        let task="Send notes to the team"
        try s.press("Schedule "+task)
        try s.replace("Block date", with:dayText(localDay()))
        try s.replace("Block start",with:"12:00")
        try s.press("1h")
        try s.press("Schedule")
        let ledger=dir.appendingPathComponent("calendar-links.json")
        try waitFor("write to EventKit and local task") {
            s.block(task)?.calendar==identifier && FileManager.default.fileExists(atPath:ledger.path)
        }
        func verify(_ result:[String:Any],minutes:Int?,time:Int?) throws {
            let items=result["items"] as? [[String:Any]] ?? []
            let ordinary=items.filter{$0["managed"] as? Bool == false}
            let initial=(seed["items"] as? [[String:Any]] ?? [])
            guard Set(try ordinary.map{try JSONSerialization.data(withJSONObject:$0,options:.sortedKeys)}) ==
                Set(try initial.map{try JSONSerialization.data(withJSONObject:$0,options:.sortedKeys)}) else {
                throw Failure("Unrelated calendar events changed")
            }
            let managed=items.filter{$0["managed"] as? Bool == true}
            if let minutes {
                guard managed.count==1,managed[0]["duration"] as? Int==minutes, managed[0]["minute"] as? Int==time,
                      managed[0]["title"] as? String==task else {throw Failure("Incorrect linked block")}
            } else if !managed.isEmpty {throw Failure("Unexpected managed event")}
        }
        try verify(fixture.perform("read"),minutes:60,time:720)
        try s.snapshot("calendar-linked")
        let vault=dir.appendingPathComponent("Markdown Archive")
        let saved=try snapshotNotes(vault)
        try s.close()
        s=try Session(dir)
        try waitFor("calendar, task and events after relaunch") {
            s.item("Time block "+task) != nil && s.item("Calendar event Design review") != nil && s.block(task)?.minutes==60
        }
        try s.resize(1320,757)
        try verify(fixture.perform("read-reopen"),minutes:60,time:720)
        guard try snapshotNotes(vault) == saved else { throw Failure("Reopening a linked task rewrote a note") }
        print("Reopening the linked task produced no duplicate event or Markdown writes.")
        try s.press("Time block "+task)
        try s.replace("Block start",with:"13:00")
        try s.press("30m")
        try s.press("Save changes")
        try waitFor("time updated") { s.block(task)?.minutes==30 }
        try verify(fixture.perform("read-change"),minutes:30,time:780)
        let beforeMove=try snapshotNotes(vault)
        try fixture.perform("move")
        try waitFor("external move updates Blood and changes lane"){
            s.block(task)?.start==(localDay()+1)*1440+870 && s.block(task)?.minutes==45 &&
                s.tasks.first(where:{$0.title==task})?.lane=="Week"
        }
        try verify(fixture.perform("read-external"),minutes:45,time:870)
        let afterMove=try snapshotNotes(vault)
        let affected=afterMove.filter { beforeMove[$0.key] != $0.value }
        guard affected.count==1, let note=affected.first,
              note.key.hasPrefix("send-notes-to-the-team--"),
              String(decoding:note.value.data,as:UTF8.self).contains("today_md_minutes: 45")
        else {throw Failure("External calendar edit rewrote an unexpected note")}
        print("Real EventKit creation, rescheduling, outside edits, filtering and read-only event checks passed.")
        try s.press("Schedule "+task)
        try s.press("Remove block")
        try waitFor("confirm removal"){s.hasText("Remove this time block?")}
        try s.key(36)
        try waitFor("linked block removed"){s.block(task)==nil && s.tasks.count==12}
        try verify(fixture.perform("read-deleted"),minutes:nil,time:nil)
        try s.key(6,flags:.maskCommand)
        try waitFor("undo restores the calendar block"){s.block(task)?.minutes==45}
        try verify(fixture.perform("read-undo"),minutes:45,time:870)
        try s.key(6,flags:[.maskCommand,.maskShift])
        try waitFor("redo removes it"){s.block(task)==nil}
        try verify(fixture.perform("read-redo"),minutes:nil,time:nil)
        try s.press("Calendar settings")
        try s.press("Disconnect")
        try waitFor("disconnected"){s.item("Connect macOS Calendar") != nil}
        try s.press("Close")
        pump(0.35)
        try s.close()
        try fixture.perform("cleanup")
        print("Verified deletion, undo, redo, disconnect and cleanup of the test calendar.")
    } catch {
        try? s.captureSnapshot("failed-events",full:true)
        print("Calendar controls",s.visibleControls().suffix(30))
        if s.field("Block start") != nil || s.item("Disconnect") != nil {try? s.key(53)}
        throw error
    }
}

// ---- Workspace, folder sync and imports ----
struct Work: Decodable {
    struct Plan: Decodable { let placement: String?; let minutes: Int?; let completed: Int?; let source: UInt64? }
    struct List: Decodable { let id: UInt64; let name: String }
    struct Item: Decodable {
        let id: UInt64, title: String, note: String, lane: String, done: Bool, starred: Bool
        let list: UInt64?, plan: Plan
        var group: String { lane == "Today" ? (plan.placement == "Later" ? "Later" : "Next") : lane == "Week" ? "Week" : (plan.placement == "Inbox" ? "Inbox" : "Backlog") }
    }
    let lists: [List], tasks: [Item]
}

func ok(_ text: String) { print("PASS", text) }

extension Session {
    var work: Work? { (try? Data(contentsOf: board)).flatMap { try? JSONDecoder().decode(Work.self, from: $0) } }
    func t(_ title: String) -> Work.Item? { work?.tasks.first { $0.title == title } }
    var openTitle: String? { field("Task title") }
    var note: String? { field("Markdown notes", "AXTextArea") }

    func front() throws {
        for _ in 0..<5 where !running.isActive { _ = running.activate(options: [.activateAllWindows]); pump(0.25) }
        try waitFor("active window") { self.running.isActive }
    }

    // Popups, menus and alerts carry a title instead of a description.
    func titled(_ title: String, _ roles: Set<String>) -> AXUIElement? {
        func walk(_ el: AXUIElement, _ depth: Int) -> AXUIElement? {
            let role: String = attribute(el, "AXRole") ?? ""
            let name: String? = attribute(el, "AXTitle")
            if roles.contains(role) && name == title { return el }
            if depth > 14 { return nil }
            let children: [AXUIElement] = attribute(el, "AXChildren") ?? []
            for child in children { if let hit = walk(child, depth + 1) { return hit } }
            return nil
        }
        return walk(app, 0)
    }

    func menu(_ bar: String, _ title: String) throws {
        try front()
        guard let root: AXUIElement = attribute(app, "AXMenuBar") else { throw Failure("No menu bar") }
        let bars: [AXUIElement] = attribute(root, "AXChildren") ?? []
        for b in bars where (attribute(b, "AXTitle") as String?) == bar {
            let menus: [AXUIElement] = attribute(b, "AXChildren") ?? []
            for m in menus {
                let items: [AXUIElement] = attribute(m, "AXChildren") ?? []
                if let item = items.first(where: { (attribute($0, "AXTitle") as String?) == title }) {
                    _ = AXUIElementPerformAction(item, kAXPressAction as CFString)
                    pump(0.35); return
                }
            }
        }
        throw Failure("No menu item \(bar) > \(title)")
    }

    // Open a popup by clicking its button, then pick a row.
    func pick(_ button: String, _ choice: String) throws {
        try front()
        try click(try cardPoint(button))
        try waitFor("popup row \(choice)") { self.titled(choice, ["AXMenuItem"]) != nil }
        guard let row = titled(choice, ["AXMenuItem"]) else { throw Failure("No row \(choice)") }
        // Skip the menu bar: a popup row is on screen and has a size.
        _ = AXUIElementPerformAction(row, kAXPressAction as CFString)
        pump(0.35)
    }

    func answer(_ button: String) throws {
        try waitFor("dialog button \(button)") { self.titled(button, ["AXButton"]) != nil }
        guard let b = titled(button, ["AXButton"]), AXUIElementPerformAction(b, kAXPressAction as CFString) == .success
        else { throw Failure("Cannot answer \(button)") }
        pump(0.4)
    }

    func dialogText(_ part: String) -> Bool {
        func walk(_ el: AXUIElement, _ depth: Int) -> Bool {
            if let v: String = attribute(el, "AXValue"), v.contains(part) { return true }
            if depth > 10 { return false }
            let children: [AXUIElement] = attribute(el, "AXChildren") ?? []
            return children.contains { walk($0, depth + 1) }
        }
        let windows: [AXUIElement] = attribute(app, "AXWindows") ?? []
        return windows.contains { walk($0, 0) }
    }

    // Type a path in an open or save panel through the guest's keyboard focus.
    func panel(_ path: String, confirm: String) throws {
        try waitFor("file panel") { self.titled(confirm, ["AXButton"]) != nil }
        try front(); pump(0.5)
        try guestKey(5, modifiers: [.maskCommand, .maskShift])
        pump(0.7)
        try hid(path); pump(0.6)
        try guestKey(36); pump(0.9)
        try waitFor("enabled \(confirm)") { self.titled(confirm, ["AXButton"]).flatMap { attribute($0, "AXEnabled") as Bool? } == true }
        try answer(confirm)
        try waitFor("closed panel") { self.titled(confirm, ["AXButton"]) == nil }
    }

    func hid(_ text: String) throws {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { throw Failure("No key event") }
            var rest = Array(text.utf16)[...]
            if !down { rest = rest.prefix(1) }
            while !rest.isEmpty {
                let part = Array(rest.prefix(18)); rest = rest.dropFirst(18)
                guard let c = e.copy() else { throw Failure("No key event") }
                c.keyboardSetUnicodeString(stringLength: part.count, unicodeString: part)
                c.flags = []; c.post(tap: .cghidEventTap); pump(0.05)
            }
        }
    }

    func add(_ text: String) throws {
        try front()
        try focus("Add a task"); try key(0, text: text); try key(36)
    }
    func fail(_ name: String) {
        try? captureSnapshot("failed-\(name)", full: true)
        print("Controls", visibleControls().filter { !$0.hasPrefix("AXMenu") }.suffix(70))
    }
}

func newFolder(_ folder: URL, _ name: String) throws -> URL {
    let dir = folder.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return dir
}

func checkWorkspace(_ folder: URL) throws {
    let dir = try newFolder(folder, "Workspace")
    let s = try Session(dir, fresh: true)
    defer { try? s.close() }
    do {
        try waitFor("Workspace on a new Mac") { s.item("Add a task", role: "AXTextField") != nil && s.work?.tasks.count == 12 }
        try s.resize(1320, 757); try s.front()
        try s.snapshot("workspace")
        ok("a new workspace opens in Workspace")
        try s.key(45)
        try s.key(0, text: "Review copy 20m #Work @next")
        try waitFor("N focuses the add field") { s.field("Add a task") == "Review copy 20m #Work @next" }
        try s.snapshot("workspace-capture")
        try s.key(36)
        try waitFor("captured task") { s.t("Review copy").map { $0.group == "Next" && $0.plan.minutes == 20 && $0.list == 1 } == true }
        ok("N, title with 20m #Work @next, Return")
        let before = s.work!.tasks.count
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("Buy stamps @week\nCall plumber 15m @inbox\nWrite letter @backlog", forType: .string)
        try s.focus("Add a task"); try s.key(9, flags: .maskCommand)
        try waitFor("pasted lines") { s.field("Add a task")?.contains("Write letter") == true }
        try s.key(36)
        try waitFor("three pasted tasks") { s.work!.tasks.count == before + 3 }
        guard s.t("Buy stamps")?.group == "Week", s.t("Call plumber")?.group == "Inbox", s.t("Call plumber")?.plan.minutes == 15,
              s.t("Write letter")?.group == "Backlog" else { throw Failure("Pasted tasks landed in the wrong place") }
        ok("pasting three lines adds three tasks in the right places")
        try s.add("Plain task")
        try waitFor("plain task in Later") { s.t("Plain task")?.group == "Later" }
        ok("a plain title goes to Later")
        try s.key(53); pump(0.2)
        let start = s.openTitle
        try s.key(38); try waitFor("J moves") { s.openTitle != start || s.openTitle != nil }
        try s.key(40); try s.key(40); try s.key(40); try s.key(40); try s.key(40); try s.key(40); try s.key(40); try s.key(40)
        let top = s.openTitle
        try s.key(38); try waitFor("J selects the next task") { s.openTitle != nil && s.openTitle != top }
        try s.key(40); try waitFor("K returns") { s.openTitle == top }
        ok("J and K move through the list")
        try s.press("Open Plain task")
        try waitFor("plain task page") { s.openTitle == "Plain task" }
        for (code, want): (CGKeyCode, String) in [(35, "Next"), (35, "Later"), (13, "Week"), (11, "Backlog"), (34, "Inbox"), (17, "Next")] {
            try s.key(code); try waitFor("key \(code) moves to \(want)") { s.t("Plain task")?.group == want }
        }
        ok("P, W, B, I and T move the open task")
        try s.key(7); try waitFor("X completes") { s.t("Plain task").map { $0.done && $0.plan.completed != nil } == true }
        try s.key(7); try waitFor("X reopens") { s.t("Plain task").map { !$0.done && $0.plan.completed == nil } == true }
        ok("X completes with a time and reopens")
        try s.key(14); pump(0.2)
        try s.key(0, text: "First sentence.\nAsk the printer for paper samples.")
        try waitFor("note saved") { s.t("Plain task")?.note == "First sentence.\nAsk the printer for paper samples." }
        try s.key(53); pump(0.2)
        try s.key(37); try s.key(0, text: "Sent the draft"); try s.key(36)
        try waitFor("work log") { s.t("Plain task")?.note.contains("## Work log") == true && s.t("Plain task")!.note.hasSuffix("Sent the draft") }
        try s.key(0, text: "Got a reply"); try s.key(36)
        try waitFor("second update") { s.t("Plain task")!.note.contains("Got a reply") }
        try s.snapshot("work-log")
        ok("E edits notes, L logs updates")
        try s.press("Edit update")
        try s.key(0, flags: .maskCommand); try s.key(0, text: "Got two replies"); try s.key(36)
        try waitFor("corrected update") { s.t("Plain task")!.note.contains("Got two replies") && !s.t("Plain task")!.note.contains("Got a reply") }
        ok("clicking an update corrects it")
        let text = s.note ?? ""
        let r = (text as NSString).range(of: "Ask the printer for paper samples.")
        guard r.location != NSNotFound else { throw Failure("Note text missing: \(text)") }
        try s.selectNoteText(CFRange(location: r.location, length: r.length))
        try s.key(36, flags: [.maskCommand, .maskShift])
        try waitFor("follow-up") { s.t("Ask the printer for paper samples.").map { $0.group == "Inbox" && $0.plan.source == s.t("Plain task")!.id } == true }
        try s.press("Inbox"); try s.press("Open Ask the printer for paper samples.")
        try waitFor("source link") { s.item("Open the original task") != nil }
        try s.snapshot("follow-up")
        try s.press("Open the original task")
        try waitFor("original") { s.openTitle == "Plain task" }
        ok("a follow-up goes to Inbox and links back")
        let target = s.t("Pick up film rolls")!
        guard target.group == "Later" else { throw Failure("Unexpected sample group") }
        try s.card("Open Pick up film rolls", dropOn: "Collapse Up next")
        try waitFor("dragged to Up next") { s.t("Pick up film rolls")?.group == "Next" }
        try s.key(6, flags: .maskCommand)
        try waitFor("undo drag") { s.t("Pick up film rolls")?.group == "Later" }
        try s.card("Open Pick up film rolls", dropOn: "This Week")
        try waitFor("dragged onto a sidebar page") { s.t("Pick up film rolls")?.group == "Week" }
        ok("dragging to a section and to the sidebar, with undo")
        try s.close()
        let again = try Session(dir, fresh: true); defer { try? again.close() }
        try waitFor("relaunch in Workspace") { again.item("Add a task", role: "AXTextField") != nil && again.t("Plain task")?.note.contains("Got two replies") == true }
        try again.close()
        ok("everything survives a relaunch")
    } catch { s.fail("workspace"); throw error }
}

func checkPages(_ folder: URL) throws {
    let dir = try newFolder(folder, "Pages")
    let s = try Session(dir, fresh: true)
    defer { try? s.close() }
    do {
        try waitFor("workspace") { s.item("Add a task", role: "AXTextField") != nil && s.work?.tasks.count == 12 }
        try s.resize(1320, 757); try s.front()
        try s.press("Open Send notes to the team")
        try waitFor("page") { s.openTitle == "Send notes to the team" }
        try s.pick("Set a time estimate", "45m")
        try waitFor("estimate 45") { s.t("Send notes to the team")?.plan.minutes == 45 }
        try s.pick("Set a time estimate", "No Estimate")
        try waitFor("no estimate") { s.t("Send notes to the team")!.plan.minutes == nil }
        ok("the estimate menu sets and clears a value")
        try s.pick("Move task", "Later")
        try waitFor("moved by menu") { s.t("Send notes to the team")?.group == "Later" }
        try s.pick("Change list", "Travel")
        try waitFor("list by menu") { s.t("Send notes to the team")?.list == 4 }
        ok("the move and list menus work")
        NSPasteboard.general.clearContents()
        try s.pick("Task options", "Copy Markdown")
        try waitFor("clipboard") { NSPasteboard.general.string(forType: .string)?.contains("Include the timeline and a link") == true }
        print("Clipboard:", NSPasteboard.general.string(forType: .string) ?? "")
        ok("Copy Markdown puts the note on the clipboard")
        try s.selectNoteText(CFRange(location: 0, length: 7))
        try s.pick("Format text", "Insert Link")
        try waitFor("link") { s.t("Send notes to the team")!.note.hasPrefix("[Include](") }
        print("Link:", s.t("Send notes to the team")!.note)
        ok("Insert Link wraps the selected text")
        try s.press("Focus on writing")
        try waitFor("writing view") { s.item("Show task list") != nil && s.item("Add a task", role: "AXTextField") == nil }
        try s.snapshot("writing")
        let open = s.openTitle, text = s.note
        for writing in [true, false] {
            try s.menu("File", "Folder Sync…")
            try waitFor("sheet") { s.item("Choose Folder…") != nil }
            guard open != nil, s.openTitle == open, s.note == text, (s.item("Show task list") != nil) == writing
            else { throw Failure("The open task disappeared behind a sheet") }
            try s.captureSnapshot(writing ? "sheet-writing" : "sheet-page", full: true)
            try s.press("Close"); try waitFor("closed sheet") { s.item("Choose Folder…") == nil && s.openTitle == open }
            if writing {
                try s.press("Show task list")
                try waitFor("list back") { s.item("Add a task", role: "AXTextField") != nil }
            }
        }
        ok("the open task stays visible behind a sheet")
        ok("Focus on writing hides and restores the list")
        try s.press("Collapse Later"); try waitFor("collapsed") { s.item("Open Book a climbing session") == nil }
        try s.press("Expand Later"); try waitFor("expanded") { s.item("Open Book a climbing session") != nil }
        try s.press("Complete Polish the onboarding flow")
        try waitFor("done") { s.t("Polish the onboarding flow")?.done == true }
        try s.press("Logbook")
        try waitFor("logbook") { s.item("Open Polish the onboarding flow") != nil && s.hasText("Earlier completions") }
        try s.snapshot("logbook")
        ok("Logbook shows today's completion and earlier ones")
        for page in ["Inbox", "This Week", "Backlog", "Today"] { try s.press(page); try waitFor(page) { s.item("Add a task", role: "AXTextField") != nil } }
        try s.key(3, flags: .maskCommand); try s.key(0, text: "kyoto")
        try waitFor("search") { s.item("Open Plan the Kyoto trip") != nil && s.item("Open Book a climbing session") == nil }
        try s.snapshot("workspace-search"); try s.key(53)
        try waitFor("search cleared") { s.item("Open Book a climbing session") != nil }
        ok("search works in Workspace")
        try s.key(45, flags: [.maskCommand, .maskShift])
        try waitFor("list sheet") { s.item("List name", role: "AXTextField") != nil }
        try s.replace("List name", with: "Garden"); try s.snapshot("list-sheet"); try s.key(36)
        try waitFor("new list") { s.work!.lists.contains { $0.name == "Garden" } }
        ok("a new list is saved")
        for (height, name) in [(CGFloat(757), "settings"), (600, "settings-short")] {
            try s.resize(1320, height); try s.press("Settings")
            try waitFor("settings rows") { s.item("Calendar") != nil && s.item("Updates") != nil && s.item("Import from Swift App…") != nil }
            pump(0.4); try s.captureSnapshot(name, full: true)
            try s.press("Calendar"); try waitFor("calendar settings") { s.item("Connect macOS Calendar") != nil && s.item("Back to Settings") != nil }
            try s.press("Back to Settings"); try waitFor("back in settings") { s.item("Updates") != nil }
            try s.press("Updates"); try waitFor("updates") { s.item("Calendar") == nil && s.item("Close") != nil }
            try s.press("Close"); pump(0.4)
        }
        try s.resize(1320, 757)
        ok("Settings lists Calendar, Updates and the Swift import, also in a short window")
        try s.press("Settings")
        for look in ["Light", "Dark"] {
            try s.press(look)
            try waitFor("\(look) saved") {
                (try? String(contentsOf: dir.appendingPathComponent("preferences.json"), encoding: .utf8))?.contains(#""\#(look)""#) == true
            }
            pump(0.4); try s.captureSnapshot("settings-\(look.lowercased())", full: true)
            for page in ["Calendar", "Menu Bar & Quick Add", "Folder Sync", "Updates"] {
                try s.press(page); try waitFor(page) { s.item("Back to Settings") != nil }
                pump(0.3); try s.captureSnapshot("settings-\(look.lowercased())-\(page.prefix(4).lowercased())", full: true)
                try s.press("Back to Settings"); try waitFor("back from \(page)") { s.item("Import Backup…") != nil }
            }
        }
        ok("the appearance previews switch the app and every page returns to Settings")
        try s.press("Close"); pump(0.4)
        try s.press("Today"); try s.press("Open Send notes to the team"); try s.snapshot("workspace-dark")
        try s.resize(900, 600); try s.snapshot("workspace-narrow")
        try s.resize(1320, 757)
        for (code, label): (CGKeyCode, String) in [(18, "board"), (19, "list"), (20, "planner"), (21, "workspace")] {
            try s.key(code, flags: .maskCommand); pump(0.3)
            let there = switch label { case "board": s.item("Focus Today") != nil; case "planner": s.item("Calendar settings") != nil
                case "workspace": s.item("Add a task", role: "AXTextField") != nil; default: s.item("Edit Plan the Kyoto trip") != nil }
            guard there else { throw Failure("⌘ key for \(label) did not switch the view") }
        }
        ok("⌘1 to ⌘4 switch between all four views")
    } catch { s.fail("pages"); throw error }
}

func syncFile(_ f: URL) -> String { (try? String(contentsOf: f.appendingPathComponent("today-md-sync.json"), encoding: .utf8)) ?? "" }

func checkSync(_ folder: URL) throws {
    let shared = try newFolder(folder, "Shared"), da = try newFolder(folder, "Mac A"), db = try newFolder(folder, "Mac B")
    let path = shared.resolvingSymlinksInPath().path
    let a = try Session(da, fresh: true); defer { try? a.close() }
    var b: Session?
    defer { try? b?.close() }
    func titles(_ s: Session) -> Set<String> { Set(s.work?.tasks.map(\.title) ?? []) }
    func connect(_ s: Session) throws {
        try s.menu("File", "Folder Sync…")
        try s.press("Choose Folder…")
        try s.panel(path, confirm: "Use Folder")
        try waitFor("connected") { s.item("Sync Now") != nil }
        try s.snapshot(s === a ? "sync-a" : "sync-b")
        try s.press("Close"); pump(0.4)
    }
    do {
        try waitFor("A") { a.item("Add a task", role: "AXTextField") != nil && a.work?.tasks.count == 12 }
        try a.resize(1100, 700)
        try a.add("Paint the fence")
        try waitFor("own task") { a.t("Paint the fence") != nil }
        try connect(a)
        try waitFor("uploaded") { syncFile(shared).contains("Paint the fence") }
        let archive = shared.appendingPathComponent("Markdown Archive")
        try waitFor("shared notes") { ((try? FileManager.default.subpathsOfDirectory(atPath: archive.path))?.filter { $0.hasSuffix(".md") }.count ?? 0) == 13 }
        ok("Mac A uploads its tasks through the folder dialog")
        let bs = try Session(db, fresh: true); b = bs
        try waitFor("B") { bs.item("Add a task", role: "AXTextField") != nil && bs.work?.tasks.count == 12 }
        try bs.resize(1100, 700)
        try connect(bs)
        try waitFor("adopted") { titles(bs) == titles(a) && bs.work!.tasks.count == 13 }
        ok("Mac B with only samples adopts the folder")
        try bs.add("Order seeds 30m @week")
        try waitFor("B to A") { a.t("Order seeds").map { $0.group == "Week" && $0.plan.minutes == 30 } == true }
        ok("a task from B reaches A with place and estimate")
        try a.front(); try a.press("Open Paint the fence"); try a.focus("Markdown notes", "AXTextArea"); try a.key(0, text: "Two coats of white.")
        try waitFor("A to B") { bs.t("Paint the fence")?.note == "Two coats of white." }
        ok("a note from A reaches B")
        // Both change before either has uploaded.
        try a.add("Only on A"); try bs.add("Only on B")
        try waitFor("both local") { a.t("Only on A") != nil && bs.t("Only on B") != nil }
        try waitFor("conflict on one Mac") { a.item("Review Folder Sync") != nil || bs.item("Review Folder Sync") != nil }
        var loser = a.item("Review Folder Sync") != nil ? a : bs, other = loser === a ? bs : a
        try loser.front(); try loser.press("Review Folder Sync")
        try waitFor("choices") { loser.item("Use Folder Version") != nil }
        try loser.snapshot("sync-conflict")
        try loser.press("Use Folder Version")
        try waitFor("same boards") { titles(loser) == titles(other) }
        let backups = shared.appendingPathComponent("Conflict Backups")
        let saved = (try? FileManager.default.contentsOfDirectory(atPath: backups.path)) ?? []
        guard !saved.isEmpty else { throw Failure("No conflict backup") }
        try loser.press("Close"); pump(0.4)
        ok("Use Folder Version matches both Macs and saves a backup: \(saved)")
        try a.add("Second on A"); try bs.add("Second on B")
        try waitFor("second conflict") { a.item("Review Folder Sync") != nil || bs.item("Review Folder Sync") != nil }
        loser = a.item("Review Folder Sync") != nil ? a : bs; other = loser === a ? bs : a
        let mine = titles(loser)
        try loser.front(); try loser.press("Review Folder Sync")
        try waitFor("choices") { loser.item("Keep This Mac’s Version") != nil }
        try loser.press("Keep This Mac’s Version")
        try waitFor("other Mac follows") { titles(other) == mine && titles(loser) == mine }
        try loser.press("Close"); pump(0.4)
        ok("Keep This Mac's Version wins on both Macs")
        let files = try FileManager.default.subpathsOfDirectory(atPath: archive.path)
        guard let name = files.first(where: { $0.contains("fence") || ((try? String(contentsOf: archive.appendingPathComponent($0), encoding: .utf8))?.contains("Paint the fence") ?? false) }) else { throw Failure("No fence note in \(files)") }
        let f = archive.appendingPathComponent(name)
        try Data(try String(contentsOf: f, encoding: .utf8).replacingOccurrences(of: "Two coats of white.", with: "Three coats of green.").utf8).write(to: f, options: .atomic)
        try waitFor("shared Markdown edit on both") { a.t("Paint the fence")?.note == "Three coats of green." && bs.t("Paint the fence")?.note == "Three coats of green." }
        ok("an edit to a shared Markdown file reaches both Macs")
        try bs.add("Added right before quitting"); try bs.close(); b = nil
        guard syncFile(shared).contains("Added right before quitting") else { throw Failure("Quit did not upload the last task") }
        try waitFor("A has the last task") { a.t("Added right before quitting") != nil }
        ok("quitting right after an edit still uploads it")
        let keep = syncFile(shared), count = a.work!.tasks.count
        try a.menu("File", "Folder Sync…"); try a.press("Stop Syncing…"); try a.answer("Stop Syncing")
        try waitFor("off") { a.item("Choose Folder…") != nil }
        guard syncFile(shared) == keep, a.work!.tasks.count == count else { throw Failure("Stopping changed data") }
        try a.press("Close"); ok("Stop Syncing leaves tasks and files alone")
    } catch { a.fail("sync-a"); b?.fail("sync-b"); throw error }
}

func makeSwiftDatabase(_ swift: URL) throws -> URL {
        try FileManager.default.createDirectory(at: swift, withIntermediateDirectories: false)
        let db = swift.appendingPathComponent("today-md.sqlite")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        p.arguments = [db.path, """
        CREATE TABLE task_lists (id TEXT PRIMARY KEY, name TEXT, icon TEXT, color_name TEXT, sort_order INTEGER);
        CREATE TABLE tasks (id TEXT PRIMARY KEY, list_id TEXT, title TEXT, is_done INTEGER, block_raw TEXT, sort_order INTEGER, creation_date REAL, scheduling_state_raw TEXT);
        CREATE TABLE task_notes (task_id TEXT PRIMARY KEY, content TEXT, last_modified REAL);
        CREATE TABLE subtasks (id TEXT PRIMARY KEY, task_id TEXT, title TEXT, is_completed INTEGER, sort_order INTEGER);
        INSERT INTO task_lists VALUES ('AAAAAAAA-0000-4000-8000-00000000000A','Küche','fork.knife','green',0);
        INSERT INTO tasks VALUES ('AAAAAAAA-0000-4000-8000-000000000001','AAAAAAAA-0000-4000-8000-00000000000A','Messer schärfen',0,'today',0,1700000000,'unscheduled'),
         ('AAAAAAAA-0000-4000-8000-000000000002',NULL,'Alte Quittungen',1,'backlog',0,1700000100,'unscheduled');
        INSERT INTO task_notes VALUES ('AAAAAAAA-0000-4000-8000-000000000001','Beim Laden fragen',1700000000);
        INSERT INTO subtasks VALUES ('AAAAAAAA-0000-4000-8000-000000000003','AAAAAAAA-0000-4000-8000-000000000001','Stein kaufen',0,0);
        """]
        try p.run(); p.waitUntilExit()
        return db
}

func checkImport(_ folder: URL) throws {
    let dir = try newFolder(folder, "Import"), out = try newFolder(folder, "Exports")
    let home = try newFolder(folder, "Home")
    try FileManager.default.createDirectory(at: home.appendingPathComponent("Library/Application Support"), withIntermediateDirectories: true)
    let swift = home.appendingPathComponent("Library/Application Support/today-md")
    let s = try Session(dir, fresh: true, home: home); defer { try? s.close() }
    do {
        try waitFor("workspace") { s.item("Add a task", role: "AXTextField") != nil && s.work?.tasks.count == 12 }
        try s.resize(1200, 720)
        try s.menu("File", "Import from Swift App…")
        try waitFor("missing database") { s.dialogText("export a backup in the Swift app") }
        try s.answer("Cancel"); ok("a missing Swift database is explained")
        let db = try makeSwiftDatabase(swift)
        let bytes = try Data(contentsOf: db)
        try s.menu("File", "Import from Swift App…")
        try waitFor("import choice") { s.dialogText("Merge adds 2 tasks and 1 list") }
        try s.captureSnapshot("import-swift", full: true)
        try s.answer("Merge")
        try waitFor("merged") { s.work!.tasks.count == 14 && s.t("Messer schärfen")?.note == "Beim Laden fragen\n- [ ] Stein kaufen" && s.t("Alte Quittungen")?.done == true }
        guard try Data(contentsOf: db) == bytes else { throw Failure("The Swift database changed") }
        ok("Swift import merges tasks, list, note and steps, database unchanged")
        try s.press("Settings"); try s.press("Import from Swift App…"); try waitFor("second import") { s.dialogText("skips 2 tasks") }
        try s.answer("Merge"); pump(0.5)
        guard s.work!.tasks.count == 14 else { throw Failure("Second merge duplicated tasks") }
        ok("a second import adds nothing")
        try s.menu("File", "Export Backup…"); try s.panel(out.path, confirm: "Export Here")
        func json() -> URL? { (try? FileManager.default.subpathsOfDirectory(atPath: out.path))?.first { $0.hasSuffix(".json") }.map { out.appendingPathComponent($0) } }
        try waitFor("backup") { json() != nil }
        let md = try FileManager.default.subpathsOfDirectory(atPath: out.path).filter { $0.hasSuffix(".md") }.count
        guard md == 14 else { throw Failure("Backup has \(md) notes instead of 14") }
        ok("Export Backup writes JSON and 14 notes")
        try s.front(); try s.press("Settings"); try s.press("Remove Sample Tasks…"); try s.answer("Remove")
        try waitFor("samples removed") { s.work!.tasks.count == 2 }
        if s.item("Close") != nil { try s.press("Close") }; pump(0.4)
        ok("Remove Sample Tasks keeps the imported ones")
        try s.menu("File", "Import Backup…"); try s.panel(json()!.path, confirm: "Open")
        try waitFor("backup choice") { s.dialogText("Merge adds 12 tasks") }
        try s.answer("Replace")
        try waitFor("restored") { s.work!.tasks.count == 14 }
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("before-restore.json").path) else { throw Failure("No before-restore.json") }
        try s.front(); try s.key(53); try s.key(6, flags: .maskCommand)
        try waitFor("undo restore") { s.work!.tasks.count == 2 }
        ok("Import Backup restores all tasks and can be undone")
        try s.menu("File", "Export Markdown…"); try s.panel(out.path, confirm: "Save")
        try waitFor("exported board") { (try? String(contentsOf: out.appendingPathComponent("Today.md"), encoding: .utf8))?.contains("Messer schärfen") == true }
        ok("Export Markdown writes the board")
        let note = out.appendingPathComponent("Idea.md"); try Data("# Balkon bepflanzen\n\nMit Kräutern.".utf8).write(to: note)
        try s.menu("File", "New Task from Markdown…"); try s.panel(note.path, confirm: "Open")
        try waitFor("draft from file") { s.field("Task title") == "Balkon bepflanzen" }
        try s.snapshot("markdown-draft")
        let behind = s.t("Messer schärfen")?.note
        try s.type("Balkon planen")
        try waitFor("typed title") { s.field("Task title") == "Balkon planen" }
        let word = ((s.note ?? "") as NSString).range(of: "Kräutern")
        try s.selectNoteText(CFRange(location: word.location, length: word.length)); try s.key(11, flags: .maskCommand)
        try waitFor("bold in the draft") { s.note?.contains("Mit **Kräutern**.") == true }
        try s.press("Add Task")
        try waitFor("task from file") { s.t("Balkon planen")?.note.contains("Mit **Kräutern**.") == true }
        guard behind != nil, s.t("Messer schärfen")?.note == behind, s.work!.tasks.count == 3 else { throw Failure("The draft changed the task behind it") }
        ok("New Task from Markdown opens a draft, edits it and saves it")
        try s.menu("File", "Updates…"); pump(0.5); try s.snapshot("updates"); try s.press("Close")
    } catch { s.fail("import"); throw error }
}

func checkSwiftBlocks(_ folder: URL) throws {
    let fixture = try Fixture()
    let dir = try newFolder(folder, "Swift blocks"), home = try newFolder(folder, "Home")
    let support = home.appendingPathComponent("Library/Application Support")
    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    _ = try makeSwiftDatabase(support.appendingPathComponent("today-md"))
    var s = try Session(dir, fresh: true, home: home)
    defer { try? s.close() }
    defer { if FileManager.default.fileExists(atPath: fixture.file.path) { do { try fixture.perform("cleanup") } catch { print("Cleanup issue", error) } } }
    let title = "Messer schärfen"
    do {
        try waitFor("workspace") { s.item("Add a task", role: "AXTextField") != nil }
        try s.menu("File", "Import from Swift App…"); try s.answer("Merge")
        try waitFor("imported") { s.t(title) != nil }
        try s.close(); s = try Session(dir, fresh: true)
        try waitFor("reopened") { s.item("Calendar planner") != nil && s.t(title) != nil }
        try s.resize(1320, 757)
        let seed = try fixture.perform("seed"); try fixture.perform("swift")
        try s.front(); try s.press("Calendar planner"); try s.press("Calendar settings"); try s.press("Connect macOS Calendar")
        let toggle = "Toggle calendar \(seed["title"] as! String)", end = Date().addingTimeInterval(18)
        while s.item(toggle) == nil && Date() < end { _ = guestCalendarPrompt(for: "Today MD"); pump(0.3) }
        try s.press("Link Swift App Blocks…")
        try waitFor("result") { s.dialogText("Moving a block in Today MD") || s.dialogText("Only upcoming events") }
        try s.captureSnapshot("swift-blocks", full: true)
        guard s.dialogText("Moving a block in Today MD") else { throw Failure("The Swift event was not linked") }
        try s.answer("OK")
        try waitFor("block on the task") { s.block(title).map { $0.start == (localDay()+1)*1440+900 && $0.minutes == 45 } == true }
        let read = try fixture.perform("read-swift")
        guard read["blocks"] as? Int == 1, (read["items"] as! [[String: Any]]).filter({ $0["title"] as? String == title }).count == 1
        else { throw Failure("Expected one linked event, got \(read)") }
        ok("an event from the Swift app links to the imported task without a duplicate")
    } catch { s.fail("swift-blocks"); throw error }
}

func check() throws {
    guard CommandLine.arguments.dropFirst().first == "--isolated-desktop" else {
        throw Failure("Run on a separate macOS desktop with --isolated-desktop [path-to-app]")
    }
    guard AXIsProcessTrusted() else { throw Failure("This optional UI test needs Accessibility access") }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    if CommandLine.arguments.contains("--events-only") { try checkEventKit(dir); return }
    for (flag, part) in [("--workspace-only", checkWorkspace), ("--pages-only", checkPages), ("--sync-only", checkSync), ("--import-only", checkImport), ("--swiftcal-only", checkSwiftBlocks)] {
        if CommandLine.arguments.contains(flag) { try part(dir); print("Part passed", flag); return }
    }
    if CommandLine.arguments.contains("--planner-only") { try checkPlanner(dir); return }
    if CommandLine.arguments.contains("--capture-only") { try checkCapture(dir); return }
    if CommandLine.arguments.contains("--board-only") { try checkBoardEntry(dir); return }
    if !CommandLine.arguments.contains("--main-only") {
        try checkArchive(dir)
        if CommandLine.arguments.contains("--archive-only") { return }
        try checkBoardEntry(dir)
        try checkCapture(dir)
        try checkPlanner(dir)
        if ProcessInfo.processInfo.environment["TODAY_MD_FIXTURE_APP"] != nil { try checkEventKit(dir) }
    }
    do {
        let first = try Session(dir)
        defer { try? first.close() }
        try waitFor("seed board") { first.tasks.count == 12 && first.item("Add to This Week") != nil }
        do {
            try checkWorkflow(first)
            try checkMarkdown(first)
            try checkDetails(first)
        } catch {
            try? first.snapshot("failed-step")
            throw error
        }
        try first.press("Add to This Week")
        try first.press("Open full editor")
        try waitFor("title field") { first.item("Task title", role: "AXTextField") != nil }
        try first.type("Studio visit")
        try first.key(48)
        try first.type("- [ ] Call Zoë")
        try first.press("Star task")
        try first.press("Add Task")
        try waitFor("persisted draft") {
            guard let task = first.tasks.first else { return false }
            return task.title == "Studio visit" && task.starred && task.lane == "Week" && task.note == "- [ ] Call Zoë"
        }
        try first.press("Check Call Zoë")
        try waitFor("Markdown") { first.tasks.first?.note == "- [x] Call Zoë" }
        try first.press("Complete Studio visit")
        try waitFor("completion") { first.tasks.first?.done == true }
        try first.key(6, flags: .maskCommand)
        try waitFor("undo") { first.tasks.first?.done == false }
        try first.key(6, flags: [.maskCommand, .maskShift])
        try waitFor("redo") { first.tasks.first?.done == true }
        try first.press("Completed")
        try first.press("Reopen Studio visit")
        try waitFor("reopen") { first.tasks.first?.done == false }
        try first.press("All Tasks")
        try first.key(3, flags: .maskCommand)
        try first.type("Zoë")
        try waitFor("keyboard input after sheet dismissal") { first.searchText == "Zoë" }
        try waitFor("matching note") {
            first.item("Edit Studio visit") != nil && first.item("Edit Plan the Kyoto trip") == nil
        }
        try first.key(53)
        try waitFor("search cleared") { first.item("Edit Plan the Kyoto trip") != nil }
        try first.press("List view")
        try first.press("Settings")
        try first.press("Dark")
        try first.press("Close")
        try first.press("Edit Plan the Kyoto trip")
        try first.snapshot("task-list-dark")
        try first.focus("Markdown notes", "AXTextArea")
        try first.key(0, flags: .maskCommand)
        try first.key(0, text: "Save before quitting")
        try first.close()
    }
    let second = try Session(dir)
    defer { try? second.close() }
    try waitFor("saved task after restart") { second.item("Edit Studio visit") != nil && second.item("Task actions") != nil }
    try waitFor("quit saves pending changes") { second.tasks.contains { $0.note.hasPrefix("Save before quitting") } }
    try second.press("Edit Studio visit")
    try waitFor("checklist and saved width after restart") { second.item("Call Zoë") != nil && second.panelWidth == 420 }
    try second.press("Close")
    try second.close()
    print("Native UI passed, including relaunch and Markdown persistence.")
}

setbuf(stdout, nil)
do { try check() }
catch { fputs("UI test failed: \(error)\n", stderr); exit(1) }
