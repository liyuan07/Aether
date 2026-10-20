import AppKit
import EventKit
import Foundation

@MainActor
protocol MemoCalendarSyncing {
    func sync(_ item: MemoItem, schedule: MemoSchedule) async throws
    func authorize() async throws
}

extension MemoCalendarSyncing {
    func authorize() async throws {}
}

@MainActor
protocol MemoEventStore {
    func authorize() async throws
    func find(linkedIdentifier: String?, marker: URL, schedule: MemoSchedule) -> String?
    func create(title: String, marker: URL, schedule: MemoSchedule) throws -> String
}

enum MemoCalendarError: LocalizedError {
    case permission, noCalendar, linksUnreadable, linksWriteFailed, saveFailed
    var errorDescription: String? {
        switch self {
        case .permission: "日历未授权"
        case .noCalendar: "没有可写日历"
        case .linksUnreadable: "日历关联读取失败"
        case .linksWriteFailed: "日历关联保存失败"
        case .saveFailed: "日历写入失败"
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
        event.startDate = schedule.start
        event.endDate = schedule.end
        event.isAllDay = schedule.isAllDay
        event.timeZone = TimeZone(identifier: schedule.timeZone)
        event.url = marker
        do {
            try store.save(event, span: .thisEvent)
            guard let identifier = event.eventIdentifier else { throw MemoCalendarError.saveFailed }
            return identifier
        } catch { throw MemoCalendarError.saveFailed }
    }
}

/// The URL marker recovers a save interrupted before the local link commits.
/// Existing events are never overwritten after a user edits them in Calendar.
@MainActor
final class MemoCalendar: MemoCalendarSyncing {
    private lazy var store: any MemoEventStore = injectedStore ?? NativeMemoEventStore()
    private let injectedStore: (any MemoEventStore)?
    private let file: URL
    private struct Links: Codable {
        var version = 1
        var events: [String: String] = [:]
    }

    init(directory: URL, store: (any MemoEventStore)? = nil) {
        file = directory.appendingPathComponent("calendar-links.json")
        injectedStore = store
    }

    func authorize() async throws { try await store.authorize() }

    func sync(_ item: MemoItem, schedule: MemoSchedule) async throws {
        _ = try readLinks()
        try await store.authorize()
        // Re-read after authorization: another queued memo may have committed while we awaited it.
        var links = try readLinks()
        let marker = URL(string: "aether://memo/\(item.id.uuidString)")!
        let linked = links.events[item.id.uuidString]
        let identifier: String
        if let existing = store.find(linkedIdentifier: linked, marker: marker, schedule: schedule) {
            if linked == existing { return }
            identifier = existing
        } else {
            identifier = try store.create(title: item.title, marker: marker, schedule: schedule)
        }
        links.events[item.id.uuidString] = identifier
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
