import Foundation
import XCTest
@testable import MemoFeature

final class MemoDateParserTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return value
    }
    private var parser: MemoDateParser { MemoDateParser(calendar: calendar) }
    private var now: Date { date(2026, 10, 20, 10) }
    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }
    private func check(_ text: String, _ start: Date, _ end: Date, allDay: Bool = false,
                       file: StaticString = #filePath, line: UInt = #line) {
        guard case .scheduled(let value) = parser.parse(text, relativeTo: now) else {
            return XCTFail("Expected a schedule for synthetic case: \(text)", file: file, line: line)
        }
        XCTAssertEqual(value.start, start, text, file: file, line: line)
        XCTAssertEqual(value.end, end, text, file: file, line: line)
        XCTAssertEqual(value.isAllDay, allDay, text, file: file, line: line)
    }

    func testCommonFormatsAndAdjacentChineseText() {
        for value in ["10月24日周六 14-16点 合成事项", "10月24日(周六)14:00-16:00合成事项",
                      "2026-10-24 14:00～16:00 合成事项", "2026/10/24 14时至16时 合成事项",
                      "１０月２４日１４：００—１６：００合成事项", "十月二十四日下午两点到四点 合成事项"] {
            check(value, date(2026, 10, 24, 14), date(2026, 10, 24, 16))
        }
        check("10月22日(周四)14:00-16:25 合成事项", date(2026, 10, 22, 14), date(2026, 10, 22, 16, 25))
        check("20号19点 合成事项", date(2026, 10, 20, 19), date(2026, 10, 20, 20))
        check("11月3日13点 合成事项", date(2026, 11, 3, 13), date(2026, 11, 3, 14))
        check("合成事项 10.23截止", date(2026, 10, 23), date(2026, 10, 24), allDay: true)
    }

    func testClockOnlyUsesNextOccurrenceAndExplicitDatesKeepTheirDay() {
        check("10:19 合成事项", date(2026, 10, 20, 10, 19), date(2026, 10, 20, 11, 19))
        check("9:30 合成事项", date(2026, 10, 21, 9, 30), date(2026, 10, 21, 10, 30))
        check("下午三点半 合成事项", date(2026, 10, 20, 15, 30), date(2026, 10, 20, 16, 30))
        check("明天上午九点一刻 合成事项", date(2026, 10, 21, 9, 15), date(2026, 10, 21, 10, 15))
        check("后天晚上十一点到凌晨一点 合成事项", date(2026, 10, 22, 23), date(2026, 10, 23, 1))
        check("明天23:00-次日01:00 合成事项", date(2026, 10, 21, 23), date(2026, 10, 22, 1))
    }

    func testAllDayYearMonthWeekAndLeapDay() {
        check("9月30日 合成事项", date(2027, 9, 30), date(2027, 10, 1), allDay: true)
        check("2月29日 合成事项", date(2028, 2, 29), date(2028, 3, 1), allDay: true)
        check("19号 合成事项", date(2026, 11, 19), date(2026, 11, 20), allDay: true)
        check("周一 合成事项", date(2026, 10, 26), date(2026, 10, 27), allDay: true)
        check("下周一9点 合成事项", date(2026, 10, 26, 9), date(2026, 10, 26, 10))
        check("二〇二八年二月二十九日 合成事项", date(2028, 2, 29), date(2028, 3, 1), allDay: true)
        check("明年9月30日 合成事项", date(2027, 9, 30), date(2027, 10, 1), allDay: true)
        check("下个月20号 合成事项", date(2026, 11, 20), date(2026, 11, 21), allDay: true)
        check("今晚11点到1点 合成事项", date(2026, 10, 20, 23), date(2026, 10, 21, 1))
        check("明早九点半 合成事项", date(2026, 10, 21, 9, 30), date(2026, 10, 21, 10, 30))
        check("明天周三9点 合成事项", date(2026, 10, 21, 9), date(2026, 10, 21, 10))
        check("明日 合成事项", date(2026, 10, 21), date(2026, 10, 22), allDay: true)
        let result = parser.parse("1月2日", relativeTo: date(2026, 12, 31)).schedule
        XCTAssertEqual(result?.start, date(2027, 1, 2))
        XCTAssertEqual(parser.parse("31号", relativeTo: date(2026, 4, 30)).schedule?.start, date(2026, 5, 31))
    }

    func testAmbiguousInvalidAndUnsupportedExpressionsRequireReview() {
        for value in ["2月30日 合成事项", "2027-2-29 合成事项", "13月1日 合成事项", "10月24日周日 合成事项",
                      "明天9:75 合成事项", "明天25:00 合成事项", "明天14:00和16:00 合成事项",
                      "10月24日和10月25日 合成事项", "明天或后天 合成事项", "每周一9点 合成事项",
                      "农历八月十五 合成事项", "2025-10-24 合成事项", "今天9:00 合成事项",
                      "明天14:00-14:00 合成事项", "版本1.2.3 合成事项", "https://example.test/10:30",
                      "比分10:19", "9:30 PM", "明天14点 UTC", "明天上午", "明天09:30:45", "10月24日下周六", "明天14点到13点", "明天14点到16", "明天9:30-11", "1.2.3", "下下个月20号", "明天上午12点", "明天晚上12点半"] {
            guard case .needsReview = parser.parse(value, relativeTo: now) else {
                XCTFail("Expected review for synthetic case: \(value)"); continue
            }
        }
    }

    func testOrdinaryNumbersAndTextDoNotInventDates() {
        for value in ["合成事项", "整理第19份材料", "2027届合成招聘", "预算300元", "记录方案设计"] {
            XCTAssertEqual(parser.parse(value, relativeTo: now), .none, value)
        }
    }

    func testDSTMissingHourDoesNotSilentlyBecomeAnotherTime() {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let reference = local.date(from: DateComponents(year: 2027, month: 3, day: 1))!
        guard case .needsReview = MemoDateParser(calendar: local).parse("2027-3-14 2:30 合成事项", relativeTo: reference) else {
            return XCTFail("Nonexistent local clock time must require review")
        }
    }
}
