import AppKit
import EventKit

public enum MemoCalendarAccess {
    case notRequested, denied, restricted, writeOnly, authorized

    @MainActor public static var current: Self {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .notDetermined: .notRequested
        case .denied: .denied
        case .restricted: .restricted
        case .writeOnly: .writeOnly
        case .fullAccess: .authorized
        @unknown default: .denied
        }
    }

    @MainActor static func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") else { return }
        NSWorkspace.shared.open(url)
    }
}
