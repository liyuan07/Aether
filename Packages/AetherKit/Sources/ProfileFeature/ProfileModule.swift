import AppKit
import SwiftUI
import SharedSupport

private final class ProfileHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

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
            window.title = "Aether · 求职资料"; window.contentView = ProfileHostingView(rootView: ProfileWorkspaceView(store: store, compact: true))
            configure(window, minimum: NSSize(width: 340, height: 340))
            window.center(); restoreFrame(window, key: "profile.panel.frame")
            panel = window
        }
        fit(panel); panel?.makeKeyAndOrderFront(nil)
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
            let window = ProfilePanel(contentRect: NSRect(x: 0, y: 0, width: 72, height: 112), styleMask: [.borderless, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
            window.title = "资料"; window.isMovableByWindowBackground = true; window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = true
            window.contentView = ProfileHostingView(rootView: ProfileTabView())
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
    public func windowShouldClose(_ sender: NSWindow) -> Bool { hide(); return false }
}

private struct ProfileTabView: View {
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ProfileWindowGrip(resize: false).frame(maxWidth: .infinity).frame(height: 18).help("拖动浮签")
                Button { ProfileModule.shared.hide() } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).frame(width: 20, height: 20).contentShape(Rectangle())
                }.buttonStyle(.plain).help("关闭资料浮窗").accessibilityLabel("关闭资料浮窗")
            }
            Button { ProfileModule.shared.show() } label: {
                VStack(spacing: 6) { Image(systemName: "person.text.rectangle").font(.title2); Text("展开").font(.caption) }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }.buttonStyle(.plain)
            HStack { Spacer(); ProfileWindowGrip(resize: true).frame(width: 18, height: 18).help("拖动调整大小") }
        }.contextMenu {
            Button("展开资料") { ProfileModule.shared.show() }
            Button("关闭资料浮窗") { ProfileModule.shared.hide() }
        }.padding(4).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)).overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.teal.opacity(0.25))).tint(.teal)
    }
}
private struct ProfileWindowGrip: NSViewRepresentable {
    let resize: Bool
    func makeNSView(context: Context) -> GripView { GripView(resize: resize) }
    func updateNSView(_ nsView: GripView, context: Context) {}
    final class GripView: NSView {
        let resize: Bool
        init(resize: Bool) { self.resize = resize; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.secondaryLabelColor.setStroke(); let path = NSBezierPath(); path.lineWidth = 2; path.lineCapStyle = .round
            if resize { path.move(to: NSPoint(x: bounds.maxX-10,y: 3)); path.line(to:NSPoint(x:bounds.maxX-3,y:10)); path.move(to:NSPoint(x:bounds.maxX-6,y:3)); path.line(to:NSPoint(x:bounds.maxX-3,y:6)) }
            else { path.move(to:NSPoint(x:bounds.midX-10,y:bounds.midY)); path.line(to:NSPoint(x:bounds.midX+10,y:bounds.midY)) }
            path.stroke()
        }
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if !resize { window.performDrag(with: event); return }
            let original = window.frame; let start = NSEvent.mouseLocation
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                if next.type == .leftMouseUp { break }
                let point = NSEvent.mouseLocation
                let width = min(max(original.width + point.x-start.x, window.minSize.width), window.maxSize.width)
                let height = min(max(original.height - (point.y-start.y), window.minSize.height), window.maxSize.height)
                window.setFrame(NSRect(x:original.minX,y:original.maxY-height,width:width,height:height),display:true)
            }
        }
    }
}
