import XCTest
@testable import MemoFeature

@MainActor
private final class FakeEventStore: MemoEventStore {
    var events: [URL: String] = [:]
    var created = 0
    var removeFailure = false
    var removed: [URL] = []
    var authorizationGate: CheckedContinuation<Void, Never>?
    var pauseAuthorization = false
    var authorized = 0
    var permissionDenied = false
    var repaired: [String] = []
    var standardized: [String] = []
    func standardizeTitle(identifier: String, item: MemoItem, marker: URL, schedule: MemoSchedule) throws {
        standardized.append(item.title)
    }
    func authorize() async throws {
        authorized += 1
        if pauseAuthorization { await withCheckedContinuation { authorizationGate = $0 } }
        await Task.yield()
        if permissionDenied { throw MemoCalendarError.permission }
    }
    func remove(linkedIdentifier: String?, marker: URL, schedule: MemoSchedule?) throws {
        if removeFailure { throw MemoCalendarError.cancelFailed }
        if events.removeValue(forKey: marker) != nil { removed.append(marker) }
    }
    func find(linkedIdentifier: String?, marker: URL, schedule: MemoSchedule) -> String? { events[marker] }
    func repairLegacyAllDay(identifier: String, title: String, marker: URL, schedule: MemoSchedule) throws {
        repaired.append(identifier)
    }
    func create(title: String, marker: URL, schedule: MemoSchedule) throws -> String {
        created += 1
        let identifier = UUID().uuidString
        events[marker] = identifier
        return identifier
    }
}

