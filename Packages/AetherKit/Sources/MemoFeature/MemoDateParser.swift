import Foundation

struct MemoSchedule: Codable, Equatable {
    let start: Date
    let end: Date
    let isAllDay: Bool
    let explanation: String
    var timeZone: String = TimeZone.current.identifier

    var summary: String {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: timeZone)
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = isAllDay ? "yyyy年M月d日(EEE) 全天" : "yyyy年M月d日(EEE) HH:mm"
        let startText = formatter.string(from: start)
        guard !isAllDay else { return startText }
        var displayCalendar = Calendar(identifier: .gregorian)
        displayCalendar.timeZone = formatter.timeZone
        formatter.dateFormat = displayCalendar.isDate(start, inSameDayAs: end) ? "HH:mm" :
            (displayCalendar.component(.year, from: start) == displayCalendar.component(.year, from: end)
             ? "M月d日(EEE) HH:mm" : "yyyy年M月d日(EEE) HH:mm")
        return startText + "–" + formatter.string(from: end)
    }
}

enum MemoDateResolution: Equatable {
    case none
    case needsReview(String)
    case scheduled(MemoSchedule)

    var schedule: MemoSchedule? {
        if case .scheduled(let value) = self { return value }
        return nil
    }
}

struct MemoDateInterpretation {
    let resolution: MemoDateResolution
    let title: String
}

