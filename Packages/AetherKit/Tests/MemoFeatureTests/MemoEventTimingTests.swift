import XCTest
@testable import MemoFeature

final class MemoEventTimingTests: XCTestCase {
    private func date(_ y: Int, _ m: Int, _ d: Int, zone: String) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar.date(from: DateComponents(year: y, month: m, day: d))!
    }

    func testAllDayRetainsCivilDateAcrossTimezonesAndDST() {
        let schedule = MemoSchedule(start: date(2027, 3, 14, zone: "Asia/Shanghai"),
                                    end: date(2027, 3, 15, zone: "Asia/Shanghai"),
                                    isAllDay: true, explanation: "", timeZone: "Asia/Shanghai")
        let dates = MemoEventTiming.dates(for: schedule, destination: TimeZone(identifier: "America/Los_Angeles")!)
        XCTAssertEqual(dates.start, date(2027, 3, 14, zone: "America/Los_Angeles"))
        XCTAssertEqual(dates.end, date(2027, 3, 15, zone: "America/Los_Angeles").addingTimeInterval(-1))
        XCTAssertEqual(dates.end.timeIntervalSince(dates.start), 23 * 3600 - 1)
        let timed = MemoSchedule(start: schedule.start, end: schedule.end, isAllDay: false, explanation: "")
        XCTAssertEqual(MemoEventTiming.dates(for: timed).start, schedule.start)
        XCTAssertEqual(MemoEventTiming.dates(for: timed).end, schedule.end)
    }

    func testLegacyRepairPreservesRenamedMovedRecurringAndAlreadyAllDayEvents() {
        let start = date(2026, 10, 23, zone: "Asia/Shanghai")
        let end = date(2026, 10, 24, zone: "Asia/Shanghai")
        let schedule = MemoSchedule(start: start, end: end, isAllDay: true, explanation: "", timeZone: "Asia/Shanghai")
        func eligible(start actualStart: Date = start, end actualEnd: Date = end.addingTimeInterval(-60),
                      allDay: Bool = false, sameTitle: Bool = true, recurring: Bool = false) -> Bool {
            MemoEventTiming.isLegacyAllDay(schedule: schedule, actualStart: actualStart, actualEnd: actualEnd,
                                           isAllDay: allDay, sameTitle: sameTitle, hasRecurrence: recurring)
        }
        XCTAssertTrue(eligible())
        XCTAssertTrue(eligible(end: end))
        XCTAssertFalse(eligible(start: start.addingTimeInterval(3600)))
        XCTAssertFalse(eligible(end: end.addingTimeInterval(-3600)))
        XCTAssertFalse(eligible(end: end.addingTimeInterval(3600)))
        XCTAssertFalse(eligible(allDay: true))
        XCTAssertFalse(eligible(end: end.addingTimeInterval(-1), allDay: true))
        XCTAssertTrue(eligible(end: end, allDay: true))
        XCTAssertTrue(eligible(end: end.addingTimeInterval(86400 - 1), allDay: true))
        XCTAssertFalse(eligible(sameTitle: false))
        XCTAssertFalse(eligible(recurring: true))
    }
}
