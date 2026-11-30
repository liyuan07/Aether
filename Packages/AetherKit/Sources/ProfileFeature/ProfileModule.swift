import AppKit
import SwiftUI
import SharedSupport

private final class ProfileHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class ProfilePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
@MainActor public final class ProfileModule: NSObject, NSWindowDelegate {
    public static let shared = ProfileModule()
    public let store = ProfileStore()
    public var isVisible: Bool { panel?.isVisible == true }
    private var panel: NSPanel?
    private var displayObserver: NSObjectProtocol?
    private var adjusting = false
    private override init() {
        super.init()
        displayObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.fitVisibleWindows() } }
    }
    public func settings() -> some View { ProfileSettingsView(store: store) }
    public func show() {
        if panel == nil {
            let window = ProfilePanel(contentRect: NSRect(x: 0, y: 0, width: 430, height: 680), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "Aether · 求职资料"; window.contentView = ProfileHostingView(rootView: ProfileWorkspaceView(store: store, compact: true))
            configure(window, minimum: NSSize(width: 340, height: 340))
            window.center(); restoreFrame(window, key: "profile.panel.frame")
            panel = window
        }
        fit(panel); NSApp.activate(ignoringOtherApps: true); panel?.makeKeyAndOrderFront(nil)
    }
    public func hide() { panel?.orderOut(nil) }
    public func setAssistantVisible(_ visible: Bool) {
        guard let panel else { return }
        panel.minSize = NSSize(width: visible ? 640 : 340, height: 340)
        if visible && panel.frame.width < 720 { var frame = panel.frame; frame.size.width = 720; panel.setFrame(frame, display: true); fit(panel) }
    }
    @discardableResult private func restoreFrame(_ window: NSWindow, key: String) -> Bool {
        guard let raw = AppEnvironment.appDefaults.string(forKey: key) else { return false }
        let frame = NSRectFromString(raw)
        guard frame.width >= 40, frame.height >= 40, frame.width.isFinite, frame.height.isFinite, frame.origin.x.isFinite, frame.origin.y.isFinite, frame.width <= window.maxSize.width, frame.height <= window.maxSize.height else { return false }
        window.setFrame(frame, display: false); return true
    }
    private func saveFrame(_ window: NSWindow) {
        guard window === panel else { return }
        AppEnvironment.appDefaults.set(NSStringFromRect(window.frame), forKey: "profile.panel.frame")
    }
    private func configure(_ window: NSPanel, minimum: NSSize) {
        window.delegate = self; window.isReleasedWhenClosed = false; window.hidesOnDeactivate = false; window.isFloatingPanel = true
        window.level = .floating; window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; window.minSize = minimum
    }
    private func screen(for window: NSWindow) -> NSScreen? {
        NSScreen.screens.max { a,b in
            let x = a.visibleFrame.intersection(window.frame), y = b.visibleFrame.intersection(window.frame)
            return (x.isNull ? 0 : x.width*x.height) < (y.isNull ? 0 : y.width*y.height)
        }
    }
    private func fit(_ window: NSWindow?) {
        guard let window, let screen = screen(for: window) else { return }
        let frame = SettingsWindowGeometry.fitting(window.frame, in: screen.visibleFrame)
        if frame != window.frame { adjusting = true; window.setFrame(frame, display: true); adjusting = false }
    }
    private func fitVisibleWindows() { if panel?.isVisible == true { fit(panel) } }
    public func windowDidMove(_ notification: Notification) { if !adjusting, let window = notification.object as? NSWindow { saveFrame(window) } }
    public func windowDidResize(_ notification: Notification) { if !adjusting, let window = notification.object as? NSWindow { saveFrame(window) } }
    public func windowShouldClose(_ sender: NSWindow) -> Bool { hide(); return false }
}
