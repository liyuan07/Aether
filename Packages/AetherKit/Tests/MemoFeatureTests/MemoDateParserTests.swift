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
        for value in ["明天上午十一点到十二点, 合成面试", "明早11点到12点 合成面试",
                      "明天早晨11:30-12:00 合成面试"] {
            let minute = value.contains("11:30") ? 30 : 0
            check(value, date(2026, 10, 21, 11, minute), date(2026, 10, 21, 12))
        }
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
                      "比分10:19", "9:30 PM", "明天14点 UTC", "明天上午", "明天09:30:45", "10月24日下周六", "明天14点到13点", "明天14点到16", "明天9:30-11", "1.2.3", "下下个月20号", "明天上午12点", "明天晚上12点半",
                      "明天上午11点到12点半", "明天上午11点到上午12点"] {
            guard case .needsReview = parser.parse(value, relativeTo: now) else {
                XCTFail("Expected review for synthetic case: \(value)"); continue
            }
        }
    }

    func testRewrittenTitlesResolveRelativeDatesAndPreserveSubjects() throws {
        let reference = date(2026, 10, 21, 10)
        let cases = [
            ("明天上午十一点到十二点, 合成面试", "10月22日(周四) 11:00-12:00 合成面试"),
            ("明早九点半，合成面试（第2轮）", "10月22日(周四) 09:30-10:30 合成面试（第2轮）"),
            ("明天上午十一点半 合成事项", "10月22日(周四) 11:30-12:30 合成事项"),
            ("下周一14-16点 合成会议", "10月26日(周一) 14:00-16:00 合成会议"),
            ("合成会议 明天14点到16点", "10月22日(周四) 14:00-16:00 合成会议"),
            ("10月24日(周六)14:00-16:00 合成事项", "10月24日(周六) 14:00-16:00 合成事项"),
            ("明天，合成截止", "10月22日(周四) 合成截止"),
            ("明天晚上十一点到凌晨一点 合成值班", "10月22日(周四) 23:00-次日01:00 合成值班"),
            ("明天11点到下午1点 合成事项", "10月22日(周四) 11:00-13:00 合成事项"),
            ("明天14点 合成：第2轮，材料3份", "10月22日(周四) 14:00-15:00 合成：第2轮，材料3份"),
            ("明天14点 ＡＰＩ（ガイド）👨‍💻 e\u{301}", "10月22日(周四) 14:00-15:00 ＡＰＩ（ガイド）👨‍💻 e\u{301}"),
            ("👨‍💻 ＡＰＩ明天14点 合成事项", "10月22日(周四) 14:00-15:00 👨‍💻 ＡＰＩ 合成事项"),
            ("下个月二号上午十点 合成事项", "11月2号(周一) 10:00-11:00 合成事项"),
            ("明年一月二日14点 合成事项", "2027年1月2日(周六) 14:00-15:00 合成事项"),
            ("明天上午十一点到十二点", "10月22日(周四) 11:00-12:00")
        ]
        for (input, expected) in cases {
            let result = parser.interpret(input, relativeTo: reference)
            XCTAssertEqual(result.title, expected, input)
            let schedule = try XCTUnwrap(result.resolution.schedule, input)
            let reparsed = try XCTUnwrap(parser.parse(result.title, relativeTo: reference).schedule, input)
            XCTAssertEqual(reparsed.start, schedule.start, input)
            XCTAssertEqual(reparsed.end, schedule.end, input)
            XCTAssertEqual(reparsed.isAllDay, schedule.isAllDay, input)
            XCTAssertEqual(parser.interpret(result.title, relativeTo: reference).title, result.title, input)
        }
        for input in ["2月30日 合成事项", "明天上午12点 合成事项", "合成事项 第2轮"] {
            XCTAssertEqual(parser.interpret(input, relativeTo: reference).title, input)
        }
        XCTAssertEqual(parser.interpret("明天上午十一点 合成事项", relativeTo: date(2026, 12, 31, 10)).title,
                       "2027年1月1日(周五) 11:00-12:00 合成事项")
    }

    func testOrdinaryNumbersAndTextDoNotInventDates() {
        for value in ["合成事项", "整理第19份材料", "2027届合成招聘", "预算300元", "记录方案设计"] {
            XCTAssertEqual(parser.parse(value, relativeTo: now), .none, value)
        }
    }

    func testDottedClocksUseTimeContextWithoutChangingBareDottedDates() throws {
        for value in ["周六下午18.15 合成面试", "星期六晚上18.15 合成面试", "周六18.15 合成面试",
                      "周六下午6.15 合成面试", "10月24日18.15 合成面试", "周六下午１８．１５ 合成面试"] {
            check(value, date(2026, 10, 24, 18, 15), date(2026, 10, 24, 19, 15))
            XCTAssertEqual(parser.interpret(value, relativeTo: now).title, "10月24日(周六) 18:15-19:15 合成面试")
        }
        for value in ["周六下午18.15-19.45 合成面试", "周六18:15至19.45 合成面试"] {
            check(value, date(2026, 10, 24, 18, 15), date(2026, 10, 24, 19, 45))
        }
        check("明天上午9.30 合成事项", date(2026, 10, 21, 9, 30), date(2026, 10, 21, 10, 30))
        check("10.23截止 合成事项", date(2026, 10, 23), date(2026, 10, 24), allDay: true)
        for value in ["周六上午18.15 合成事项", "周六下午25.15 合成事项", "周六下午18.75 合成事项",
                      "周六下午18.15.30 合成事项", "版本18.15", "预算18.15元", "https://example.test/18.15"] {
            XCTAssertNil(parser.parse(value, relativeTo: now).schedule, value)
        }
    }

    func testAllDayDeadlineWeekdayAndStoredTimingNormalization() throws {
        let reference = date(2026, 10, 21, 10)
        let result = parser.interpret("10月23号截止 合成事项", relativeTo: reference)
        XCTAssertEqual(result.title, "10月23号(周五)截止 合成事项")
        let schedule = try XCTUnwrap(result.resolution.schedule)
        XCTAssertEqual(schedule.summary, "2026年10月23日(周五) 全天")
        XCTAssertEqual(parser.standardizedTitle(result.title, schedule: schedule, relativeTo: reference), result.title)
        let old = MemoSchedule(start: date(2025, 10, 23, 14), end: date(2025, 10, 23, 16),
                               isAllDay: false, explanation: "", timeZone: "Asia/Shanghai")
        XCTAssertEqual(parser.standardizedTitle("2025年10月23日 14-16点 合成事项", schedule: old, relativeTo: reference),
                       "2025年10月23日(周四) 14:00-16:00 合成事项")
    }

    func testDSTMissingHourDoesNotSilentlyBecomeAnotherTime() {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let reference = local.date(from: DateComponents(year: 2027, month: 3, day: 1))!
        guard case .needsReview = MemoDateParser(calendar: local).parse("2027-3-14 2:30 合成事项", relativeTo: reference) else {
            return XCTFail("Nonexistent local clock time must require review")
        }
    }

    func testWithinDaysUsesConfirmedForwardDayRuleAndPreservesSubject() throws {
        let reference = date(2026, 10, 22, 15)
        for input in ["三天之内, 合成测评", "三天内 合成测评", "3天以内，合成测评", "３天之内 合成测评",
                      "未来三天内 合成测评", "在三天之内 合成测评", "从今天起三天之内 合成测评", "接下来三个自然日内 合成测评",
                      "三日之内 合成测评", "合成测评，三天内", "三天内截止 合成测评"] {
            let result = parser.interpret(input, relativeTo: reference)
            let schedule = try XCTUnwrap(result.resolution.schedule, input)
            XCTAssertEqual(schedule.start, date(2026, 10, 25), input)
            XCTAssertEqual(schedule.end, date(2026, 10, 26), input)
            XCTAssertTrue(schedule.isAllDay, input)
            XCTAssertEqual(result.title, "10月25日(周日)截止 合成测评", input)
            XCTAssertEqual(parser.interpret(result.title, relativeTo: reference).title, result.title)
        }
        XCTAssertEqual(parser.interpret("一天内 合成事项", relativeTo: reference).resolution.schedule?.start, date(2026, 10, 23))
        XCTAssertEqual(parser.interpret("两周内 合成事项", relativeTo: reference).resolution.schedule?.start, date(2026, 11, 5))
        XCTAssertEqual(parser.interpret("三天内 合成事项", relativeTo: date(2026, 12, 30, 15)).title,
                       "2027年1月2日(周六)截止 合成事项")
        for input in ["零天内 合成事项", "0天内 合成事项", "-3天内 合成事项", "1.5天内 合成事项", "10000天内 合成事项",
                      "三天内或五天内 合成事项", "明天三天内 合成事项", "10月25日三天内 合成事项", "三个工作日内 合成事项",
                      "每三天内 合成事项", "一百天内 合成事项", "三天内或-2天内 合成事项"] {
            guard case .needsReview = parser.parse(input, relativeTo: reference) else {
                XCTFail("Expected ambiguous or unsupported deadline to require review: \(input)"); continue
            }
        }
    }

    func testStartAndDurationProduceExactMultiDayRangeAndStableTitle() throws {
        let reference = date(2026, 10, 22, 10)
        for input in ["下午5点开始 72小时 合成评测", "下午五点开始七十二小时 合成评测",
                      "下午17.00开始持续７２个小时 合成评测", "合成评测 下午5点起为期3天"] {
            let result = parser.interpret(input, relativeTo: reference)
            let schedule = try XCTUnwrap(result.resolution.schedule, input)
            XCTAssertEqual(schedule.start, date(2026, 10, 22, 17))
            XCTAssertEqual(schedule.end, date(2026, 10, 25, 17))
            XCTAssertFalse(schedule.isAllDay)
            XCTAssertEqual(result.title, "10月22日(周四) 17:00-10月25日(周日) 17:00 合成评测")
            XCTAssertEqual(parser.interpret(result.title, relativeTo: reference).title, result.title)
            XCTAssertEqual(parser.parse(result.title, relativeTo: reference).schedule?.end, schedule.end)
            XCTAssertEqual(parser.parse(result.title, relativeTo: date(2026, 10, 23, 10)).schedule?.end, schedule.end)
            XCTAssertEqual(parser.standardizedTitle(result.title, schedule: schedule, relativeTo: reference), result.title)
        }
        XCTAssertEqual(parser.parse("下午5点开始72小时 合成评测", relativeTo: date(2026, 10, 22, 18)).schedule?.end,
                       date(2026, 10, 26, 17))
        XCTAssertEqual(parser.parse("今天下午5点开始72小时 合成评测", relativeTo: date(2026, 10, 22, 18)).schedule?.end,
                       date(2026, 10, 25, 17))
        XCTAssertEqual(parser.parse("下午5点持续1.5小时 合成评测", relativeTo: reference).schedule?.end, date(2026, 10, 22, 18, 30))
        XCTAssertEqual(parser.parse("下午5点持续30分钟 合成评测", relativeTo: reference).schedule?.end, date(2026, 10, 22, 17, 30))
        let nextDay = parser.interpret("下午5点开始25小时 合成评测", relativeTo: reference)
        XCTAssertEqual(nextDay.title, "10月22日(周四) 17:00-10月23日(周五) 18:00 合成评测")
        XCTAssertEqual(parser.parse(nextDay.title, relativeTo: reference).schedule?.end, date(2026, 10, 23, 18))
        let acrossYear = parser.interpret("下午5点开始72小时 合成评测", relativeTo: date(2026, 12, 30, 10))
        XCTAssertEqual(acrossYear.title, "12月30日(周三) 17:00-2027年1月2日(周六) 17:00 合成评测")
        XCTAssertEqual(parser.parse(acrossYear.title, relativeTo: date(2026, 12, 30, 10)).schedule?.end, date(2027, 1, 2, 17))
        for input in ["下午5点开始0小时 合成评测", "下午5点开始-72小时 合成评测", "开始72小时 合成评测",
                      "下午5点到6点持续72小时 合成评测", "下午5点持续72小时为期3天 合成评测",
                      "三天内下午5点开始72小时 合成评测", "下午5点开始0.5分钟 合成评测", "下午5点开始72小时内 合成评测",
                      "今天下午5点开始30分钟 合成评测"] {
            let anchor = input.hasPrefix("今天") ? date(2026, 10, 22, 18) : reference
            guard case .needsReview = parser.parse(input, relativeTo: anchor) else { XCTFail(input); continue }
        }
    }

    func testDurationHoursAreElapsedHoursAcrossDST() throws {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let reference = local.date(from: DateComponents(year: 2027, month: 3, day: 12, hour: 10))!
        let result = MemoDateParser(calendar: local).interpret("下午5点开始72小时 合成评测", relativeTo: reference)
        let schedule = try XCTUnwrap(result.resolution.schedule)
        XCTAssertEqual(schedule.end.timeIntervalSince(schedule.start), 72 * 3600)
        XCTAssertEqual(local.component(.day, from: schedule.end), 15)
        XCTAssertEqual(local.component(.hour, from: schedule.end), 18)
    }

    func testClockFollowedByBareDurationDoesNotNeedConnectorWords() throws {
        let reference = date(2026, 10, 22, 18)
        for input in ["今天下午五点 72小时 合成测评", "今天下午五点72小时 合成测评", "今天下午17:00，72小时 合成测评",
                      "今天下午17.00 ７２个小时 合成测评", "今天下午五点 七十二小时 合成测评", "今天下午五点 3天 合成测评"] {
            let result = parser.interpret(input, relativeTo: reference)
            let schedule = try XCTUnwrap(result.resolution.schedule, input)
            XCTAssertEqual(schedule.start, date(2026, 10, 22, 17), input)
            XCTAssertEqual(schedule.end, date(2026, 10, 25, 17), input)
            XCTAssertEqual(result.title, "10月22日(周四) 17:00-10月25日(周日) 17:00 合成测评", input)
            XCTAssertEqual(parser.interpret(result.title, relativeTo: reference).title, result.title)
        }
        XCTAssertEqual(parser.parse("今天下午五点 1.5小时 合成事项", relativeTo: date(2026, 10, 22, 17)).schedule?.end,
                       date(2026, 10, 22, 18, 30))
        for input in ["今天下午五点 -72小时 合成测评", "今天下午五点 0小时 合成测评", "今天下午五点 72小时内 合成测评",
                      "今天下午五点 72小时30分钟 合成测评", "今天下午五点到六点 72小时 合成测评"] {
            guard case .needsReview = parser.parse(input, relativeTo: reference) else { XCTFail(input); continue }
        }
        let subject = parser.interpret("明天17点 讨论72小时方案", relativeTo: reference)
        XCTAssertEqual(subject.title, "10月23日(周五) 17:00-18:00 讨论72小时方案")
    }
}
