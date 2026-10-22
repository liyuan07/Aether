import XCTest
@testable import MemoFeature

@MainActor
private final class FakeMemoCalendar: MemoCalendarSyncing {
    var received: [(MemoItem, MemoSchedule)] = []
    var error: Error?
    var onSync: (() -> Void)?
    var cancelled: [UUID] = []
    func cancel(_ item: MemoItem, schedule: MemoSchedule?) async throws {
        cancelled.append(item.id)
    }
    func sync(_ item: MemoItem, schedule: MemoSchedule) async throws {
        received.append((item, schedule))
        onSync?()
        if let error { throw error }
    }
}

final class MemoCalendarModelTests: XCTestCase {
    @MainActor
    func testDurationPersistsAndSynchronizesExactMultiDayEnd() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let local = Calendar.current
        func date(_ day: Int, _ hour: Int) -> Date {
            local.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour))!
        }
        let calendar = FakeMemoCalendar()
        let storage = MemoStorage(directory: directory)
        let model = MemoModel(storage: storage, calendarSync: calendar)
        model.draftTitle = "今天下午五点 72小时 合成评测"
        XCTAssertTrue(model.addDraft(relativeTo: date(22, 18)))
        await model.synchronizePending()
        let item = try XCTUnwrap(model.items.first)
        XCTAssertEqual(item.title, "10月22日(周四) 17:00-10月25日(周日) 17:00 合成评测")
        XCTAssertEqual(item.deadline, date(22, 17))
        XCTAssertEqual(item.calendarTiming?.end, date(25, 17))
        XCTAssertEqual(item.calendarTiming?.isAllDay, false)
        let received = try XCTUnwrap(calendar.received.first)
        XCTAssertEqual(received.1.end, date(25, 17))
        XCTAssertEqual(received.1.end.timeIntervalSince(received.1.start), 72 * 3600)
        await model.activate()
        XCTAssertEqual(calendar.received.count, 1)
        let reopened = MemoModel(storage: MemoStorage(directory: directory))
        XCTAssertEqual(reopened.items.first, item)
    }

    @MainActor
    func testWithinDaysSavesAbsoluteDeadlineAndSyncsAllDayOnlyOnce() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let local = Calendar.current
        let reference = try XCTUnwrap(local.date(from: DateComponents(year: 2026, month: 10, day: 22, hour: 15)))
        let deadline = try XCTUnwrap(local.date(from: DateComponents(year: 2026, month: 10, day: 25)))
        let end = try XCTUnwrap(local.date(from: DateComponents(year: 2026, month: 10, day: 26)))
        let calendar = FakeMemoCalendar()
        let storage = MemoStorage(directory: directory)
        let model = MemoModel(storage: storage, calendarSync: calendar)
        model.draftTitle = "三天之内, 合成测评"
        XCTAssertTrue(model.addDraft(relativeTo: reference))
        await model.synchronizePending()
        let item = try XCTUnwrap(model.items.first)
        XCTAssertEqual(item.title, "10月25日(周日)截止 合成测评")
        XCTAssertEqual(item.deadline, deadline)
        XCTAssertEqual(item.calendarTiming?.end, end)
        XCTAssertEqual(item.calendarTiming?.isAllDay, true)
        XCTAssertEqual(calendar.received.count, 1)
        XCTAssertEqual(calendar.received.first?.0.title, item.title)
        XCTAssertEqual(calendar.received.first?.1.start, deadline)
        XCTAssertEqual(calendar.received.first?.1.end, end)
        XCTAssertEqual(calendar.received.first?.1.isAllDay, true)
        await model.activate()
        XCTAssertEqual(calendar.received.count, 1)
        let reopened = MemoModel(storage: MemoStorage(directory: directory))
        XCTAssertEqual(reopened.items.first, item)
        // Previously saved unrecognized notes are upgraded relative to their creation, not reopen time.
        let old = MemoItem(title: "三天之内, 合成旧测评", createdAt: reference)
        try storage.save([old])
        let upgraded = MemoModel(storage: MemoStorage(directory: directory))
        XCTAssertEqual(upgraded.items.first?.title, "10月25日(周日)截止 合成旧测评")
        XCTAssertEqual(upgraded.items.first?.deadline, deadline)
    }

    @MainActor
    func testExistingTitlesMigrateOnceWithBackupAndKeepStoredDatesAndIdentity() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var local = Calendar(identifier: .gregorian)
        local.timeZone = .current
        func date(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
            local.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!
        }
        func item(_ title: String, day: Int, hour: Int, endHour: Int, allDay: Bool = false) -> MemoItem {
            MemoItem(title: title, deadline: date(day, hour), createdAt: date(21, 10),
                     calendarTiming: MemoCalendarTiming(end: date(allDay ? day + 1 : day, endHour),
                                                       isAllDay: allDay, timeZone: local.timeZone.identifier))
        }
        let original = [item("10月22日（周四）14-16点 合成笔试", day: 22, hour: 14, endHour: 16),
                        item("10月23号截止 合成申请", day: 23, hour: 0, endHour: 0, allDay: true),
                        item("10月24日周六 14-16点 合成笔试", day: 24, hour: 14, endHour: 16),
                        item("10月27日 14点 合成面试", day: 27, hour: 14, endHour: 15),
                        MemoItem(title: "合成普通事项", createdAt: date(21))]
        let storage = MemoStorage(directory: directory)
        try storage.save(original)
        let file = directory.appendingPathComponent("items.json")
        let oldBytes = try Data(contentsOf: file)
        let calendar = FakeMemoCalendar()
        let model = MemoModel(storage: storage, calendarSync: calendar)
        XCTAssertEqual(model.items.map(\.title), ["10月22日(周四) 14:00-16:00 合成笔试",
                                                 "10月23号(周五)截止 合成申请",
                                                 "10月24日(周六) 14:00-16:00 合成笔试",
                                                 "10月27日(周二) 14:00-15:00 合成面试", "合成普通事项"])
        XCTAssertEqual(model.items.map(\.id), original.map(\.id))
        XCTAssertEqual(model.items.map(\.deadline), original.map(\.deadline))
        XCTAssertEqual(model.items.map(\.calendarTiming), original.map(\.calendarTiming))
        XCTAssertEqual(model.items.map(\.createdAt), original.map(\.createdAt))
        let backups = directory.appendingPathComponent("title-backups")
        let copies = try FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(copies.first)), oldBytes)
        let updatedBytes = try Data(contentsOf: file)
        await model.activate()
        await model.activate()
        XCTAssertEqual(calendar.received.count, 4)
        XCTAssertEqual(calendar.received.map { $0.0.title }, Array(model.items.prefix(4)).map(\.title))
        XCTAssertEqual(try Data(contentsOf: file), updatedBytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backups.path).count, 1)
        let reopened = MemoModel(storage: MemoStorage(directory: directory))
        XCTAssertEqual(reopened.items, model.items)
    }

    @MainActor
    func testFailedMigrationBackupPreservesOriginalAndDoesNotSynchronize() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = MemoStorage(directory: directory)
        let reference = Date(timeIntervalSince1970: 1_900_000_000)
        try storage.save([MemoItem(title: "明天14点 合成事项", createdAt: reference)])
        let file = directory.appendingPathComponent("items.json")
        let original = try Data(contentsOf: file)
        try Data("synthetic obstruction".utf8).write(to: directory.appendingPathComponent("title-backups"))
        let calendar = FakeMemoCalendar()
        let model = MemoModel(storage: storage, calendarSync: calendar)
        await model.activate()
        XCTAssertNotNil(model.storageMessage)
        XCTAssertTrue(calendar.received.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), original)
        let backups = directory.appendingPathComponent("title-backups")
        try FileManager.default.removeItem(at: backups)
        let outside = directory.appendingPathComponent("untouched")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: backups, withDestinationURL: outside)
        await model.activate()
        XCTAssertNotNil(model.storageMessage)
        XCTAssertTrue(calendar.received.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    @MainActor
    func testRewrittenDraftIsPersistedAndSentToCalendarWithTheSameTiming() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var local = Calendar(identifier: .gregorian)
        local.timeZone = .current
        let reference = try XCTUnwrap(local.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: 10)))
        let start = try XCTUnwrap(local.date(from: DateComponents(year: 2026, month: 10, day: 22, hour: 11)))
        let end = try XCTUnwrap(local.date(from: DateComponents(year: 2026, month: 10, day: 22, hour: 12)))
        let storage = MemoStorage(directory: directory)
        let calendar = FakeMemoCalendar()
        let model = MemoModel(storage: storage, calendarSync: calendar)
        model.draftTitle = "明天上午十一点到十二点, 合成面试"
        XCTAssertTrue(model.addDraft(relativeTo: reference))
        await model.synchronizePending()
        let item = try XCTUnwrap(model.items.first)
        XCTAssertEqual(item.title, "10月22日(周四) 11:00-12:00 合成面试")
        XCTAssertEqual(item.deadline, start)
        XCTAssertEqual(item.calendarTiming?.end, end)
        XCTAssertEqual(calendar.received.count, 1)
        XCTAssertEqual(calendar.received.first?.0.title, item.title)
        XCTAssertEqual(calendar.received.first?.1.start, start)
        XCTAssertEqual(calendar.received.first?.1.end, end)
        XCTAssertTrue(model.syncedIDs.contains(item.id))
        XCTAssertTrue(model.draftTitle.isEmpty)
        let reopened = MemoModel(storage: MemoStorage(directory: directory))
        XCTAssertEqual(reopened.items.first?.title, item.title)
        XCTAssertEqual(reopened.items.first?.calendarTiming, item.calendarTiming)
        await model.synchronizePending()
        XCTAssertEqual(calendar.received.count, 1)
    }

    @MainActor
    func testAddSavesBeforeSyncAndFailureCanBeRetriedWithoutLosingNote() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = MemoStorage(directory: directory)
        let calendar = FakeMemoCalendar()
        let model = MemoModel(storage: storage, calendarSync: calendar)
        calendar.error = MemoCalendarError.permission
        let called = expectation(description: "calendar called after local commit")
        calendar.onSync = {
            XCTAssertEqual(try? storage.load().count, 1)
            called.fulfill()
        }
        model.draftTitle = "明天14点到16点 合成事项"
        XCTAssertTrue(model.addDraft())
        await fulfillment(of: [called], timeout: 2)
        // Drain the model's task after the fake callback returns.
        while !model.syncingIDs.isEmpty { await Task.yield() }
        XCTAssertEqual(model.items.count, 1)
        XCTAssertEqual(calendar.received.count, 1)
        XCTAssertNotNil(model.calendarMessage)
        XCTAssertTrue(model.syncedIDs.isEmpty)
        calendar.onSync = nil
        calendar.error = nil
        let item = try XCTUnwrap(model.items.first)
        await model.syncCalendar(item)
        XCTAssertTrue(model.syncedIDs.contains(item.id))
        XCTAssertEqual(calendar.received.first?.1.start, calendar.received.last?.1.start)
        XCTAssertEqual(calendar.received.first?.1.end, calendar.received.last?.1.end)
        XCTAssertEqual(calendar.received.first?.1.isAllDay, calendar.received.last?.1.isAllDay)
        model.complete(item)
        model.complete(item)
        while model.completingIDs.contains(item.id) { await Task.yield() }
        XCTAssertEqual(calendar.cancelled, [item.id])
        XCTAssertTrue(try storage.load().isEmpty)
        XCTAssertEqual(calendar.received.count, 2, "Completion must not create another calendar event")
    }

    @MainActor
    func testInvalidDateDoesNotSyncAndManualOverrideTakesPriority() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let calendar = FakeMemoCalendar()
        let model = MemoModel(storage: MemoStorage(directory: directory), calendarSync: calendar)
        model.draftTitle = "2月30日 合成事项"
        XCTAssertTrue(model.addDraft())
        XCTAssertNil(model.items.last?.deadline)
        await model.synchronizePending()
        XCTAssertTrue(calendar.received.isEmpty)
        model.draftTitle = "2月30日 合成事项"
        model.draftHasDeadline = true
        model.draftDeadline = Date(timeIntervalSince1970: 1_900_000_000)
        XCTAssertEqual(model.draftResolution.schedule?.start, model.draftDeadline)
        XCTAssertTrue(model.addDraft())
        await model.synchronizePending()
        XCTAssertEqual(calendar.received.count, 1)
    }

    @MainActor
    func testManualOverrideAndAllDayKeepExactTimingAfterReopen() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = MemoStorage(directory: directory)
        let model = MemoModel(storage: storage)
        model.draftTitle = "明天14点到16点 合成事项"
        let parsed = try XCTUnwrap(model.draftResolution.schedule)
        model.draftHasDeadline = true
        model.draftDeadline = parsed.start
        XCTAssertTrue(model.addDraft())
        model.draftTitle = "明天 合成事项"
        let allDay = try XCTUnwrap(model.draftResolution.schedule)
        XCTAssertTrue(model.addDraft())
        let reopened = MemoModel(storage: MemoStorage(directory: directory))
        let manual = try XCTUnwrap(reopened.items.first)
        XCTAssertTrue(manual.title.contains("14:00-15:00 合成事项"))
        XCTAssertFalse(manual.title.contains("明天"))
        XCTAssertEqual(reopened.schedule(for: manual)?.end, parsed.start.addingTimeInterval(3600))
        let second = try XCTUnwrap(reopened.items.last)
        XCTAssertEqual(reopened.schedule(for: second)?.end, allDay.end)
        XCTAssertEqual(reopened.schedule(for: second)?.isAllDay, true)
        XCTAssertEqual(reopened.schedule(for: second)?.timeZone, allDay.timeZone)
    }

    @MainActor
    func testFailedLocalSaveNeverSchedulesEvent() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let original = Data("{\"schemaVersion\":999,\"payload\":[]}".utf8)
        let file = directory.appendingPathComponent("items.json")
        try original.write(to: file)
        let calendar = FakeMemoCalendar()
        let model = MemoModel(storage: MemoStorage(directory: directory), calendarSync: calendar)
        model.draftTitle = "明天14点 合成事项"
        XCTAssertFalse(model.addDraft())
        await Task.yield()
        XCTAssertTrue(calendar.received.isEmpty)
        XCTAssertFalse(model.draftTitle.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }
}
