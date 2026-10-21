import XCTest
@testable import MemoFeature

@MainActor
private final class RecordingMemoCalendar: MemoCalendarSyncing {
    var ids: [UUID] = []
    var failure: Error?
    var cancelled: [UUID] = []
    func cancel(_ item: MemoItem, schedule: MemoSchedule?) async throws {
        cancelled.append(item.id)
    }
    func sync(_ item: MemoItem, schedule: MemoSchedule) async throws {
        if let failure { throw failure }
        ids.append(item.id)
    }
}

final class MemoOrderingTests: XCTestCase {
    @MainActor
    func testLegacyDatesBackfillSortAndAutomaticallySyncOnlyOnce() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = MemoStorage(directory: directory)
        let anchor = Date(timeIntervalSince1970: 1_900_000_000)
        let plain = MemoItem(title: "合成普通事项", createdAt: anchor)
        let later = MemoItem(title: "后天14点 合成事项", createdAt: anchor)
        let earlier = MemoItem(title: "明天9点 合成事项", createdAt: anchor)
        try storage.save([plain, later, earlier])
        let calendar = RecordingMemoCalendar()
        let model = MemoModel(storage: storage, calendarSync: calendar)
        XCTAssertEqual(model.sortedItems.map(\.id), [earlier.id, later.id, plain.id])
        XCTAssertEqual(model.items.map(\.id), [plain.id, later.id, earlier.id])
        XCTAssertNotNil(model.items[1].calendarTiming)
        XCTAssertNotNil(model.items[2].deadline)
        await model.activate()
        XCTAssertEqual(Set(calendar.ids), Set([earlier.id, later.id]))
        await model.activate()
        XCTAssertEqual(calendar.ids.count, 2)
        let persisted = try storage.load()
        XCTAssertEqual(persisted.map(\.title), model.items.map(\.title))
        XCTAssertEqual(persisted[0].title, plain.title)
        XCTAssertFalse(persisted[1].title.contains("后天"))
        XCTAssertTrue(persisted[2].title.contains("09:00-10:00 合成事项"))
        XCTAssertEqual(persisted.map(\.createdAt), [anchor, anchor, anchor])
        let reopened = MemoModel(storage: MemoStorage(directory: directory))
        XCTAssertEqual(reopened.sortedItems.map(\.id), model.sortedItems.map(\.id))
    }

    @MainActor
    func testDragOrderPersistsAndTimeSortDoesNotDestroyManualOrder() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let domain = "AetherMemoOrderTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: directory)
        }
        let storage = MemoStorage(directory: directory)
        let anchor = Date(timeIntervalSince1970: 1_900_000_000)
        let items = [MemoItem(title: "合成事项甲", deadline: anchor, createdAt: anchor),
                     MemoItem(title: "合成事项乙", deadline: anchor.addingTimeInterval(3600), createdAt: anchor),
                     MemoItem(title: "合成事项丙", deadline: anchor.addingTimeInterval(7200), createdAt: anchor)]
        try storage.save(items)
        let model = MemoModel(storage: storage, defaults: defaults)
        model.move(items[2].id, to: items[0].id)
        XCTAssertEqual(model.sortMode, .manual)
        let manualIDs = [items[2].id, items[0].id, items[1].id]
        XCTAssertEqual(model.sortedItems.map(\.id), manualIDs)
        let reopened = MemoModel(storage: MemoStorage(directory: directory), defaults: defaults)
        XCTAssertEqual(reopened.sortMode, .manual)
        XCTAssertEqual(reopened.sortedItems.map(\.id), manualIDs)
        reopened.setSortMode(.time)
        XCTAssertEqual(reopened.sortedItems.map(\.id), items.map(\.id))
        reopened.setSortMode(.manual)
        XCTAssertEqual(reopened.sortedItems.map(\.id), manualIDs)
        reopened.move(items[1], by: -1)
        XCTAssertEqual(reopened.sortedItems.map(\.id), [items[2].id, items[1].id, items[0].id])
        reopened.move(items[2].id, to: items[0].id)
        XCTAssertEqual(reopened.sortedItems.map(\.id), [items[1].id, items[0].id, items[2].id])
        reopened.move(items[2].id, to: items[1].id)
        reopened.complete(items[1])
        XCTAssertEqual(reopened.sortedItems.map(\.id), [items[2].id, items[0].id])
    }

    @MainActor
    func testPermissionFailureStopsBatchAndRetryProcessesAllPending() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = MemoStorage(directory: directory)
        let anchor = Date(timeIntervalSince1970: 1_900_000_000)
        try storage.save([MemoItem(title: "合成事项甲", deadline: anchor, createdAt: anchor),
                          MemoItem(title: "合成事项乙", deadline: anchor, createdAt: anchor)])
        let calendar = RecordingMemoCalendar()
        calendar.failure = MemoCalendarError.permission
        let model = MemoModel(storage: storage, calendarSync: calendar)
        await model.activate()
        XCTAssertEqual(model.calendarMessage, "日历未授权")
        XCTAssertTrue(model.syncedIDs.isEmpty)
        calendar.failure = nil
        await model.authorizeCalendar()
        XCTAssertEqual(calendar.ids.count, 2)
        XCTAssertNil(model.calendarMessage)
    }

    @MainActor
    func testFailedReorderPreservesModeAndVisibleOrder() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = MemoStorage(directory: directory)
        try storage.save([MemoItem(title: "合成事项甲"), MemoItem(title: "合成事项乙")])
        let model = MemoModel(storage: storage)
        let ids = model.sortedItems.map(\.id)
        let original = Data("{\"schemaVersion\":999,\"payload\":[]}".utf8)
        let file = directory.appendingPathComponent("items.json")
        try original.write(to: file)
        model.move(ids[1], to: ids[0])
        XCTAssertEqual(model.sortedItems.map(\.id), ids)
        XCTAssertEqual(model.sortMode, .time)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }
}
