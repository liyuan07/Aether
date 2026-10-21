import AppKit
import EventKit
import Foundation

@MainActor
protocol MemoCalendarSyncing {
    func sync(_ item: MemoItem, schedule: MemoSchedule) async throws
    func authorize() async throws
    func cancel(_ item: MemoItem, schedule: MemoSchedule?) async throws
    func pendingCompletions(liveIDs: Set<UUID>) throws -> [MemoItem]
    func finishCompletion(id: UUID) throws
}

extension MemoCalendarSyncing {
    func authorize() async throws {}
    func pendingCompletions(liveIDs: Set<UUID>) throws -> [MemoItem] { [] }
    func finishCompletion(id: UUID) throws {}
}

@MainActor
protocol MemoEventStore {
    func authorize() async throws
    func find(linkedIdentifier: String?, marker: URL, schedule: MemoSchedule) -> String?
    func remove(linkedIdentifier: String?, marker: URL, schedule: MemoSchedule?) throws
    func create(title: String, marker: URL, schedule: MemoSchedule) throws -> String
    func repairLegacyAllDay(identifier: String, title: String, marker: URL, schedule: MemoSchedule) throws
    func standardizeTitle(identifier: String, item: MemoItem, marker: URL, schedule: MemoSchedule) throws
}

extension MemoEventStore {
    func repairLegacyAllDay(identifier: String, title: String, marker: URL, schedule: MemoSchedule) throws {}
    func standardizeTitle(identifier: String, item: MemoItem, marker: URL, schedule: MemoSchedule) throws {}
}

enum MemoCalendarError: LocalizedError {
    case permission, noCalendar, linksUnreadable, linksWriteFailed, saveFailed, cancelFailed
    var errorDescription: String? {
        switch self {
        case .permission: "日历未授权"
        case .noCalendar: "没有可写日历"
        case .linksUnreadable: "日历关联读取失败"
        case .linksWriteFailed: "日历关联保存失败"
        case .saveFailed: "日历写入失败"
        case .cancelFailed: "日历取消失败"
        }
    }
}

@MainActor
private final class NativeMemoEventStore: MemoEventStore {
    private let store = EKEventStore()
    private var accessTask: Task<Bool, Never>?

    func authorize() async throws {
        let status = EKEventStore.authorizationStatus(for: .event)
        if status == .notDetermined || status == .writeOnly {
            if accessTask == nil {
                NSApplication.shared.activate(ignoringOtherApps: true)
                accessTask = Task { (try? await store.requestFullAccessToEvents()) == true }
            }
            let granted = await accessTask!.value
            accessTask = nil
            guard granted else { throw MemoCalendarError.permission }
        }
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { throw MemoCalendarError.permission }
    }

    func find(linkedIdentifier: String?, marker: URL, schedule: MemoSchedule) -> String? {
        if let linkedIdentifier, store.event(withIdentifier: linkedIdentifier)?.url == marker { return linkedIdentifier }
        let predicate = store.predicateForEvents(withStart: schedule.start.addingTimeInterval(-86400),
                                                end: schedule.end.addingTimeInterval(86400), calendars: nil)
        return store.events(matching: predicate).first { $0.url == marker }?.eventIdentifier
    }

    func remove(linkedIdentifier: String?, marker: URL, schedule: MemoSchedule?) throws {
        var event = linkedIdentifier.flatMap { store.event(withIdentifier: $0) }
        if event?.url != marker { event = nil }
        if event == nil, let schedule,
           let identifier = find(linkedIdentifier: nil, marker: marker, schedule: schedule) {
            event = store.event(withIdentifier: identifier)
        }
        guard let event else { return } // Already absent is a successful cancellation.
        guard event.url == marker, event.calendar.allowsContentModifications else { throw MemoCalendarError.cancelFailed }
        do { try store.remove(event, span: .thisEvent, commit: true) }
        catch { throw MemoCalendarError.cancelFailed }
    }

    func create(title: String, marker: URL, schedule: MemoSchedule) throws -> String {
        let calendar: EKCalendar
        if let preferred = store.defaultCalendarForNewEvents, preferred.allowsContentModifications {
            calendar = preferred
        } else if let writable = store.calendars(for: .event).first(where: { $0.allowsContentModifications }) {
            calendar = writable
        } else if let local = store.sources.first(where: { $0.sourceType == .local }) {
            calendar = EKCalendar(for: .event, eventStore: store)
            calendar.title = "Aether"
            calendar.source = local
            do { try store.saveCalendar(calendar, commit: true) }
            catch { throw MemoCalendarError.noCalendar }
        } else { throw MemoCalendarError.noCalendar }
        let event = EKEvent(eventStore: store)
        event.calendar = calendar
        event.title = title
        applyTiming(schedule, to: event)
        event.url = marker
        do {
            try store.save(event, span: .thisEvent)
            guard let identifier = event.eventIdentifier else { throw MemoCalendarError.saveFailed }
            return identifier
        } catch { throw MemoCalendarError.saveFailed }
    }

