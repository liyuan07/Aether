import AppKit
import SwiftUI
import SharedSupport

private final class ProfilePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
@MainActor public final class ProfileModule: NSObject, NSWindowDelegate {
    public static let shared = ProfileModule()
    public let store = ProfileStore()
    private var panel: NSPanel?
    private var tab: NSPanel?
    private var displayObserver: NSObjectProtocol?
    private var adjusting = false
    private override init() {
        super.init()
        displayObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.fitVisibleWindows() } }
    }
    public func settings() -> some View { ProfileWorkspaceView(store: store) }
    public func show() {
        tab?.orderOut(nil)
        if panel == nil {
            let window = ProfilePanel(contentRect: NSRect(x: 0, y: 0, width: 430, height: 680), styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
            window.title = "Aether · 求职资料"; window.contentView = NSHostingView(rootView: ProfileWorkspaceView(store: store, compact: true))
            configure(window, minimum: NSSize(width: 340, height: 340))
            window.center(); restoreFrame(window, key: "profile.panel.frame")
            panel = window
        }
        fit(panel); panel?.makeKeyAndOrderFront(nil)
    }
    public func setAssistantVisible(_ visible: Bool) {
        guard let panel else { return }
        panel.minSize = NSSize(width: visible ? 640 : 340, height: 340)
        if visible && panel.frame.width < 720 { var frame = panel.frame; frame.size.width = 720; panel.setFrame(frame, display: true); fit(panel) }
    }
    public func collapse() {
        guard let panel else { return }
        let screen = screen(for: panel) ?? NSScreen.main
        panel.orderOut(nil)
        if tab == nil {
            let window = ProfilePanel(contentRect: NSRect(x: 0, y: 0, width: 72, height: 112), styleMask: [.titled, .resizable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
            window.title = "资料"; window.isMovableByWindowBackground = true
            window.contentView = NSHostingView(rootView: Button { ProfileModule.shared.show() } label: { VStack(spacing: 6) { Image(systemName: "person.text.rectangle").font(.title2); Text("展开").font(.caption) }.frame(maxWidth: .infinity, maxHeight: .infinity) }.buttonStyle(.plain).padding(6).tint(.teal))
            configure(window, minimum: NSSize(width: 54, height: 64)); window.maxSize = NSSize(width: 220, height: 320)
            tab = window
            if !restoreFrame(window, key: "profile.tab.frame"), let screen {
                window.setFrameOrigin(NSPoint(x: screen.visibleFrame.maxX - window.frame.width, y: min(max(panel.frame.midY, screen.visibleFrame.minY), screen.visibleFrame.maxY - window.frame.height)))
            }
        }
        fit(tab); tab?.orderFrontRegardless()
    }
    @discardableResult private func restoreFrame(_ window: NSWindow, key: String) -> Bool {
        guard let raw = AppEnvironment.appDefaults.string(forKey: key) else { return false }
        let frame = NSRectFromString(raw)
        guard frame.width >= 40, frame.height >= 40, frame.width.isFinite, frame.height.isFinite, frame.origin.x.isFinite, frame.origin.y.isFinite, frame.width <= window.maxSize.width, frame.height <= window.maxSize.height else { return false }
        window.setFrame(frame, display: false); return true
    }
    private func saveFrame(_ window: NSWindow) {
        guard window === panel || window === tab else { return }
        AppEnvironment.appDefaults.set(NSStringFromRect(window.frame), forKey: window === panel ? "profile.panel.frame" : "profile.tab.frame")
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
    private func fitVisibleWindows() { if panel?.isVisible == true { fit(panel) }; if tab?.isVisible == true { fit(tab) } }
    public func windowDidMove(_ notification: Notification) { if !adjusting, let window = notification.object as? NSWindow { saveFrame(window) } }
    public func windowDidResize(_ notification: Notification) { if !adjusting, let window = notification.object as? NSWindow { saveFrame(window) } }
    public func windowShouldClose(_ sender: NSWindow) -> Bool { collapse(); return false }
}
