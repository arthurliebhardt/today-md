// Separate test-only executable. It only creates and removes its own
// uniquely named local calendar inside the isolated Tart guest.
import AppKit
import EventKit

struct FixtureFailure: Error, CustomStringConvertible {
    let description: String
    init(_ value: String) { description = value }
}

let args = CommandLine.arguments
let fm = FileManager.default
guard args.count == 5, args[1] == "--tart-only",
      fm.fileExists(atPath: "/Volumes/My Shared Files/inbox"),
      fm.fileExists(atPath: "/Volumes/My Shared Files/results"),
      UUID(uuidString: args[3]) != nil,
      args[4].hasPrefix("/Volumes/My Shared Files/results/calendar-"),
      Bundle.main.bundleIdentifier == "com.today-md.guest-calendar-fixture"
else { exit(77) }

let action = args[2]
let name = "Planner Lab " + args[3].prefix(8)
let out = URL(fileURLWithPath: args[4], isDirectory: true)
let token = out.appendingPathComponent("fixture-\(args[3]).txt")
let result = out.appendingPathComponent("fixture-\(args[2]).json")

@MainActor func report(_ obj: [String:Any]) {
    do {
        try JSONSerialization.data(withJSONObject: obj).write(to: result, options: .atomic)
    } catch { exit(79) }
}

@MainActor func perform(_ store: EKEventStore) throws {
    guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
        throw FixtureFailure("Full access unavailable in the test guest")
    }
    let cal = Calendar.current
    let today = cal.startOfDay(for: Date())
    let shift = (cal.component(.weekday, from: today)+5)%7
    let monday = cal.date(byAdding: .day, value: -shift, to: today)!
    let end = cal.date(byAdding: .day, value: 21, to: monday)!
    let start = cal.date(byAdding: .day, value: -7, to: monday)!
    let fixture: EKCalendar
    if action == "seed" {
        guard !fm.fileExists(atPath:token.path),
              let local = store.sources.first(where:{ $0.sourceType == .local }) else {
            throw FixtureFailure("Missing the guest's On My Mac source")
        }
        let fresh = EKCalendar(for:.event,eventStore:store)
        fresh.source = local
        fresh.title = String(name)
        fresh.cgColor = NSColor.systemPurple.cgColor
        try store.saveCalendar(fresh,commit:true)
        do {
            try fresh.calendarIdentifier.write(to: token, atomically: true, encoding: .utf8)
        } catch {
            try? store.removeCalendar(fresh,commit:true)
            throw error
        }
        fixture = fresh
        for (day,hour,minute,length,title) in [(2,9,0,90,"Design review"),(2,9,30,60,"Studio sync"),(1,0,0,1440,"Team offsite")] {
            let event = EKEvent(eventStore:store)
            event.calendar = fresh
            event.title = title
            let d = cal.date(byAdding:.day,value:day,to:monday)!
            event.startDate = cal.date(bySettingHour:hour,minute:minute,second:0,of:d)!
            event.endDate = cal.date(byAdding:.minute,value:length,to:event.startDate)!
            event.isAllDay = length == 1440
            event.location = "Studio 2"
            try store.save(event,span:.thisEvent,commit:true)
        }
    } else {
        let id = try String(contentsOf:token,encoding:.utf8)
        guard let candidate = store.calendar(withIdentifier:id), candidate.title==name,
              candidate.source.sourceType == .local && candidate.calendarIdentifier == id else {
            throw FixtureFailure("Refusing to touch an unrelated calendar")
        }
        fixture = candidate
    }
    if action == "cleanup" {
        let id = fixture.calendarIdentifier
        try store.removeCalendar(fixture,commit:true)
        store.reset()
        guard store.calendar(withIdentifier:id)==nil else { throw FixtureFailure("Fixture still present") }
        report(["ok":true,"removed":true,"title":name])
        return
    }
    if action == "swift" {
        // The same notes that the Swift app writes into its events.
        let event = EKEvent(eventStore:store)
        event.calendar = fixture
        event.title = "Messer schärfen"
        event.notes = "Created from today-md\nTask ID: AAAAAAAA-0000-4000-8000-000000000001"
        let d = cal.date(byAdding:.day,value:1,to:today)!
        event.startDate = cal.date(bySettingHour:15,minute:0,second:0,of:d)!
        event.endDate = cal.date(byAdding:.minute,value:45,to:event.startDate)!
        try store.save(event,span:.thisEvent,commit:true)
    }
    let predicate = store.predicateForEvents(withStart:start,end:end,calendars:[fixture])
    let events = store.events(matching:predicate)
    let blocks = events.filter{$0.url?.absoluteString.hasPrefix("today-md-blood://block/")==true}
    if action == "move" {
        guard blocks.count==1,let item=blocks.first,item.title=="Send notes to the team" else {
            throw FixtureFailure("No unique test block to move")
        }
        let date = cal.date(byAdding:.day,value:1,to:today)!
        item.startDate = cal.date(bySettingHour:14,minute:30,second:0,of:date)!
        item.endDate = cal.date(byAdding:.minute,value:45,to:item.startDate)!
        try store.save(item,span:.thisEvent,commit:true)
    }
    let items = events.map { item -> [String:Any] in
        let date = item.startDate!
        return ["title":item.title ?? "", "day":cal.dateComponents([.day],from:today,to:cal.startOfDay(for: date)).day!,
                "minute":cal.component(.hour,from:date)*60+cal.component(.minute,from:date),
                "duration":Int(item.endDate.timeIntervalSince(date)/60), "managed":blocks.contains(item)]
    }
    report(["ok":true, "title":name, "items":items, "blocks":blocks.count])
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
application.finishLaunching()
try String(ProcessInfo.processInfo.processIdentifier).write(
    to: out.appendingPathComponent("helper-\(action).pid"), atomically: true, encoding: .utf8)
// Let Launch Services report the bundle identity before this very short
// process returns and its NSRunningApplication loses its URL.
RunLoop.current.run(until: Date().addingTimeInterval(0.55))
let store = EKEventStore()
@MainActor func runFixture() {
    do { try perform(store) }
    catch { report(["ok":false,"error":String(describing:error)]) }
}
if EKEventStore.authorizationStatus(for:.event) == .notDetermined {
    let finished = DispatchSemaphore(value: 0)
    store.requestFullAccessToEvents { _, _ in finished.signal() }
    let deadline = Date().addingTimeInterval(38)
    while finished.wait(timeout: .now()) != .success && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.06))
    }
}
runFixture()