    private func applyTiming(_ schedule: MemoSchedule, to event: EKEvent) {
        let dates = MemoEventTiming.dates(for: schedule)
        // A timezone setter can turn an all-day event back into a timed event on macOS.
        // Set the floating timezone and all-day flag before assigning the final dates.
        event.timeZone = schedule.isAllDay ? nil : TimeZone(identifier: schedule.timeZone)
        event.isAllDay = schedule.isAllDay
        event.startDate = dates.start
        event.endDate = dates.end
    }

    func repairLegacyAllDay(identifier: String, title: String, marker: URL, schedule: MemoSchedule) throws {
        guard let event = store.event(withIdentifier: identifier), event.url == marker,
              event.calendar.allowsContentModifications,
              MemoEventTiming.isLegacyAllDay(schedule: schedule, actualStart: event.startDate, actualEnd: event.endDate,
                                             isAllDay: event.isAllDay, sameTitle: event.title == title,
                                             hasRecurrence: event.hasRecurrenceRules) else { return }
        applyTiming(schedule, to: event)
        do { try store.save(event, span: .thisEvent) }
        catch { throw MemoCalendarError.saveFailed }
    }

    func standardizeTitle(identifier: String, item: MemoItem, marker: URL, schedule: MemoSchedule) throws {
        guard let event = store.event(withIdentifier: identifier), event.url == marker,
              event.calendar.allowsContentModifications,
              MemoCalendarTitleUpdate.isEligible(item: item, schedule: schedule, actualTitle: event.title,
                                                  actualStart: event.startDate, actualEnd: event.endDate,
                                                  isAllDay: event.isAllDay, hasRecurrence: event.hasRecurrenceRules) else { return }
        event.title = item.title
        do { try store.save(event, span: .thisEvent) }
        catch { throw MemoCalendarError.saveFailed }
    }

}

/// The URL marker recovers a save interrupted before the local link commits.
/// Existing events preserve user edits; only equivalent titles and legacy all-day encoding are repaired.
@MainActor
final class MemoCalendar: MemoCalendarSyncing {
    private lazy var store: any MemoEventStore = injectedStore ?? NativeMemoEventStore()
    private let injectedStore: (any MemoEventStore)?
    private let file: URL
    private var cancelledIDs: Set<UUID> = []
    private struct Cancellation: Codable {
        var item: MemoItem
        var schedule: MemoSchedule?
    }
    private struct Links: Codable {
        var version = 1
        var events: [String: String] = [:]
        // Optional to decode existing version-1 association files without rewriting on read.
        var cancellations: [String: Cancellation]?
    }

    init(directory: URL, store: (any MemoEventStore)? = nil) {
        file = directory.appendingPathComponent("calendar-links.json")
        injectedStore = store
    }

    func authorize() async throws { try await store.authorize() }

    func sync(_ item: MemoItem, schedule: MemoSchedule) async throws {
        guard !cancelledIDs.contains(item.id), try readLinks().cancellations?[item.id.uuidString] == nil else { return }
        try await store.authorize()
        // Re-read after authorization: another queued memo may have committed while we awaited it.
        var links = try readLinks()
        guard !cancelledIDs.contains(item.id), links.cancellations?[item.id.uuidString] == nil else { return }
        let marker = URL(string: "aether://memo/\(item.id.uuidString)")!
        let linked = links.events[item.id.uuidString]
        let identifier: String
        if let existing = store.find(linkedIdentifier: linked, marker: marker, schedule: schedule) {
            try store.standardizeTitle(identifier: existing, item: item, marker: marker, schedule: schedule)
            if schedule.isAllDay {
                try store.repairLegacyAllDay(identifier: existing, title: item.title, marker: marker, schedule: schedule)
            }
            if linked == existing { return }
            identifier = existing
        } else {
            identifier = try store.create(title: item.title, marker: marker, schedule: schedule)
        }
        links.events[item.id.uuidString] = identifier
        try writeLinks(links)
    }

    func pendingCompletions(liveIDs: Set<UUID>) throws -> [MemoItem] {
        var links = try readLinks()
        var changed = false
        // Old versions removed the local memo but retained the association and event.
        for id in links.events.keys {
            guard let uuid = UUID(uuidString: id), !liveIDs.contains(uuid), links.cancellations?[id] == nil else { continue }
            let item = MemoItem(id: uuid, title: "", createdAt: Date(timeIntervalSince1970: 0))
            if links.cancellations == nil { links.cancellations = [:] }
            links.cancellations?[id] = Cancellation(item: item, schedule: nil)
            changed = true
        }
        if changed { try writeLinks(links) }
        return (links.cancellations ?? [:]).values.map(\.item)
    }

