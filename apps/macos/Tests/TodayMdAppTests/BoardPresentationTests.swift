import XCTest
@testable import TodayMdApp

final class BoardPresentationTests: XCTestCase {
    func testInspectorLeavesRoomForAllThreeLanes() {
        for windowWidth: CGFloat in [1280, 1440, 1500, 1920] {
            let available = windowWidth - 240 - 1 // Sidebar and divider
            for week in [false, true] {
                let inspector = BoardLayout.inspector(availableWidth: available, showsWeek: week)
                guard case .inline(let width) = inspector else {
                    return XCTFail("Expected an inline inspector at \(windowWidth) points")
                }
                let lanes = available - width - 2 * BoardLayout.inset - 2 * BoardLayout.laneSpacing
                XCTAssertGreaterThanOrEqual(lanes / 3, BoardLayout.minimumLaneWidth)
                XCTAssertGreaterThanOrEqual(width, 360)
            }
        }
    }

    func testNarrowBoardOverlaysDetailsButKeepsCalendarAvailableForDrops() {
        let detail = BoardLayout.inspector(availableWidth: 900, showsWeek: false)
        XCTAssertEqual(detail.reservedWidth, 0)
        XCTAssertLessThan(detail.width, 900)

        let week = BoardLayout.inspector(availableWidth: 900, showsWeek: true)
        XCTAssertEqual(week.reservedWidth, week.width)
        XCTAssertGreaterThan(900 - week.width, BoardLayout.minimumLaneWidth)
    }

    func testEventDetailsStayInsideTheScrolledCalendar() {
        let viewport = CGRect(x: 230, y: 390, width: 320, height: 280)
        let edgeEvent = CGRect(x: 470, y: 595, width: 68, height: 60)
        let frame = WeekCalendarEventLayout.detailFrame(for: edgeEvent, in: viewport)
        XCTAssertTrue(viewport.contains(frame))
        XCTAssertTrue(viewport.contains(WeekCalendarEventLayout.detailFrame(for: nil, in: viewport)))
    }

    func testCalendarExpandsOnlyForConcurrentEvents() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let first = DateInterval(start: start, duration: 3600)
        let next = DateInterval(start: first.end, duration: 3600)
        let overlap = DateInterval(start: start.addingTimeInterval(1800), duration: 3600)
        let regular = WeekCalendarPanelStyle.minimumDayColumnWidth
        let twoCards = 2 * WeekCalendarEventLayout.minimumEventWidth + WeekCalendarEventLayout.columnGap
            + 2 * WeekCalendarPanelStyle.eventHorizontalInset
        XCTAssertEqual(WeekCalendarEventLayout.minimumColumnWidth(for: [next, first]), regular)
        XCTAssertEqual(WeekCalendarEventLayout.minimumColumnWidth(for: [next, overlap, first]), twoCards)
    }

    func testNoteSummarySkipsChecklistsAndDisplaysPlainText() {
        let note = TaskNote(content: "\n- [x] Ordered\n- [ ] Pack\n\n**Ship** on Friday.\nMore text")
        XCTAssertEqual(note.summary, "Ship on Friday.")
        note.content = "- [X] Ordered\n- [ ] Pack"
        XCTAssertNil(note.summary)
        note.content = "   \n---\n\n"
        XCTAssertNil(note.summary)
    }

    func testNotePreviewDoesNotShowFencedCode() {
        let note = TaskNote(content: "```swift\nlet count = 2\n```")
        XCTAssertNil(note.summary)
    }
}
