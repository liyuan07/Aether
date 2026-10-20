import SwiftUI

/// The application owns presentation; this module owns local memo data and its compact page.
@MainActor public final class MemoModule {
    public static let shared = MemoModule()
    private var storedModel: MemoModel?
    private var model: MemoModel {
        if let storedModel { return storedModel }
        let created = MemoModel()
        storedModel = created
        return created
    }

    private init() {}

    public var calendarAccess: MemoCalendarAccess { .current }

    public func requestCalendarAccess() async {
        if calendarAccess == .denied || calendarAccess == .restricted {
            MemoCalendarAccess.openSettings()
        } else {
            await model.authorizeCalendar()
        }
    }

    public func synchronizeCalendarIfAuthorized() async {
        guard calendarAccess == .authorized else { return }
        await model.activate()
    }

    public func compactPanel() -> AnyView { AnyView(MemoWorkspaceView(model: model)) }
}
