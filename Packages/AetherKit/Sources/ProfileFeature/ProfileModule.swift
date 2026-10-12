import AppKit
import SwiftUI
import SharedSupport

private final class ProfileHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class ProfilePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { !styleMask.contains(.nonactivatingPanel) }
}
@MainActor public final class ProfileModule: NSObject, NSWindowDelegate {
    public static let shared = ProfileModule()
    public let store = ProfileStore()
    public var isVisible: Bool { panel?.isVisible == true }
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
        let edgeScreen = tab?.isVisible == true ? tab.flatMap { screen(for: $0) } : nil
        let edgeY = tab?.frame.midY
        tab?.orderOut(nil)
        if panel == nil {
            let window = ProfilePanel(contentRect: NSRect(x: 0, y: 0, width: 430, height: 680), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "Aether · 求职资料"; window.contentView = ProfileHostingView(rootView: ProfileWorkspaceView(store: store, compact: true))
            configure(window, minimum: NSSize(width: 340, height: 340))
            window.center(); restoreFrame(window, key: "profile.panel.frame")
            panel = window
        }
        if let panel, let edgeScreen, let edgeY {
            var frame = panel.frame
            frame.origin = NSPoint(x: edgeScreen.visibleFrame.maxX-frame.width, y: edgeY-frame.height/2)
            panel.setFrame(SettingsWindowGeometry.fitting(frame, in: edgeScreen.visibleFrame), display: true)
        }
        fit(panel); NSApp.activate(ignoringOtherApps: true); panel?.makeKeyAndOrderFront(nil)
    }
    public func hide() { panel?.orderOut(nil); tab?.orderOut(nil) }
    public func setAssistantVisible(_ visible: Bool) {
        guard let panel else { return }
        panel.minSize = NSSize(width: visible ? 640 : 340, height: 340)
        if visible && panel.frame.width < 720 { var frame = panel.frame; frame.size.width = 720; panel.setFrame(frame, display: true); fit(panel) }
    }
    public func collapse() {
        guard let panel else { return }
        let screen = screen(for: panel) ?? NSScreen.main
        // End editing/key focus before hiding a nonactivating floating panel.
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        if tab == nil {
            let window = ProfilePanel(contentRect: NSRect(x: 0, y: 0, width: 12, height: 76), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.title = "资料边缘条"; window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = false
            window.contentView = ProfileEdgeTabView()
            configure(window, minimum: NSSize(width: 8, height: 40)); window.maxSize = NSSize(width: 24, height: 180)
            window.setContentSize(NSSize(width: 12, height: 76))
            tab = window
            if let saved = AppEnvironment.appDefaults.string(forKey: "profile.edge.frame") {
                let old = NSRectFromString(saved)
                if old.height.isFinite && old.height >= 40 && old.height <= 180 && old.origin.y.isFinite {
                    window.setFrame(NSRect(x: 0, y: old.minY, width: 12, height: old.height), display: false)
                }
            } else { window.setFrameOrigin(NSPoint(x: 0, y: panel.frame.midY-window.frame.height/2)) }
        }
        if let tab, let screen { dock(tab, on: screen) }
        tab?.orderFrontRegardless()
    }
    private func dock(_ window: NSWindow, on screen: NSScreen) {
        var frame = window.frame
        frame.origin.x = screen.frame.maxX-frame.width
        frame.origin.y = min(max(frame.minY, screen.visibleFrame.minY), screen.visibleFrame.maxY-frame.height)
        adjusting = true; window.setFrame(frame, display: true); adjusting = false
        saveFrame(window)
    }
    fileprivate func moveEdge(to point: NSPoint, offset: CGFloat) {
        guard let tab, let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? screen(for: tab) else { return }
        var frame = tab.frame; frame.origin.y = point.y-offset; tab.setFrame(frame, display: true); dock(tab, on: screen)
    }
    fileprivate func resizeEdge(_ height: CGFloat) {
        guard let tab, let screen = screen(for: tab) else { return }
        var frame = tab.frame; frame.size.height = min(max(height, 40), 180); tab.setFrame(frame, display: true); dock(tab, on: screen)
    }
    @objc fileprivate func shorterEdge() { if let tab { resizeEdge(tab.frame.height-16) } }
    @objc fileprivate func longerEdge() { if let tab { resizeEdge(tab.frame.height+16) } }
    @objc fileprivate func closeEdge() { hide() }
    @discardableResult private func restoreFrame(_ window: NSWindow, key: String) -> Bool {
        guard let raw = AppEnvironment.appDefaults.string(forKey: key) else { return false }
        let frame = NSRectFromString(raw)
        guard frame.width >= 40, frame.height >= 40, frame.width.isFinite, frame.height.isFinite, frame.origin.x.isFinite, frame.origin.y.isFinite, frame.width <= window.maxSize.width, frame.height <= window.maxSize.height else { return false }
        window.setFrame(frame, display: false); return true
    }
    private func saveFrame(_ window: NSWindow) {
        guard window === panel || window === tab else { return }
        AppEnvironment.appDefaults.set(NSStringFromRect(window.frame), forKey: window === panel ? "profile.panel.frame" : "profile.edge.frame")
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
    private func fitVisibleWindows() { if panel?.isVisible == true { fit(panel) }; if let tab, tab.isVisible, let screen = screen(for: tab) { dock(tab, on: screen) } }
    public func windowDidMove(_ notification: Notification) { if !adjusting, let window = notification.object as? NSWindow { saveFrame(window) } }
    public func windowDidResize(_ notification: Notification) { if !adjusting, let window = notification.object as? NSWindow { saveFrame(window) } }
    public func windowShouldClose(_ sender: NSWindow) -> Bool { hide(); return false }
}

private final class ProfileEdgeTabView: NSView {
    private var startPoint = NSPoint.zero
    private var offset: CGFloat = 0
    private var initialHeight: CGFloat = 76
    private var dragged = false
    private let gradient = CAGradientLayer()
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        gradient.colors = [NSColor.systemPink.withAlphaComponent(0.9).cgColor, NSColor(red: 0.98, green: 0.58, blue: 0.8, alpha: 0.92).cgColor]
        gradient.startPoint = CGPoint(x: 0, y: 1); gradient.endPoint = CGPoint(x: 1, y: 0)
        gradient.cornerRadius = 5; gradient.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        layer?.addSublayer(gradient)
        setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel("展开求职资料")
        toolTip = "单击展开；拖动调整位置；按住 Option 拖动调整长度；右键关闭"
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layout() { super.layout(); gradient.frame = bounds }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func accessibilityPerformPress() -> Bool { ProfileModule.shared.show(); return true }
    override func mouseDown(with event: NSEvent) {
        startPoint = NSEvent.mouseLocation; offset = startPoint.y-(window?.frame.minY ?? startPoint.y)
        initialHeight = window?.frame.height ?? 76; dragged = false
    }
    override func mouseDragged(with event: NSEvent) {
        let point = NSEvent.mouseLocation
        guard hypot(point.x-startPoint.x, point.y-startPoint.y) >= 4 else { return }
        dragged = true
        if event.modifierFlags.contains(.option) { ProfileModule.shared.resizeEdge(initialHeight + startPoint.y-point.y) }
        else { ProfileModule.shared.moveEdge(to: point, offset: offset) }
    }
    override func mouseUp(with event: NSEvent) { if !dragged { ProfileModule.shared.show() } }
    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        for (title, action) in [("缩短边缘条", #selector(ProfileModule.shorterEdge)), ("加长边缘条", #selector(ProfileModule.longerEdge)), ("关闭资料浮窗", #selector(ProfileModule.closeEdge))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: ""); item.target = ProfileModule.shared; menu.addItem(item)
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}