    func cancel(_ item: MemoItem, schedule: MemoSchedule?) async throws {
        var links = try readLinks()
        let id = item.id.uuidString
        if links.cancellations?[id] == nil {
            if links.cancellations == nil { links.cancellations = [:] }
            links.cancellations?[id] = Cancellation(item: item, schedule: schedule)
            try writeLinks(links) // Commit intent before awaiting authorization or touching Calendar.
        }
        // Also invalidate an older sync awaiting authorization, even after the outbox
        // has been cleared following a successful local completion.
        cancelledIDs.insert(item.id)
        let storedSchedule = links.cancellations?[id]?.schedule
        guard links.events[id] != nil || storedSchedule != nil else { return }
        try await store.authorize()
        links = try readLinks()
        try store.remove(linkedIdentifier: links.events[id], marker: URL(string: "aether://memo/\(id)")!,
                         schedule: storedSchedule)
        // Keep the intent until the local deletion commits. A retry cannot recreate the event.
    }

    func finishCompletion(id: UUID) throws {
        var links = try readLinks()
        links.events.removeValue(forKey: id.uuidString)
        links.cancellations?.removeValue(forKey: id.uuidString)
        if links.cancellations?.isEmpty == true { links.cancellations = nil }
        try writeLinks(links)
    }

    private func writeLinks(_ links: Links) throws {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(links).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch { throw MemoCalendarError.linksWriteFailed }
    }

    private func readLinks() throws -> Links {
        // Resource values also catch dangling symlinks, which fileExists would treat as absent.
        do {
            let values = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard values.isSymbolicLink != true, values.isRegularFile == true else { throw MemoCalendarError.linksUnreadable }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Links() }
        catch { throw MemoCalendarError.linksUnreadable }
        do {
            let links = try JSONDecoder().decode(Links.self, from: Data(contentsOf: file))
            guard links.version == 1 else { throw MemoCalendarError.linksUnreadable }
            return links
        } catch { throw MemoCalendarError.linksUnreadable }
    }
}

/// Title migration never creates another event or overwrites renamed, moved or recurring events.
enum MemoCalendarTitleUpdate {
    static func isEligible(item: MemoItem, schedule: MemoSchedule, actualTitle: String?,
                           actualStart: Date?, actualEnd: Date?, isAllDay: Bool, hasRecurrence: Bool) -> Bool {
        guard !hasRecurrence, let actualTitle, actualTitle != item.title,
              let actualStart, let actualEnd,
              MemoDateParser().standardizedTitle(actualTitle, schedule: schedule, relativeTo: item.createdAt,
                                                  requiringMatchingTiming: true) == item.title else { return false }
        let dates = MemoEventTiming.dates(for: schedule)
        let sameTiming = isAllDay == schedule.isAllDay &&
            abs(actualStart.timeIntervalSince(dates.start)) < 1 && abs(actualEnd.timeIntervalSince(dates.end)) < 1
        return sameTiming || MemoEventTiming.isLegacyAllDay(schedule: schedule, actualStart: actualStart,
                                                           actualEnd: actualEnd, isAllDay: isAllDay,
                                                           sameTitle: true, hasRecurrence: false)
    }
}

/// Calendar all-day events float with the viewer's timezone; retain their civil dates
/// even if a pending memo is synchronized after the user travels to another timezone.
enum MemoEventTiming {
    static func dates(for schedule: MemoSchedule, destination: TimeZone = .current) -> (start: Date, end: Date) {
        guard schedule.isAllDay else { return (schedule.start, schedule.end) }
        var source = Calendar(identifier: .gregorian)
        source.timeZone = TimeZone(identifier: schedule.timeZone) ?? destination
        var target = Calendar(identifier: .gregorian)
        target.timeZone = destination
        let start = target.date(from: source.dateComponents([.year, .month, .day], from: schedule.start)) ?? schedule.start
        let exclusiveEnd = target.date(from: source.dateComponents([.year, .month, .day], from: schedule.end)) ?? schedule.end
        // macOS EventKit treats an all-day end date as the last included civil day.
        return (start, exclusiveEnd.addingTimeInterval(-1))
    }

    static func isLegacyAllDay(schedule: MemoSchedule, actualStart: Date?, actualEnd: Date?,
                               isAllDay: Bool, sameTitle: Bool, hasRecurrence: Bool) -> Bool {
        guard schedule.isAllDay, sameTitle, !hasRecurrence,
              let actualStart, let actualEnd,
              abs(actualStart.timeIntervalSince(schedule.start)) < 1 else { return false }
        if !isAllDay {
            return (0...60).contains(schedule.end.timeIntervalSince(actualEnd))
        }
        // An earlier all-day writer passed the exclusive midnight boundary; macOS
        // included that next day. Match only those exact boundaries, not user edits.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: schedule.timeZone) ?? .current
        let extraDayEnd = calendar.date(byAdding: .day, value: 1, to: schedule.end)!.addingTimeInterval(-1)
        return abs(actualEnd.timeIntervalSince(schedule.end)) < 0.5 ||
            abs(actualEnd.timeIntervalSince(extraDayEnd)) < 0.5
    }
}
