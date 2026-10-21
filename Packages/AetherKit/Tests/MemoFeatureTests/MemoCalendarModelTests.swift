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
        XCTAssertEqual(item.title, "10月22日上午11:00-12:00 合成面试")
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
        XCTAssertEqual(manual.title, "明天14点到16点 合成事项")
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
