import Foundation
import SharedSupport

enum MemoSortMode: String, CaseIterable {
    case time, manual
    var title: String { self == .time ? "按时间" : "手动排序" }
}

@MainActor
final class MemoModel: ObservableObject {
    @Published var draftTitle = ""
    @Published var draftHasDeadline = false
    @Published var draftDeadline = Date()
    @Published private(set) var calendarMessage: String?
    @Published private(set) var syncingIDs: Set<UUID> = []
    @Published private(set) var completingIDs: Set<UUID> = []
    @Published private(set) var syncedIDs: Set<UUID> = []
    @Published private(set) var items: [MemoItem] = []
    @Published private(set) var storageMessage: String?
    @Published private(set) var sortedItems: [MemoItem] = []
    @Published private(set) var sortMode: MemoSortMode

    private let storage: MemoStorage
    private let calendarSync: (any MemoCalendarSyncing)?
    private let defaults: UserDefaults?
    private var synchronizing = false

    init(storage: MemoStorage? = nil, calendarSync: (any MemoCalendarSyncing)? = nil, defaults: UserDefaults? = nil) {
        // Injected storage never falls back to the user's calendar or preference domain.
        self.defaults = defaults ?? (storage == nil ? AppEnvironment.appDefaults : nil)
        self.sortMode = MemoSortMode(rawValue: self.defaults?.string(forKey: "memoSortMode") ?? "") ?? .time
        self.calendarSync = calendarSync ?? (storage == nil ? MemoCalendar(directory: AppEnvironment.directory("Memo")) : nil)
        self.storage = storage ?? MemoStorage(directory: AppEnvironment.directory("Memo"))
        reload()
    }

