import XCTest
@testable import MemoFeature

@MainActor
private final class FakeEventStore: MemoEventStore {
    var events: [URL: String] = [:]
    var created = 0
    var authorized = 0
    var permissionDenied = false
    var repaired: [String] = []
    func authorize() async throws {
        authorized += 1
        await Task.yield()
        if permissionDenied { throw MemoCalendarError.permission }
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