final class MemoCalendarTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private var schedule: MemoSchedule {
        MemoSchedule(start: Date(timeIntervalSince1970: 1_900_000_000), end: Date(timeIntervalSince1970: 1_900_003_600),
                     isAllDay: false, explanation: "合成说明")
    }

    @MainActor
    func testCancellationPersistsUntilLocalCommitAndNeverDeletesUnrelatedEvent() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FakeEventStore()
        let item = MemoItem(title: "合成取消事项", createdAt: schedule.start)
        let marker = URL(string: "aether://memo/\(item.id.uuidString)")!
        let unrelated = URL(string: "aether://memo/\(UUID().uuidString)")!
        store.events[unrelated] = "unrelated-event"
        let service = MemoCalendar(directory: dir, store: store)
        try await service.sync(item, schedule: schedule)
        try await service.cancel(item, schedule: schedule)
        let reopened = MemoCalendar(directory: dir, store: store)
        XCTAssertEqual(try reopened.pendingCompletions(liveIDs: [item.id]).map(\.id), [item.id])
        try await reopened.sync(item, schedule: schedule)
        try await reopened.cancel(item, schedule: schedule)
        XCTAssertEqual(store.created, 1)
        XCTAssertEqual(store.removed, [marker])
        XCTAssertNil(store.events[marker])
        XCTAssertNotNil(store.events[unrelated])
        try reopened.finishCompletion(id: item.id)
        XCTAssertTrue(try reopened.pendingCompletions(liveIDs: []).isEmpty)
    }

    @MainActor
    func testCancelFailureKeepsNoteAndDurableIntentThenRetriesAfterRestart() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FakeEventStore()
        let storage = MemoStorage(directory: dir)
        let item = MemoItem(title: "合成取消事项", deadline: schedule.start, createdAt: schedule.start)
        try storage.save([item])
        let service = MemoCalendar(directory: dir, store: store)
        let model = MemoModel(storage: storage, calendarSync: service)
        await model.activate()
        store.removeFailure = true
        model.complete(item)
        while model.completingIDs.contains(item.id) { await Task.yield() }
        XCTAssertEqual(model.items.count, 1)
        XCTAssertEqual(model.calendarMessage, "日历取消失败")
        XCTAssertEqual(store.events.count, 1)
        store.removeFailure = false
        let reopened = MemoModel(storage: MemoStorage(directory: dir), calendarSync: MemoCalendar(directory: dir, store: store))
        await reopened.activate()
        XCTAssertTrue(reopened.items.isEmpty)
        XCTAssertTrue(store.events.isEmpty)
        XCTAssertEqual(store.created, 1)
        XCTAssertTrue(try service.pendingCompletions(liveIDs: []).isEmpty)
    }

    @MainActor
    func testDeniedCalendarAccessRetainsCancellationForRetry() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FakeEventStore()
        let service = MemoCalendar(directory: dir, store: store)
        let item = MemoItem(title: "合成权限失败事项", createdAt: schedule.start)
        try await service.sync(item, schedule: schedule)
        store.permissionDenied = true
        do {
            try await service.cancel(item, schedule: schedule)
            XCTFail("Expected permission denial")
        } catch {
            XCTAssertEqual(store.events.count, 1)
            XCTAssertEqual(try service.pendingCompletions(liveIDs: [item.id]).count, 1)
        }
        store.permissionDenied = false
        try await service.cancel(item, schedule: schedule)
        try service.finishCompletion(id: item.id)
        XCTAssertTrue(store.events.isEmpty)
    }

    @MainActor
    func testLocalDeleteFailureCannotRecreateCancelledEventAfterRestart() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FakeEventStore()
        let storage = MemoStorage(directory: dir)
        let item = MemoItem(title: "合成取消事项", deadline: schedule.start, createdAt: schedule.start)
        try storage.save([item])
        let service = MemoCalendar(directory: dir, store: store)
        let model = MemoModel(storage: storage, calendarSync: service)
        await model.activate()
        let file = dir.appendingPathComponent("items.json")
        let original = try Data(contentsOf: file)
        let newer = Data("{\"schemaVersion\":999,\"payload\":[]}".utf8)
        try newer.write(to: file)
        model.complete(item)
        while model.completingIDs.contains(item.id) { await Task.yield() }
        XCTAssertEqual(model.items.count, 1)
        XCTAssertNotNil(model.storageMessage)
        XCTAssertTrue(store.events.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), newer)
        try await service.sync(item, schedule: schedule)
        XCTAssertEqual(store.created, 1)
        try original.write(to: file)
        let reopened = MemoModel(storage: MemoStorage(directory: dir), calendarSync: MemoCalendar(directory: dir, store: store))
        await reopened.activate()
        XCTAssertTrue(reopened.items.isEmpty)
        XCTAssertTrue(store.events.isEmpty)
        XCTAssertEqual(store.created, 1)
    }

    @MainActor
    func testCompletionDuringAuthorizationPreventsLateEventCreation() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FakeEventStore()
        let service = MemoCalendar(directory: dir, store: store)
        let item = MemoItem(title: "合成并发事项", createdAt: schedule.start)
        store.pauseAuthorization = true
        let syncing = Task { try await service.sync(item, schedule: schedule) }
        while store.authorizationGate == nil { await Task.yield() }
        store.pauseAuthorization = false
        try await service.cancel(item, schedule: schedule)
        try service.finishCompletion(id: item.id)
        store.authorizationGate?.resume()
        try await syncing.value
        XCTAssertEqual(store.created, 0)
        XCTAssertTrue(store.events.isEmpty)
    }

    @MainActor
    func testOldCompletedAssociationIsRemovedButLiveMemoIsPreserved() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FakeEventStore()
        let service = MemoCalendar(directory: dir, store: store)
        let live = MemoItem(title: "合成保留事项", createdAt: schedule.start)
        let completed = MemoItem(title: "合成历史完成事项", createdAt: schedule.start)
        try await service.sync(live, schedule: schedule)
        try await service.sync(completed, schedule: schedule)
        let pending = try service.pendingCompletions(liveIDs: [live.id])
        XCTAssertEqual(pending.map(\.id), [completed.id])
        try await service.cancel(pending[0], schedule: nil)
        try service.finishCompletion(id: completed.id)
        XCTAssertNotNil(store.events[URL(string: "aether://memo/\(live.id.uuidString)")!])
        XCTAssertNil(store.events[URL(string: "aether://memo/\(completed.id.uuidString)")!])
        XCTAssertTrue(try service.pendingCompletions(liveIDs: [live.id]).isEmpty)
    }

    @MainActor
    func testRetriesReopenAndMissingLinkRecoveryDoNotDuplicate() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FakeEventStore()
        let item = MemoItem(title: "合成事项")
        let service = MemoCalendar(directory: dir, store: store)
        try await service.sync(item, schedule: schedule)
        try await service.sync(item, schedule: schedule)
        try await MemoCalendar(directory: dir, store: store).sync(item, schedule: schedule)
        XCTAssertEqual(store.created, 1)
        // Simulate the event committing before the local association did.
        try FileManager.default.removeItem(at: dir.appendingPathComponent("calendar-links.json"))
        try await service.sync(item, schedule: schedule)
        XCTAssertEqual(store.created, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("calendar-links.json").path))
    }

    @MainActor
    func testExistingAllDayAssociationIsRepairedWithoutCreatingDuplicate() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FakeEventStore()
        let item = MemoItem(title: "合成全天事项")
        let marker = URL(string: "aether://memo/\(item.id.uuidString)")!
        store.events[marker] = "synthetic-existing-event"
        let day = MemoSchedule(start: schedule.start, end: schedule.end, isAllDay: true, explanation: "")
        let service = MemoCalendar(directory: dir, store: store)
        try await service.sync(item, schedule: day)
        try await service.sync(item, schedule: day)
        XCTAssertEqual(store.created, 0)
        XCTAssertEqual(store.repaired, ["synthetic-existing-event", "synthetic-existing-event"])
        XCTAssertEqual(store.standardized, [item.title, item.title])
    }

    func testTitleUpdateOnlyAcceptsEquivalentTitlesWithUnchangedTiming() throws {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        func date(_ day: Int, _ hour: Int) -> Date {
            local.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour))!
        }
        let schedule = MemoSchedule(start: date(24, 14), end: date(24, 16), isAllDay: false,
                                    explanation: "", timeZone: local.timeZone.identifier)
        let item = MemoItem(title: "10月24日(周六) 14:00-16:00 合成事项", deadline: schedule.start, createdAt: date(21, 10))
        func eligible(_ title: String, start: Date? = nil, end: Date? = nil, recurring: Bool = false) -> Bool {
            MemoCalendarTitleUpdate.isEligible(item: item, schedule: schedule, actualTitle: title,
                                               actualStart: start ?? schedule.start, actualEnd: end ?? schedule.end,
                                               isAllDay: false, hasRecurrence: recurring)
        }
        XCTAssertTrue(eligible("10月24日周六 14-16点 合成事项"))
        XCTAssertTrue(eligible("10月24日（周六）14:00-16:00 合成事项"))
        XCTAssertFalse(eligible(item.title))
        XCTAssertFalse(eligible("10月24日 14-16点 合成改名事项"))
        XCTAssertFalse(eligible("10月25日 14-16点 合成事项"))
        XCTAssertFalse(eligible("10月24日 15-16点 合成事项"))
        XCTAssertFalse(eligible("10月24日 14-16点 合成事项", start: date(25, 14)))
        XCTAssertFalse(eligible("10月24日 14-16点 合成事项", end: date(24, 17)))
        XCTAssertFalse(eligible("10月24日 14-16点 合成事项", recurring: true))
    }

    func testAllDayTitleUpdateAcceptsFloatingDatesAndLegacyTiming() {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let start = local.date(from: DateComponents(year: 2026, month: 10, day: 23))!
        let end = local.date(byAdding: .day, value: 1, to: start)!
        let reference = local.date(byAdding: .day, value: -2, to: start)!
        let schedule = MemoSchedule(start: start, end: end, isAllDay: true, explanation: "", timeZone: local.timeZone.identifier)
        let item = MemoItem(title: "10月23号(周五)截止 合成申请", deadline: start, createdAt: reference)
        let dates = MemoEventTiming.dates(for: schedule)
        XCTAssertTrue(MemoCalendarTitleUpdate.isEligible(item: item, schedule: schedule,
            actualTitle: "10月23号截止 合成申请", actualStart: dates.start, actualEnd: dates.end,
            isAllDay: true, hasRecurrence: false))
        XCTAssertTrue(MemoCalendarTitleUpdate.isEligible(item: item, schedule: schedule,
            actualTitle: "10月23号截止 合成申请", actualStart: start, actualEnd: end.addingTimeInterval(-60),
            isAllDay: false, hasRecurrence: false))
    }

    @MainActor
    func testConcurrentAuthorizationKeepsBothAssociations() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FakeEventStore()
        let service = MemoCalendar(directory: dir, store: store)
        async let first: Void = service.sync(MemoItem(title: "合成事项甲"), schedule: schedule)
        async let second: Void = service.sync(MemoItem(title: "合成事项乙"), schedule: schedule)
        _ = try await (first, second)
        struct Links: Decodable { let events: [String: String] }
        let links = try JSONDecoder().decode(Links.self, from: Data(contentsOf: dir.appendingPathComponent("calendar-links.json")))
        XCTAssertEqual(links.events.count, 2)
        XCTAssertEqual(store.created, 2)
    }

    @MainActor
    func testCorruptNewerAndSymlinkAssociationsStopBeforeCalendarAccess() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FakeEventStore()
        let service = MemoCalendar(directory: dir, store: store)
        let file = dir.appendingPathComponent("calendar-links.json")
        for text in ["{", "{\"version\":99,\"events\":{}}"] {
            let original = Data(text.utf8)
            try original.write(to: file)
            do { try await service.sync(MemoItem(title: "合成事项"), schedule: schedule); XCTFail("Expected failure") }
            catch { XCTAssertEqual(try Data(contentsOf: file), original) }
        }
        try FileManager.default.removeItem(at: file)
        let missing = dir.appendingPathComponent("absent")
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: missing)
        do { try await service.sync(MemoItem(title: "合成事项"), schedule: schedule); XCTFail("Expected failure") }
        catch { XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path)) }
        XCTAssertEqual(store.authorized, 0)
        XCTAssertEqual(store.created, 0)
    }

    @MainActor
    func testPermissionFailureDoesNotCreateAssociationOrEvent() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FakeEventStore()
        store.permissionDenied = true
        do { try await MemoCalendar(directory: dir, store: store).sync(MemoItem(title: "合成事项"), schedule: schedule); XCTFail("Expected denial") }
        catch { XCTAssertEqual(store.created, 0) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("calendar-links.json").path))
    }
}
