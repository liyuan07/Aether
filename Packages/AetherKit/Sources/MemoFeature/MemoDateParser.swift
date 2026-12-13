import Foundation
import CAetherCore
import RustCore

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

private struct RustMemoInterpretPayload: Decodable {
    let kind: String
    let reason: String
    let startMs: Int64
    let endMs: Int64
    let isAllDay: Bool
    let explanation: String
    let title: String
}

/// Deterministic local grammar owned by Rust; Foundation Calendar supplies exact IANA time-zone & DST resolution.
struct MemoDateParser {
    var calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = .current
        return value
    }()

    func parse(_ input: String, relativeTo now: Date = Date()) -> MemoDateResolution {
        interpret(input, relativeTo: now).resolution
    }

    func interpret(_ input: String, relativeTo now: Date = Date()) -> MemoDateInterpretation {
        var cal = calendar
        let nowLocal = Self.localDateTime(from: now, calendar: cal)
        let data: Data
        do {
            data = try Self.withTimeZoneCallbacks(&cal) { callbacks in
                try RustBytes.withUTF8(input) { bytes in
                    try RustBuffer.take(aether_memo_date_interpret(bytes, nowLocal, 0, callbacks))
                }
            }
            let decoded = try JSONDecoder().decode(RustMemoInterpretPayload.self, from: data)
            let resolution: MemoDateResolution
            switch decoded.kind {
            case "scheduled":
                resolution = .scheduled(MemoSchedule(
                    start: Date(timeIntervalSince1970: Double(decoded.startMs) / 1000.0),
                    end: Date(timeIntervalSince1970: Double(decoded.endMs) / 1000.0),
                    isAllDay: decoded.isAllDay,
                    explanation: decoded.explanation,
                    timeZone: calendar.timeZone.identifier
                ))
            case "needsReview":
                resolution = .needsReview(decoded.reason)
            default:
                resolution = .none
            }
            return MemoDateInterpretation(resolution: resolution, title: decoded.title)
        } catch {
            return MemoDateInterpretation(resolution: .none, title: input.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// Persisted timing is authoritative, including manual overrides and already-past events.
    /// Reuse the grammar only to identify the old temporal spans, never to move the event.
    func standardizedTitle(_ input: String, schedule: MemoSchedule, relativeTo reference: Date,
                           requiringMatchingTiming: Bool = false) -> String {
        var cal = calendar
        cal.timeZone = TimeZone(identifier: schedule.timeZone) ?? calendar.timeZone
        let refLocal = Self.localDateTime(from: reference, calendar: cal)
        let startMs = Int64((schedule.start.timeIntervalSince1970 * 1000.0).rounded())
        let endMs = Int64((schedule.end.timeIntervalSince1970 * 1000.0).rounded())
        do {
            let data = try Self.withTimeZoneCallbacks(&cal) { callbacks in
                try RustBytes.withUTF8(input) { bytes in
                    try RustBuffer.take(aether_memo_date_standardize(
                        bytes, startMs, endMs, schedule.isAllDay ? 1 : 0,
                        refLocal, requiringMatchingTiming ? 1 : 0, callbacks
                    ))
                }
            }
            return String(decoding: data, as: UTF8.self)
        } catch {
            return input
        }
    }

    private static func localDateTime(from date: Date, calendar: Calendar) -> AetherLocalDateTime {
        let comps = calendar.dateComponents([.year, .month, .day, .weekday, .hour, .minute, .second], from: date)
        return AetherLocalDateTime(
            year: Int32(comps.year ?? 0),
            month: Int32(comps.month ?? 0),
            day: Int32(comps.day ?? 0),
            weekday: Int32(comps.weekday ?? 0),
            hour: Int32(comps.hour ?? 0),
            minute: Int32(comps.minute ?? 0),
            second: Int32(comps.second ?? 0),
            unix_ms: Int64((date.timeIntervalSince1970 * 1000.0).rounded()),
            valid: 1
        )
    }

    private static func withTimeZoneCallbacks<T>(_ calendar: inout Calendar, _ body: (UnsafePointer<AetherTimeZoneCallbacks>) throws -> T) rethrows -> T {
        try withUnsafeMutablePointer(to: &calendar) { calPtr in
            var callbacks = AetherTimeZoneCallbacks(
                context: UnsafeMutableRawPointer(calPtr),
                local_to_unix: { ctx, year, month, day, hour, minute in
                    guard let ctx else { return AetherLocalDateTime() }
                    let cal = ctx.assumingMemoryBound(to: Calendar.self).pointee
                    guard let date = cal.date(from: DateComponents(
                        year: Int(year), month: Int(month), day: Int(day),
                        hour: Int(hour), minute: Int(minute), second: 0
                    )),
                    cal.component(.year, from: date) == Int(year),
                    cal.component(.month, from: date) == Int(month),
                    cal.component(.day, from: date) == Int(day),
                    cal.component(.hour, from: date) == Int(hour),
                    cal.component(.minute, from: date) == Int(minute) else {
                        return AetherLocalDateTime()
                    }
                    return MemoDateParser.localDateTime(from: date, calendar: cal)
                },
                unix_to_local: { ctx, unixMs in
                    guard let ctx else { return AetherLocalDateTime() }
                    let cal = ctx.assumingMemoryBound(to: Calendar.self).pointee
                    let date = Date(timeIntervalSince1970: Double(unixMs) / 1000.0)
                    return MemoDateParser.localDateTime(from: date, calendar: cal)
                }
            )
            return try withUnsafePointer(to: &callbacks, body)
        }
    }
}
