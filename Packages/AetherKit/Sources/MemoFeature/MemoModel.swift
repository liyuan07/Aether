import Foundation
import SharedSupport

@MainActor
final class MemoModel: ObservableObject {
    // A draft belongs to the workspace, not to a transient popover view.
    @Published var draftTitle = ""
    @Published var draftHasDeadline = false
    @Published var draftDeadline = Date()
    @Published var draftSyncCalendar = true
    @Published private(set) var calendarMessage: String?
    @Published private(set) var syncingIDs: Set<UUID> = []
    @Published private(set) var syncedIDs: Set<UUID> = []
    @Published private(set) var items: [MemoItem] = []
    @Published private(set) var storageMessage: String?

    @Published private(set) var sortedItems: [MemoItem] = []

    private let storage: MemoStorage
    private let calendarSync: (any MemoCalendarSyncing)?

    init(storage: MemoStorage? = nil, calendarSync: (any MemoCalendarSyncing)? = nil) {
        self.calendarSync = calendarSync ?? (storage == nil ? MemoCalendar(directory: AppEnvironment.directory("Memo")) : nil)
        self.storage = storage ?? MemoStorage(directory: AppEnvironment.directory("Memo"))
        reload()
    }

    func add(title: String, deadline: Date?) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return persist { try storage.add(MemoItem(title: trimmed, deadline: deadline)) }
    }

    var draftResolution: MemoDateResolution {
        if draftHasDeadline {
            return .scheduled(MemoSchedule(start: draftDeadline, end: draftDeadline.addingTimeInterval(3600),
                                           isAllDay: false, explanation: "使用手动设置的时间，默认一小时"))
        }
        return MemoDateParser().parse(draftTitle)
    }

    func schedule(for item: MemoItem) -> MemoSchedule? {
        if let start = item.deadline, let timing = item.calendarTiming {
            return MemoSchedule(start: start, end: timing.end, isAllDay: timing.isAllDay,
                                explanation: "使用添加时保存的日程时间", timeZone: timing.timeZone)
        }
        let parsed = MemoDateParser().parse(item.title, relativeTo: item.createdAt).schedule
        if let deadline = item.deadline {
            if let parsed, abs(parsed.start.timeIntervalSince(deadline)) < 1 { return parsed }
            return MemoSchedule(start: deadline, end: deadline.addingTimeInterval(3600), isAllDay: false,
                                explanation: "使用已设置的截止时间，默认一小时")
        }
        return parsed
    }

    func syncCalendar(_ item: MemoItem, schedule: MemoSchedule? = nil) async {
        guard let calendarSync, let schedule = schedule ?? self.schedule(for: item),
              !syncingIDs.contains(item.id) else { return }
        syncingIDs.insert(item.id)
        defer { syncingIDs.remove(item.id) }
        do {
            try await calendarSync.sync(item, schedule: schedule)
            syncedIDs.insert(item.id)
            calendarMessage = "已联动系统日历。完成备忘录后，日历中的日程仍保留。"
        } catch {
            // Do not display EventKit's raw errors, which may include private calendar data.
            calendarMessage = (error as? MemoCalendarError)?.errorDescription ?? "日历联动失败，备忘录已保存在本机，请重试。"
        }
    }

    @discardableResult
    func addDraft() -> Bool {
        let schedule = draftResolution.schedule
        let item = MemoItem(title: draftTitle.trimmingCharacters(in: .whitespacesAndNewlines), deadline: schedule?.start,
                            calendarTiming: schedule.map { MemoCalendarTiming(end: $0.end, isAllDay: $0.isAllDay, timeZone: $0.timeZone) })
        guard !item.title.isEmpty, persist({ try storage.add(item) }) else { return false }
        calendarMessage = nil
        if draftSyncCalendar, let schedule, calendarSync != nil {
            Task { await syncCalendar(item, schedule: schedule) }
        }
        draftTitle = ""
        draftHasDeadline = false
        return true
    }

    /// A checked item is complete, so it is removed instead of retaining finished personal notes.
    func complete(_ item: MemoItem) {
        _ = persist { try storage.complete(id: item.id) }
    }

    func reload() {
        do {
            let snapshot = try storage.presentation(reloading: true)
            items = snapshot.items
            sortedItems = snapshot.sorted
            storageMessage = nil
        } catch {
            storageMessage = error.localizedDescription
        }
    }

    @discardableResult
    private func persist(_ mutation: () throws -> Void) -> Bool {
        do {
            try mutation()
            let snapshot = try storage.presentation()
            items = snapshot.items
            sortedItems = snapshot.sorted
            storageMessage = nil
            return true
        } catch {
            storageMessage = error.localizedDescription
            return false
        }
    }
}