/// Deterministic local grammar. Never let Calendar normalize an impossible date silently.
/// Dotted clocks require an explicit time context; bare dotted dates remain month/day.
struct MemoDateParser {
    var calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = .current
        return value
    }()
    private let number = "[0-9零〇一二两三四五六七八九十]{1,4}"
    private let period = "凌晨|早上|早晨|上午|中午|下午|傍晚|晚上|晚间"

    private struct ParsedContent {
        let subject: String
        var daySuffix = "日"
    }

    func parse(_ input: String, relativeTo now: Date = Date()) -> MemoDateResolution {
        interpret(input, relativeTo: now).resolution
    }

    func interpret(_ input: String, relativeTo now: Date = Date()) -> MemoDateInterpretation {
        var content: ParsedContent?
        let resolution = parse(input, relativeTo: now, content: &content)
        guard let schedule = resolution.schedule, let content else {
            return MemoDateInterpretation(resolution: resolution, title: input.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return MemoDateInterpretation(resolution: resolution, title: formattedTitle(schedule, content: content, relativeTo: now))
    }

    /// Persisted timing is authoritative, including manual overrides and already-past events.
    /// Reuse the grammar only to identify the old temporal spans, never to move the event.
    func standardizedTitle(_ input: String, schedule: MemoSchedule, relativeTo reference: Date,
                           requiringMatchingTiming: Bool = false) -> String {
        var local = self
        local.calendar.timeZone = TimeZone(identifier: schedule.timeZone) ?? calendar.timeZone
        var content: ParsedContent?
        let resolution = local.parse(input, relativeTo: reference, content: &content, allowPast: true)
        if requiringMatchingTiming, let parsed = resolution.schedule,
           (abs(parsed.start.timeIntervalSince(schedule.start)) >= 1 ||
            abs(parsed.end.timeIntervalSince(schedule.end)) >= 1 || parsed.isAllDay != schedule.isAllDay) { return input }
        if case .none = resolution { content = ParsedContent(subject: input.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard let content else { return input }
        return local.formattedTitle(schedule, content: content, relativeTo: reference)
    }

    private func formattedTitle(_ schedule: MemoSchedule, content: ParsedContent, relativeTo reference: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = calendar.component(.year, from: schedule.start) == calendar.component(.year, from: reference)
            ? "M月d\(content.daySuffix)(EEE)" : "yyyy年M月d\(content.daySuffix)(EEE)"
        var title = formatter.string(from: schedule.start)
        if !schedule.isAllDay {
            title += " "
            formatter.dateFormat = "HH:mm"
            title += formatter.string(from: schedule.start) + "-"
            if !calendar.isDate(schedule.start, inSameDayAs: schedule.end) {
                let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: schedule.start),
                                                   to: calendar.startOfDay(for: schedule.end)).day
                if days == 1, schedule.end.timeIntervalSince(schedule.start) <= 24 * 3600 { title += "次日" }
                else {
                    formatter.dateFormat = calendar.component(.year, from: schedule.start) == calendar.component(.year, from: schedule.end)
                        ? "M月d日(EEE) HH:mm" : "yyyy年M月d日(EEE) HH:mm"
                }
            }
            title += formatter.string(from: schedule.end)
        }
        if !content.subject.isEmpty {
            title += (schedule.isAllDay && content.subject.hasPrefix("截止") ? "" : " ") + content.subject
        }
        return title
    }

    private func parse(_ input: String, relativeTo now: Date, content: inout ParsedContent?, allowPast: Bool = false) -> MemoDateResolution {
        var source = ParsingSource(input)
        for (short, full) in [("今晚", "今天晚上"), ("明晚", "明天晚上"), ("今早", "今天早上"), ("明早", "明天早上"), ("今晨", "今天早晨")] {
            source.replace(short, with: full)
        }
        // Context disambiguates 18.15 as a clock while 10.23 remains a date.
        // Normalize before date matching, and retain source ownership for title extraction.
        source.replace("((?:\(period))\\s*)([0-9]{1,2})\\.([0-9]{2})(?![0-9./])", with: "$1$2:$3")
        let dayContext = "今天|今日|明天|明日|后天|(?:本|这|下|上)?(?:周|星期|礼拜)[一二三四五六日天1-7]|\(number)[日号]"
        source.replace("((?:\(dayContext))\\s*)(1[3-9]|2[0-3])\\.([0-9]{2})(?![0-9./])", with: "$1$2:$3")
        source.replace("([0-9]{1,2}(?::[0-9]{2}|[点时])\\s*[-~～—–至到]\\s*(?:(?:次日|第二天)\\s*)?)([0-9]{1,2})\\.([0-9]{2})(?![0-9./])", with: "$1$2:$3")
        var text = source.text
        if !matches("大后天|大前天|下下|上上", text).isEmpty {
            return .needsReview("该相对日期请手动设置")
        }
        let currentYear = calendar.component(.year, from: now)
        for (word, offset) in [("今年", 0), ("明年", 1), ("后年", 2), ("去年", -1)] {
            source.replace(word + "(?=\\s*" + number + "\\s*(?:月|[/.]))", with: "\(currentYear + offset)年")
        }
        for (word, offset) in [("这个月", 0), ("本月", 0), ("下个月", 1), ("下月", 1)] {
            let target = calendar.date(byAdding: .month, value: offset, to: now)!
            let prefix = "\(calendar.component(.year, from: target))年\(calendar.component(.month, from: target))月"
            source.replace(word + "(?=\\s*" + number + "\\s*[日号])", with: prefix)
        }
        text = source.text
        // Read our explicit multi-day representation through the same endpoint validation.
        let endpoint = "((?:[0-9]{4}年)?[0-9]{1,2}月[0-9]{1,2}[日号]\\(周[一二三四五六日]\\)\\s+[0-9]{2}:[0-9]{2})"
        if let range = matches("^\\s*\(endpoint)\\s*[-–—至到]\\s*\(endpoint)(?:\\s+(.*))?$", text).first {
            var ignored: ParsedContent?
            var startToken = capture(range, 1, text)
            let endToken = capture(range, 2, text)
            if matches("^[0-9]{4}年", startToken).isEmpty {
                var year = calendar.component(.year, from: now)
                if let explicitEnd = matches("^([0-9]{4})年([0-9]{1,2})月", endToken).first,
                   let startMonth = matches("^([0-9]{1,2})月", startToken).first,
                   let endYear = Int(capture(explicitEnd, 1, endToken)),
                   let endMonth = Int(capture(explicitEnd, 2, endToken)),
                   let firstMonth = Int(capture(startMonth, 1, startToken)) {
                    year = endYear - (firstMonth > endMonth ? 1 : 0)
                }
                startToken = "\(year)年" + startToken
            }
            let first = parse(startToken, relativeTo: now, content: &ignored, allowPast: true)
            guard let start = first.schedule, !start.isAllDay else { return .needsReview("开始日期或时间无效，请手动确认") }
            let last = parse(endToken, relativeTo: start.start, content: &ignored, allowPast: true)
            guard let end = last.schedule, !end.isAllDay, end.start > start.start,
                  end.start.timeIntervalSince(start.start) <= 365 * 86400, allowPast || end.start > now else {
                return .needsReview("结束日期或时间无效，或持续时间超过一年")
            }
            let temporal = NSRange(location: range.range(at: 1).location,
                                   length: NSMaxRange(range.range(at: 2)) - range.range(at: 1).location)
            content = ParsedContent(subject: source.originalSubject(masked: replacing(temporal, in: text))
                .trimmingCharacters(in: .whitespacesAndNewlines),
                                    daySuffix: capture(range, 1, text).contains("号") ? "号" : "日")
            return .scheduled(MemoSchedule(start: start.start, end: end.start, isAllDay: false,
                                           explanation: "明确起止日期", timeZone: calendar.timeZone.identifier))
        }
        let durationNumber = "(?:[0-9]{1,4}(?:\\.[0-9]{1,2})?|[零〇一二两三四五六七八九十]{1,4})"
        var durationMatches = matches("(?:开始\\s*(?:持续|为期)?|起\\s*(?:持续|为期)?|持续|为期)\\s*(\(durationNumber))\\s*(?:个\\s*)?(小时|分钟|天)(?!之内|以内|内|后)", text)
        // An adjacent clock already supplies the start context: “今天五点 72小时”.
        // Do not infer durations from unrelated numbers in the subject.
        func followsClock(_ match: NSTextCheckingResult) -> Bool {
            let prefix = (text as NSString).substring(to: match.range.location)
            let clockEnding = "\(number)\\s*(?::[0-9]{1,2}|[点时]\\s*(?:半|一刻|三刻|\(number)\\s*分?)?)[\\s,，;；]*$"
            return !matches(clockEnding, prefix).isEmpty
        }
        for candidate in matches("(?<![-−.0-9零〇一二两三四五六七八九十百千万])(\(durationNumber))\\s*(?:个\\s*)?(小时|分钟|天)(?!之内|以内|内|后)", text) {
            if followsClock(candidate), durationMatches.allSatisfy({ NSIntersectionRange($0.range, candidate.range).length == 0 }) {
                durationMatches.append(candidate)
            }
        }
        durationMatches.sort { $0.range.location < $1.range.location }
        let durationLike = matches("[0-9零〇一二两三四五六七八九十百千万.−-]+\\s*(?:个\\s*)?(?:(?:小时|分钟)(?!后)|天(?!之内|以内|内|后))", text)
        if durationMatches.count > 1 || durationLike.contains(where: { candidate in
            guard !durationMatches.isEmpty || followsClock(candidate) else { return false }
            return !durationMatches.contains { NSIntersectionRange($0.range, candidate.range).length == candidate.range.length }
        }) { return .needsReview("持续时间不明确，请只写一个有效时长") }
        var duration: TimeInterval?
        if let match = durationMatches.first {
            let raw = capture(match, 1, text)
            let count = Double(raw) ?? integer(raw).map(Double.init)
            let unit = capture(match, 2, text)
            let factor: Double = unit == "小时" ? 3600 : (unit == "分钟" ? 60 : 86400)
            guard let count, count > 0, count * factor <= 365 * 86400,
                  (count * factor).truncatingRemainder(dividingBy: 60) == 0 else {
                return .needsReview("持续时间需为正数、精确到分钟且不超过一年")
            }
            duration = count * factor
        } else if !durationLike.isEmpty, !matches("开始|持续|为期", text).isEmpty {
            return .needsReview("持续时间无效，请明确开始时刻与正数时长")
        }
        let limitPattern = "(?<![-−.0-9零〇一二两三四五六七八九十百千万])(?:在\\s*)?(?:(?:从(?:今天|今日)(?:起|开始)?|未来|今后|接下来)\\s*)?(\(number))\\s*(?:个\\s*)?(天|自然日|日|周|星期)\\s*(?:之内|以内|内)"
        let limitMatches = matches(limitPattern, text)
        if duration != nil, !limitMatches.isEmpty { return .needsReview("限期与持续时间同时出现，请明确起止时间") }
        let limitLikeMatches = matches("[0-9零〇一二两三四五六七八九十百千万]+\\s*(?:个\\s*)?(?:天|自然日|日|周|星期)\\s*(?:之内|以内|内)", text)
        if limitLikeMatches.contains(where: { candidate in
            !limitMatches.contains { NSIntersectionRange($0.range, candidate.range).length == candidate.range.length }
        }) {
            return .needsReview("限期天数无效，请使用正整数天数")
        }
        if !matches("(?:每|隔)\\s*\(number)\\s*(?:天|自然日|日|周|星期)", text).isEmpty {
            return .needsReview("周期请手动设置时间")
        }
        if matches("农历|阴历|每[天日周星期月年]|工作日|周末|隔周|月底|月初|下旬|中旬|上旬|大后天|大前天|下下|上上|时区|UTC|GMT|北京时间|美东|美西|[0-9]\\s*(?:分钟|小时|天|周|个月)后", text).count > 0 {
            return .needsReview("周期、农历、模糊日期或时区请手动设置时间")
        }
        let datePattern = "(?<![0-9A-Za-z./:-])(?:(?:([0-9]{4}|[零〇一二两三四五六七八九]{4})\\s*(?:年|[-/.])\\s*)?(\(number))\\s*(?:月|[-/.])\\s*(\(number))\\s*(?:[日号]|(?![0-9点时:]))|(\(number))\\s*[日号])"
        func outsideLimit(_ match: NSTextCheckingResult) -> Bool {
            (limitMatches + durationMatches).allSatisfy { NSIntersectionRange($0.range, match.range).length == 0 }
        }
        let dateMatches = matches(datePattern, text).filter(outsideLimit)
        let relativeMatches = matches("今天|今日|明天|明日|后天|昨天|昨日|前天", text).filter(outsideLimit)
        let weekMatches = matches("(本|这|下|上)?(?:周|星期|礼拜)([一二三四五六日天1-7])", text)
        // A parenthesized weekday attached to a date is a consistency check, not a second date.
        if dateMatches.count + relativeMatches.count + limitMatches.count > 1 || weekMatches.count > 1 {
            return .needsReview("检测到多个日期，请拆成多条备忘录或手动设置")
        }
        var notes: [String] = []
        var day = calendar.startOfDay(for: now)
        var hasDay = false
        var inferYear = false
        var inferMonth = false
        var requestedMonth = 0
        var requestedDay = 0
        var requestedYear = calendar.component(.year, from: now)
        var timeText = text
        var daySuffix = "日"
        if let match = dateMatches.first {
            daySuffix = capture(match, 0, text).contains("号") ? "号" : "日"
            hasDay = true
            let year = capture(match, 1, text)
            let month = capture(match, 2, text)
            let date = capture(match, 3, text)
            let onlyDay = capture(match, 4, text)
            requestedMonth = month.isEmpty ? calendar.component(.month, from: now) : integer(month) ?? 0
            requestedDay = integer(onlyDay.isEmpty ? date : onlyDay) ?? 0
            inferYear = year.isEmpty && !month.isEmpty
            inferMonth = month.isEmpty
            requestedYear = year.isEmpty ? requestedYear : integer(year) ?? 0
            guard (1...12).contains(requestedMonth), (1...31).contains(requestedDay), (1900...9999).contains(requestedYear) else {
                return .needsReview("日期超出有效范围，请手动设置")
            }
            // Missing year/month: search valid future candidates, including leap days and month ends.
            let limit = inferMonth ? 24 : (inferYear ? 8 : 1)
            var found: Date?
            for offset in 0..<limit {
                var y = requestedYear, m = requestedMonth
                if inferMonth {
                    let index = m - 1 + offset
                    y += index / 12; m = index % 12 + 1
                } else if inferYear { y += offset }
                if let candidate = strictDate(year: y, month: m, day: requestedDay),
                   (!inferYear && !inferMonth || candidate >= day) {
                    found = candidate; break
                }
            }
            guard let found else { return .needsReview("日期不存在，请检查月份、天数和闰年") }
            day = found
            if inferYear { notes.append("未写年份，取最近的该日期") }
            if inferMonth { notes.append("未写年月，取最近的该日") }
            timeText = replacing(match.range, in: timeText)
        } else if let match = limitMatches.first {
            guard let count = integer(capture(match, 1, text)), count > 0 else {
                return .needsReview("限期天数无效，请使用正整数天数")
            }
            let unit = capture(match, 2, text)
            let days = count * (["周", "星期"].contains(unit) ? 7 : 1)
            guard days <= 3650, let deadline = calendar.date(byAdding: .day, value: days, to: day) else {
                return .needsReview("限期超出支持范围，请手动设置日期")
            }
            day = deadline
            hasDay = true
            notes.append("从今天往后推\(days)个自然日，取该日为截止日")
            timeText = replacing(match.range, in: timeText)
        } else if let match = relativeMatches.first {
            hasDay = true
            let token = capture(match, 0, text)
            let offset = ["今天": 0, "今日": 0, "明天": 1, "明日": 1, "后天": 2, "昨天": -1, "昨日": -1, "前天": -2][token]!
            day = calendar.date(byAdding: .day, value: offset, to: day)!
            timeText = replacing(match.range, in: timeText)
        }
        if let match = weekMatches.first {
            let weekday = ["日": 1, "天": 1, "一": 2, "二": 3, "三": 4, "四": 5, "五": 6, "六": 7,
                           "1": 2, "2": 3, "3": 4, "4": 5, "5": 6, "6": 7, "7": 1][capture(match, 2, text)]!
            if hasDay {
                guard calendar.component(.weekday, from: day) == weekday else { return .needsReview("日期与星期不一致，请手动确认") }
                let prefix = capture(match, 1, text)
                if !prefix.isEmpty {
                    let today = calendar.startOfDay(for: now)
                    let mondayIndex = (calendar.component(.weekday, from: today) + 5) % 7
                    let weekOffset = prefix == "下" ? 7 : (prefix == "上" ? -7 : 0)
                    let expected = calendar.date(byAdding: .day, value: (weekday + 5) % 7 - mondayIndex + weekOffset, to: today)!
                    guard expected == day else { return .needsReview("日期与指定周次不一致，请手动确认") }
                }
                timeText = removingWeekday(match, from: timeText)
            } else {
                let prefix = capture(match, 1, text)
                let mondayIndex = (calendar.component(.weekday, from: day) + 5) % 7
                let targetIndex = (weekday + 5) % 7
                var offset = targetIndex - mondayIndex
                if prefix == "下" { offset += 7 }
                else if prefix == "上" { offset -= 7 }
                else if prefix.isEmpty && offset < 0 { offset += 7 }
                day = calendar.date(byAdding: .day, value: offset, to: day)!
                hasDay = true
                notes.append(prefix.isEmpty ? "未写哪一周，取最近的该星期" : "按周一至周日计算自然周")
                timeText = removingWeekday(match, from: timeText)
            }
        }
        // Avoid interpreting URL fragments, versions, ratios and explicit alternative dates as appointments.
        if !matches("https?://\\S*\\d[:/.]\\d|\\d+:\\d+:\\d+|\\d+\\s*[:：]\\s*\\d+\\s*(?:的)?(?:比例|比分)|比分|比例|版本|\\d+\\s*(?:月|日|号)\\s*(?:或|和|、|/)|(?:今天|明天|后天|周[一二三四五六日天])\\s*(?:或|和|、)", text).isEmpty {
            return .needsReview("时间表达可能有歧义，请手动设置")
        }
        let timePattern = "(?<![0-9A-Za-z:/.])(?:((?:\(period)))\\s*)?(\(number))\\s*(?::\\s*([0-9]{1,2})(?![0-9])|[点时]\\s*(半|一刻|三刻|\(number)\\s*分?)?)(?![0-9])"
        for match in durationMatches { timeText = replacing(match.range, in: timeText) }
        // Expand an abbreviated first endpoint, e.g. 14-16点 / 下午2至4点.
        source.text = timeText // Date/weekday masking preserves UTF-16 offsets.
        source.replace("(?<![0-9])([0-9]{1,2})\\s*([-~～—–至到])\\s*(?=[0-9]{1,2}\\s*[点时])", with: "$1点$2")
        timeText = source.text
        let times = matches(timePattern, timeText)
        if duration != nil, times.count != 1 { return .needsReview("请写一个明确的开始时刻，持续时长不能与结束时刻混用") }
        guard times.count <= 2 else { return .needsReview("检测到多个时间，请拆成多条备忘录") }
        if times.count == 2 {
            let between = (timeText as NSString).substring(with: NSRange(location: NSMaxRange(times[0].range), length: times[1].range.location - NSMaxRange(times[0].range)))
            guard !matches("^\\s*[-~～—–至到]\\s*(?:次日|第二天)?\\s*$", between).isEmpty else { return .needsReview("多个时间未构成时间段，请手动设置") }
        }
        // If temporal-looking syntax remains, don't silently fall back to a partial date or time.
        var remainder = timeText as NSString
        for match in times.reversed() { remainder = remainder.replacingCharacters(in: match.range, with: " ") as NSString }
        if !matches("[0-9]\\s*[:：/点时月号]|[0-9]{4}[-/.][0-9]|[./]\\s*[0-9]|下午|上午|晚上|中午|凌晨|明年|今年|去年|下月|下个月|本月|这月|AM|PM|am|pm", remainder as String).isEmpty {
            return .needsReview("日期或时间不完整，或尚不支持此写法，请手动设置")
        }
        if !times.isEmpty, !matches("[-~～—–至到]\\s*(?:次日|第二天)?\\s*[0-9零一二三四五六七八九十]|[0-9]\\s*[-~～—–至到]", remainder as String).isEmpty {
            return .needsReview("时间段不完整，请为起止时间都写上点或分钟")
        }
        guard hasDay || !times.isEmpty else { return .none }
        // Remove exactly the recognized temporal spans, including the range connector.
        // Never strip arbitrary numbers or punctuation from the remaining subject.
        var subject = timeText
        if let first = times.first, let last = times.last {
            subject = replacing(NSRange(location: first.range.location,
                                        length: NSMaxRange(last.range) - first.range.location), in: subject)
        }
        let subjectEdges = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，;；:：、"))
        var cleanedSubject = source.originalSubject(masked: subject).trimmingCharacters(in: subjectEdges)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        if !limitMatches.isEmpty, !cleanedSubject.contains("截止") {
            cleanedSubject = "截止" + (cleanedSubject.isEmpty ? "" : " " + cleanedSubject)
        }
        guard let first = times.first else {
            guard allowPast || day >= calendar.startOfDay(for: now) else { return .needsReview("日期已过去，请确认后手动设置") }
            content = ParsedContent(subject: cleanedSubject, daySuffix: daySuffix)
            return .scheduled(MemoSchedule(start: day, end: calendar.date(byAdding: .day, value: 1, to: day)!, isAllDay: true, explanation: (notes + ["未写小时，创建全天日程"]).joined(separator: "；"), timeZone: calendar.timeZone.identifier))
        }
        func clock(_ match: NSTextCheckingResult, inherited: String = "", isEnd: Bool = false) -> (Int, Int)? {
            guard var hour = integer(capture(match, 2, timeText)) else { return nil }
            let p = capture(match, 1, timeText).isEmpty ? inherited : capture(match, 1, timeText)
            let minuteText = capture(match, 3, timeText)
            let part = capture(match, 4, timeText).replacingOccurrences(of: "分", with: "").trimmingCharacters(in: .whitespaces)
            let minute = !minuteText.isEmpty ? Int(minuteText) : (["": 0, "半": 30, "一刻": 15, "三刻": 45][part] ?? integer(part))
            if !p.isEmpty {
                guard (0...23).contains(hour) else { return nil }
                if hour > 12, !["下午", "傍晚", "晚上", "晚间"].contains(p) { return nil }
                if ["晚上", "晚间", "傍晚"].contains(p), hour == 12 { return nil }
                if ["下午", "傍晚", "晚上", "晚间"].contains(p), hour < 12 { hour += 12 }
                if p == "中午", hour < 11 { hour += 12 }
                if ["早上", "早晨", "上午"].contains(p), hour == 12 {
                    // An inherited morning period ends naturally at noon, not midnight.
                    guard isEnd, capture(match, 1, timeText).isEmpty, minute == 0 else { return nil }
                }
                if p == "凌晨", hour == 12 { hour = 0 }
            }
            guard (0...23).contains(hour), let minute, (0...59).contains(minute) else { return nil }
            return (hour, minute)
        }
        guard let (hour, minute) = clock(first), var start = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
              calendar.component(.hour, from: start) == hour, calendar.component(.minute, from: start) == minute else {
            return .needsReview("时间不存在或超出范围，请手动设置")
        }
        if !hasDay && start < now {
            day = calendar.date(byAdding: .day, value: 1, to: day)!
            guard let next = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day), calendar.component(.hour, from: next) == hour else { return .needsReview("该时间在本地时区不存在，请手动设置") }
            start = next
        }
        if !hasDay { notes.append("只写时间，取下一次该时刻") }
        var end = calendar.date(byAdding: .hour, value: 1, to: start)!
        if times.count == 2 {
            var inherited = capture(first, 1, timeText)
            if ["晚上", "晚间", "傍晚"].contains(inherited),
               let rawEnd = integer(capture(times[1], 2, timeText)), rawEnd <= 6, hour >= 18 {
                inherited = "凌晨"
            }
            guard let (eh, em) = clock(times[1], inherited: inherited, isEnd: true),
                  var last = calendar.date(bySettingHour: eh, minute: em, second: 0, of: day), calendar.component(.hour, from: last) == eh, calendar.component(.minute, from: last) == em else { return .needsReview("结束时间无效，请手动设置") }
            let between = (timeText as NSString).substring(with: NSRange(location: NSMaxRange(first.range), length: times[1].range.location - NSMaxRange(first.range)))
            let explicitNextDay = between.contains("次日") || between.contains("第二天")
            if last < start, !explicitNextDay, last.addingTimeInterval(86400).timeIntervalSince(start) > 12 * 3600 {
                return .needsReview("结束早于开始且跨日时间较长，请明确写次日或手动设置")
            }
            if explicitNextDay || last < start {
                last = calendar.date(byAdding: .day, value: 1, to: last)!
                guard calendar.component(.hour, from: last) == eh, calendar.component(.minute, from: last) == em else {
                    return .needsReview("结束时间在本地时区不存在，请手动设置")
                }
                notes.append("结束时间在次日")
            }
            guard last > start, last.timeIntervalSince(start) <= 24 * 3600 else { return .needsReview("时间段为空或超过一天，请手动设置") }
            end = last
        } else if let duration {
            end = start.addingTimeInterval(duration)
            notes.append("按实际经过时长计算结束时刻")
        } else { notes.append("未写结束时间，默认一小时") }
        guard allowPast || start >= now || (duration != nil && end > now) else { return .needsReview("时间已过去，请确认后手动设置") }
        content = ParsedContent(subject: cleanedSubject, daySuffix: daySuffix)
        return .scheduled(MemoSchedule(start: start, end: end, isAllDay: false, explanation: notes.joined(separator: "；"), timeZone: calendar.timeZone.identifier))
    }

    private func strictDate(year: Int, month: Int, day: Int) -> Date? {
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              calendar.component(.year, from: date) == year, calendar.component(.month, from: date) == month,
              calendar.component(.day, from: date) == day else { return nil }
        return date
    }
    private func removingWeekday(_ match: NSTextCheckingResult, from text: String) -> String {
        let source = text as NSString
        var range = match.range
        // Only remove parentheses belonging to the weekday; preserve subject parentheses.
        if range.location > 0, NSMaxRange(range) < source.length {
            let before = source.substring(with: NSRange(location: range.location - 1, length: 1))
            let after = source.substring(with: NSRange(location: NSMaxRange(range), length: 1))
            if (before == "(" && after == ")") || (before == "（" && after == "）") {
                range = NSRange(location: range.location - 1, length: range.length + 2)
            }
        }
        return replacing(range, in: text)
    }
    private func integer(_ text: String) -> Int? {
        if let value = Int(text) { return value }
        let digits: [Character: Int] = ["零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        if text.contains("十") {
            let parts = text.components(separatedBy: "十")
            guard parts.count == 2, parts.allSatisfy({ $0.count <= 1 }) else { return nil }
            let tens = parts[0].isEmpty ? 1 : digits[parts[0].first!] ?? -100
            let units = parts[1].isEmpty ? 0 : digits[parts[1].first!] ?? -100
            return tens * 10 + units
        }
        var result = 0
        for char in text { guard let value = digits[char] else { return nil }; result = result * 10 + value }
        return text.isEmpty ? nil : result
    }
    private func matches(_ pattern: String, _ text: String) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
    }
    private func capture(_ match: NSTextCheckingResult, _ group: Int, _ text: String) -> String {
        let range = match.range(at: group)
        return range.location == NSNotFound ? "" : (text as NSString).substring(with: range)
    }
    private func replacing(_ range: NSRange, in text: String) -> String {
        (text as NSString).replacingCharacters(in: range, with: String(repeating: " ", count: range.length))
    }

    /// Track original character ownership while expanding grammar tokens. Rewriting temporal
    /// syntax must not convert full-width product names, punctuation, emoji or combining marks.
    private struct ParsingSource {
        let original: String
        var text = ""
        var origins: [NSRange] = []

        init(_ input: String) {
            original = input
            for index in input.indices {
                let end = input.index(after: index)
                let range = NSRange(index..<end, in: input)
                let character = String(input[index])
                let normalized = character.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? character
                text += normalized
                origins.append(contentsOf: repeatElement(range, count: normalized.utf16.count))
            }
        }

        mutating func replace(_ pattern: String, with template: String) {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
                let replacement = regex.replacementString(for: match, in: text, offset: 0, template: template)
                let owned = origins[match.range.location..<NSMaxRange(match.range)]
                guard let first = owned.first, let last = owned.last else { continue }
                let originalRange = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
                text = (text as NSString).replacingCharacters(in: match.range, with: replacement)
                origins.replaceSubrange(match.range.location..<NSMaxRange(match.range),
                                        with: repeatElement(originalRange, count: replacement.utf16.count))
            }
        }

        func originalSubject(masked: String) -> String {
            var retained = IndexSet()
            let value = masked as NSString
            for index in origins.indices where !value.substring(with: NSRange(location: index, length: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let range = origins[index]
                retained.insert(integersIn: range.location..<NSMaxRange(range))
            }
            var result = ""
            for index in original.indices {
                let character = String(original[index])
                let range = NSRange(index..<original.index(after: index), in: original)
                if retained.contains(range.location) { result += character }
                else { result += " " }
            }
            return result
        }
    }
}
