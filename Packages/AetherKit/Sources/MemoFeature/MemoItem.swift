import Foundation

public struct MemoCalendarTiming: Codable, Equatable, Sendable {
    public var end: Date
    public var isAllDay: Bool
    public var timeZone: String

    public init(end: Date, isAllDay: Bool, timeZone: String) {
        self.end = end
        self.isAllDay = isAllDay
        self.timeZone = timeZone
    }
}

/// A local todo item with an optional deadline.
public struct MemoItem: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var deadline: Date?
    public var calendarTiming: MemoCalendarTiming?
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        deadline: Date? = nil,
        createdAt: Date = Date(),
        calendarTiming: MemoCalendarTiming? = nil
    ) {
        self.id = id
        self.title = title
        self.deadline = deadline
        self.createdAt = createdAt
        self.calendarTiming = calendarTiming
    }
}
