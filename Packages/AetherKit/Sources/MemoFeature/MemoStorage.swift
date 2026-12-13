import RustCore
import CAetherCore
import Foundation

public enum MemoStorageError: LocalizedError {
    case unreadable, unsupportedVersion, writeFailed

    public var errorDescription: String? {
        switch self {
        case .unreadable: "无法读取备忘录，原文件已保留。请检查文件后重新打开 Aether。"
        case .unsupportedVersion: "备忘录来自较新版本，已停止写入以保留原数据。请更新 Aether。"
        case .writeFailed: "无法保存备忘录，请检查本机存储空间和文件权限。"
        }
    }
}

/// Rust owns data validation, mutation, atomic persistence and ordering.
/// Swift copies borrowed records into platform UUID/Date DTOs for the native view adapter.
public final class MemoStorage {
    private let lock = NSRecursiveLock()
    private let core: UnsafeMutableRawPointer?
    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
        core = directory.withUnsafeFileSystemRepresentation { aether_memo_create($0) }
    }
    deinit { aether_memo_destroy(core) }

    public func load() throws -> [MemoItem] {
        lock.lock(); defer { lock.unlock() }
        try check(aether_memo_load_records(core))
        return try records()
    }
    public func save(_ items: [MemoItem]) throws {
        lock.lock(); defer { lock.unlock() }
        let writer = aether_memo_writer_create()
        defer { aether_memo_writer_destroy(writer) }
        for item in items {
            try check(withRecord(item) { aether_memo_writer_append(writer, $0) })
        }
        try check(aether_memo_save_records(core, writer))
    }

    /// Keep the exact previous file before a title migration. A failed backup blocks the save.
    /// New backups never replace an earlier upgrade's recovery copy.
    func saveTitleMigration(_ items: [MemoItem]) throws {
        lock.lock(); defer { lock.unlock() }
        try check(aether_memo_load_records(core))
        let file = directory.appendingPathComponent("items.json")
        let backups = directory.appendingPathComponent("title-backups", isDirectory: true)
        do {
            let source = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard source.isSymbolicLink != true, source.isRegularFile == true else { throw MemoStorageError.writeFailed }
            try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let target = try backups.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard target.isSymbolicLink != true, target.isDirectory == true else { throw MemoStorageError.writeFailed }
            let copy = backups.appendingPathComponent("items-\(UUID().uuidString).json")
            try Data(contentsOf: file).write(to: copy, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
        } catch { throw MemoStorageError.writeFailed }
        try save(items)
    }
    func add(_ item: MemoItem) throws {
        lock.lock(); defer { lock.unlock() }
        try check(withRecord(item) { aether_memo_add_record(core, $0) })
    }
    func complete(id: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        try check(id.uuidString.withCString { aether_memo_complete(core, $0) })
    }
    func presentation(reloading: Bool = false) throws -> (items: [MemoItem], sorted: [MemoItem]) {
        lock.lock(); defer { lock.unlock() }
        if reloading { try check(aether_memo_load_records(core)) }
        let items = try records()
        var indices = Array(repeating: 0, count: items.count)
        let count = indices.withUnsafeMutableBufferPointer { aether_memo_order(core, $0.baseAddress, $0.count) }
        guard count == items.count else { throw MemoStorageError.unreadable }
        return (items, indices.map { items[$0] })
    }
    private func records() throws -> [MemoItem] {
        let count = aether_memo_count(core)
        var items: [MemoItem] = []
        items.reserveCapacity(count)
        for index in 0..<count {
            var view = AetherMemoView()
            guard aether_memo_record(core, index, &view) != 0,
                  let id = UUID(uuidString: RustBytes.string(from: view.id)) else { throw MemoStorageError.unreadable }
            let timeZone = RustBytes.string(from: view.calendar_time_zone)
            if view.has_calendar_timing != 0, TimeZone(identifier: timeZone) == nil {
                throw MemoStorageError.unreadable
            }
            items.append(MemoItem(id: id, title: RustBytes.string(from: view.title),
                deadline: view.has_deadline == 0 ? nil : Date(timeIntervalSince1970: view.deadline / 1000),
                createdAt: Date(timeIntervalSince1970: view.created_at / 1000),
                calendarTiming: view.has_calendar_timing == 0 ? nil : MemoCalendarTiming(
                    end: Date(timeIntervalSince1970: view.calendar_end / 1000), isAllDay: view.calendar_all_day != 0,
                    timeZone: timeZone)))
        }
        return items
    }
    private func withRecord<T>(_ item: MemoItem, body: (AetherMemoView) -> T) throws -> T {
        if let timing = item.calendarTiming, TimeZone(identifier: timing.timeZone) == nil {
            throw MemoStorageError.writeFailed
        }
        return RustBytes.withUTF8(item.id.uuidString) { id in
            RustBytes.withUTF8(item.title) { title in
                RustBytes.withUTF8(item.calendarTiming?.timeZone ?? "") { timeZone in
                    body(AetherMemoView(id: id, title: title,
                        created_at: item.createdAt.timeIntervalSince1970 * 1000,
                        deadline: (item.deadline?.timeIntervalSince1970 ?? 0) * 1000,
                        has_deadline: item.deadline == nil ? 0 : 1,
                        calendar_end: (item.calendarTiming?.end.timeIntervalSince1970 ?? 0) * 1000,
                        calendar_all_day: item.calendarTiming?.isAllDay == true ? 1 : 0,
                        has_calendar_timing: item.calendarTiming == nil ? 0 : 1,
                        calendar_time_zone: timeZone))
                }
            }
        }
    }
    private func check(_ status: UInt32) throws {
        switch status {
        case 0: return
        case 2: throw MemoStorageError.unreadable
        case 4: throw MemoStorageError.unsupportedVersion
        default: throw MemoStorageError.writeFailed
        }
    }
}