    func add(title: String, deadline: Date?) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let item = MemoItem(title: trimmed, deadline: deadline)
        guard persist({ try storage.add(resolved(item)) }) else { return false }
        queueSynchronization()
        return true
    }

    var draftResolution: MemoDateResolution {
        draftInterpretation().resolution
    }

    var draftPreviewTitle: String {
        draftInterpretation().title
    }

    private func draftInterpretation(relativeTo now: Date = Date()) -> MemoDateInterpretation {
        if draftHasDeadline {
            let schedule = MemoSchedule(start: draftDeadline, end: draftDeadline.addingTimeInterval(3600),
                                        isAllDay: false, explanation: "")
            return MemoDateInterpretation(
                resolution: .scheduled(schedule),
                title: MemoDateParser().standardizedTitle(draftTitle, schedule: schedule, relativeTo: now))
        }
        return MemoDateParser().interpret(draftTitle, relativeTo: now)
    }

    func schedule(for item: MemoItem) -> MemoSchedule? {
        if let start = item.deadline, let timing = item.calendarTiming {
            return MemoSchedule(start: start, end: timing.end, isAllDay: timing.isAllDay,
                                explanation: "", timeZone: timing.timeZone)
        }
        let parsed = MemoDateParser().parse(item.title, relativeTo: item.createdAt).schedule
        if let deadline = item.deadline {
            if let parsed, abs(parsed.start.timeIntervalSince(deadline)) < 1 { return parsed }
            return MemoSchedule(start: deadline, end: deadline.addingTimeInterval(3600), isAllDay: false, explanation: "")
        }
        return parsed
    }

    // Resolve legacy notes once, in one atomic save, before ordering or calendar writes.
    private func resolved(_ item: MemoItem) -> MemoItem {
        guard let schedule = schedule(for: item) else { return item }
        var result = item
        result.deadline = schedule.start
        result.calendarTiming = MemoCalendarTiming(end: schedule.end, isAllDay: schedule.isAllDay, timeZone: schedule.timeZone)
        result.title = MemoDateParser().standardizedTitle(item.title, schedule: schedule, relativeTo: item.createdAt)
        return result
    }

    func activate() async {
        reload()
        await synchronizePending()
    }

    func authorizeCalendar() async {
        guard let calendarSync else { return }
        do {
            try await calendarSync.authorize()
            calendarMessage = nil
            await synchronizePending()
        } catch { calendarMessage = (error as? MemoCalendarError)?.errorDescription ?? "日历授权失败" }
    }

    func synchronizePending() async {
        guard calendarSync != nil, !synchronizing, storageMessage == nil else { return }
        synchronizing = true
        defer { synchronizing = false }
        guard await retryCompletions() else { return }
        var attempted: Set<UUID> = []
        while let item = items.first(where: { !syncedIDs.contains($0.id) && !completingIDs.contains($0.id) && !attempted.contains($0.id) }) {
            attempted.insert(item.id)
            guard schedule(for: item) != nil else { continue }
            if !(await syncCalendar(item)) { break }
        }
    }

    @discardableResult
    func syncCalendar(_ item: MemoItem, schedule: MemoSchedule? = nil) async -> Bool {
        guard let calendarSync, let schedule = schedule ?? self.schedule(for: item),
              !syncingIDs.contains(item.id), !completingIDs.contains(item.id) else { return false }
        syncingIDs.insert(item.id)
        defer { syncingIDs.remove(item.id) }
        do {
            try await calendarSync.sync(item, schedule: schedule)
            if !completingIDs.contains(item.id), items.contains(where: { $0.id == item.id }) {
                syncedIDs.insert(item.id)
                calendarMessage = nil
            }
            return true
        } catch {
            calendarMessage = (error as? MemoCalendarError)?.errorDescription ?? "日历同步失败"
            return false
        }
    }

    @discardableResult
    func addDraft(relativeTo now: Date = Date()) -> Bool {
        guard !draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let interpretation = draftInterpretation(relativeTo: now)
        let schedule = interpretation.resolution.schedule
        let item = MemoItem(title: interpretation.title, deadline: schedule?.start, createdAt: now,
                            calendarTiming: schedule.map { MemoCalendarTiming(end: $0.end, isAllDay: $0.isAllDay, timeZone: $0.timeZone) })
        guard !item.title.isEmpty, persist({ try storage.add(item) }) else { return false }
        calendarMessage = nil
        queueSynchronization()
        draftTitle = ""
        draftHasDeadline = false
        return true
    }

    private func queueSynchronization() {
        guard calendarSync != nil else { return }
        Task { await synchronizePending() }
    }

    func setSortMode(_ mode: MemoSortMode) {
        sortMode = mode
        defaults?.set(mode.rawValue, forKey: "memoSortMode")
        refreshOrder()
    }

    func move(_ id: UUID, to target: UUID) {
        guard id != target, let source = sortedItems.firstIndex(where: { $0.id == id }),
              let destination = sortedItems.firstIndex(where: { $0.id == target }) else { return }
        var reordered = sortedItems
        let item = reordered.remove(at: source)
        reordered.insert(item, at: destination)
        if persist({ try storage.save(reordered) }) { setSortMode(.manual) }
    }

    func move(_ item: MemoItem, by offset: Int) {
        guard let index = sortedItems.firstIndex(where: { $0.id == item.id }),
              sortedItems.indices.contains(index + offset) else { return }
        var reordered = sortedItems
        reordered.swapAt(index, index + offset)
        if persist({ try storage.save(reordered) }) { setSortMode(.manual) }
    }

    func complete(_ item: MemoItem) {
        guard !completingIDs.contains(item.id) else { return }
        guard calendarSync != nil else {
            _ = persist { try storage.complete(id: item.id) }
            return
        }
        completingIDs.insert(item.id)
        Task { await commitCompletion(item) }
    }

    private func retryCompletions() async -> Bool {
        guard let calendarSync else { return true }
        do {
            let pending = try calendarSync.pendingCompletions(liveIDs: Set(items.map(\.id)))
            for item in pending where !completingIDs.contains(item.id) {
                completingIDs.insert(item.id)
                if !(await commitCompletion(item)) { return false }
            }
            return true
        } catch {
            calendarMessage = (error as? MemoCalendarError)?.errorDescription ?? "日历取消失败"
            return false
        }
    }

    @discardableResult
    private func commitCompletion(_ item: MemoItem) async -> Bool {
        defer { completingIDs.remove(item.id) }
        guard let calendarSync else { return false }
        do {
            try await calendarSync.cancel(item, schedule: schedule(for: item))
            if items.contains(where: { $0.id == item.id }) {
                guard persist({ try storage.complete(id: item.id) }) else { return false }
            }
            try calendarSync.finishCompletion(id: item.id)
            syncedIDs.remove(item.id)
            calendarMessage = nil
            return true
        } catch {
            calendarMessage = (error as? MemoCalendarError)?.errorDescription ?? "日历取消失败"
            return false
        }
    }

    func reload() {
        do {
            let snapshot = try storage.presentation(reloading: true)
            let updated = snapshot.items.map(resolved)
            let renamedIDs = Set(zip(snapshot.items, updated).filter { $0.0.title != $0.1.title }.map { $0.0.id })
            if !renamedIDs.isEmpty { try storage.saveTitleMigration(updated) }
            else if updated != snapshot.items { try storage.save(updated) }
            let presentation = try storage.presentation()
            items = presentation.items
            syncedIDs.subtract(renamedIDs)
            refreshOrder()
            storageMessage = nil
        } catch { storageMessage = error.localizedDescription }
    }

    private func refreshOrder() {
        // Rust owns deadline ordering; the backing array is the user's persistent manual order.
        sortedItems = sortMode == .manual ? items : ((try? storage.presentation().sorted) ?? items)
    }

    @discardableResult
    private func persist(_ mutation: () throws -> Void) -> Bool {
        do {
            try mutation()
            items = try storage.presentation().items
            refreshOrder()
            storageMessage = nil
            return true
        } catch {
            storageMessage = error.localizedDescription
            return false
        }
    }
}
