import AppKit
import SwiftUI
import SharedSupport
import ClipboardFeature
import ShortcutsFeature
import TimerFeature
import PromptFeature
import MemoFeature
import PortsFeature

typealias ControlCenterTab = ControlCenterDestination

@MainActor private final class ControlCenterNavigation: ObservableObject {
    @Published var tab: ControlCenterTab = .overview
    @Published var height: CGFloat = 520
    @Published var width: CGFloat = AetherLayout.panelWidth
    @Published var showing = false
    @Published var tabOrder: [ControlCenterTab]

    init(defaults: UserDefaults = AppEnvironment.controlCenterDefaults) {
        tabOrder = ControlCenterDestination.entryOrder(saved: defaults.stringArray(forKey: "controlCenterTabOrder") ?? [])
    }

    func move(_ tab: ControlCenterTab, before destination: ControlCenterTab) {
        tabOrder = ControlCenterDestination.moving(tab, before: destination, in: tabOrder)
        AppEnvironment.controlCenterDefaults.set(tabOrder.map(\.rawValue), forKey: "controlCenterTabOrder")
    }
}

@MainActor final class MenuBarController: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private let startup: StartupController
    private let navigation = ControlCenterNavigation()
    init(startup: StartupController) {
        self.startup = startup
        super.init()
        let button = item.button!
        button.image = NSImage(systemSymbolName: "square.3.layers.3d", accessibilityDescription: "Aether · 以太")
        button.image?.isTemplate = true
        button.toolTip = "Aether · 以太"
        button.setAccessibilityIdentifier("AetherStatusItem")
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        popover.behavior = .transient
        popover.delegate = self
        popover.animates = true
    }
    func show(tab: ControlCenterTab? = nil) {
        guard let button = item.button else { return }
        // A popover otherwise inherits the status item's appearance rather than the app override.
        popover.appearance = NSApp.appearance
        navigation.tab = .opening(explicit: tab)
        if startup.ready { ClipboardModule.shared.captureTarget(); ShortcutsModule.shared.captureTarget() }
        let height = min(520, (button.window?.screen?.visibleFrame.height ?? 700) - 50)
        let width = min(AetherLayout.panelWidth, (button.window?.screen?.visibleFrame.width ?? 348) - 24)
        navigation.height = max(1, height)
        navigation.width = width
        if popover.contentViewController == nil {
            popover.contentViewController = NSHostingController(rootView: ControlCenterView(startup: startup, navigation: navigation))
        }
        popover.contentSize = NSSize(width: width, height: navigation.height)
        if popover.isShown { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        navigation.showing = true
        PortsModule.shared.setSummaryVisible(startup.ready && navigation.tab == .overview)
    }
    func hide() { popover.performClose(nil); navigation.showing = false; PortsModule.shared.setSummaryVisible(false) }
    func popoverDidClose(_ notification: Notification) {
        navigation.showing = false
        PortsModule.shared.setSummaryVisible(false)
    }
    @objc private func clicked() {
        if NSApp.currentEvent?.type == .rightMouseUp { contextMenu() }
        else if popover.isShown { hide() } else { show() }
    }
    private func contextMenu() {
        hide()
        let menu = NSMenu()
        let groups: [[(String, Selector)]] = [
            [("打开首页", #selector(openCenter)), ("剪贴板", #selector(openClipboard)),
             ("快捷操作", #selector(openShortcuts)), ("备忘录", #selector(openMemo)), ("提示词优化", #selector(openPrompt)), ("求职资料", #selector(openProfile))],
            [("设置…", #selector(openSettings))],
            [("重新启动", #selector(restart)), ("退出 Aether", #selector(quit))]
        ]
        for (index, group) in groups.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for (title, action) in group {
                let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
                entry.target = self
                menu.addItem(entry)
            }
        }
        if let button = item.button { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height), in: button) }
    }
    @objc private func openCenter() { show() }
    @objc private func openClipboard() { show(tab: .clipboard) }
    @objc private func openShortcuts() { show(tab: .shortcuts) }
    @objc private func openMemo() { show(tab: .memo) }
    @objc private func openPrompt() { AppRouter.shared.send(.prompt) }
    @objc private func openProfile() { AppRouter.shared.send(.profile) }
    @objc private func openSettings() { AppRouter.shared.send(.settings(.general)) }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func restart() {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open \"$2\"", "aether-restart", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        do { try helper.run(); NSApp.terminate(nil) }
        catch { let alert = NSAlert(error: error); alert.runModal() }
    }
}

private struct ControlCenterView: View {
    @ObservedObject var startup: StartupController
    @ObservedObject var navigation: ControlCenterNavigation
    @State private var dragging: ControlCenterTab?

    var body: some View {
        VStack(spacing: 0) {
            if startup.ready {
                topNavigationBar
                Divider()
                switch navigation.tab {
                case .clipboard: ClipboardModule.shared.compactPanel()
                case .shortcuts: ShortcutsModule.shared.quickActions()
                case .memo: MemoModule.shared.compactPanel()
                case .prompt: PromptModule.shared.compactPanel()
                case .overview:
                    ScrollView {
                        VStack(spacing: 8) {
                            TimerModule.shared.overview(isVisible: navigation.showing)
                            PortsModule.shared.summary()
                            quickLaunchDock
                        }.padding(10)
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "tray.and.arrow.down").font(.title).foregroundStyle(.indigo)
                    Text("欢迎使用 Aether").font(.headline)
                    Text(startup.message).font(.caption).foregroundStyle(.secondary)
                    Button("继续迁移") { startup.prepare() }.buttonStyle(.borderedProminent).disabled(startup.importing)
                    if startup.importing { ProgressView().controlSize(.small) }
                }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .environment(\.panelBackAction, { navigation.tab = .overview })
        .font(.system(size: 12.5))
        .controlSize(.small)
        .frame(width: navigation.width, height: navigation.height)
        .tint(.indigo)
        .background(.regularMaterial)
        .onExitCommand { AppRouter.shared.send(.dismissPanels) }
        .onChange(of: navigation.tab) { _, tab in
            PortsModule.shared.setSummaryVisible(startup.ready && navigation.showing && tab == .overview)
        }
        .onChange(of: startup.ready) { _, ready in
            PortsModule.shared.setSummaryVisible(ready && navigation.showing && navigation.tab == .overview)
        }
    }

    private var topNavigationBar: some View {
        HStack(spacing: 4) {
            HStack(spacing: 2) {
                navTab(.overview, icon: "square.grid.2x2", label: "总览")
                ForEach(navigation.tabOrder) { tab in
                    navTab(tab, icon: tab.symbol, label: shortTitle(tab))
                        .onDrag {
                            dragging = tab
                            return NSItemProvider(object: tab.rawValue as NSString)
                        }
                        .onDrop(of: [.text], delegate: TabDropDelegate(destination: tab, navigation: navigation, dragging: $dragging))
                        .accessibilityIdentifier("control-center.tab.\(tab.rawValue)")
                }
            }
            .padding(2)
            .background(AetherTheme.subtleFill, in: RoundedRectangle(cornerRadius: AetherTheme.controlRadius + 1, style: .continuous))
            .accessibilityLabel("功能入口，可拖动调整顺序")

            Spacer(minLength: 2)

            AetherIconButton("person.text.rectangle", help: "求职资料悬浮窗") {
                AppRouter.shared.send(.profile)
            }
            AetherIconButton("gearshape", help: "设置") {
                AppRouter.shared.send(.settings(.general))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
    }

    private func navTab(_ target: ControlCenterTab, icon: String, label: String) -> some View {
        let active = navigation.tab == target
        return Button {
            withAnimation(.easeOut(duration: 0.14)) { navigation.tab = target }
        } label: {
            HStack(spacing: 3.5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: active ? .semibold : .regular))
                if active {
                    Text(label)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, active ? 7.5 : 6.5)
            .frame(height: 23)
            .foregroundStyle(active ? Color.accentColor : Color.secondary)
            .background(
                Group {
                    if active {
                        RoundedRectangle(cornerRadius: AetherTheme.pillRadius, style: .continuous)
                            .fill(AetherTheme.cardBackground)
                            .shadow(color: Color.black.opacity(0.08), radius: 1.5, y: 0.5)
                    }
                }
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(target == .overview ? "总览" : target.title)
        .accessibilityLabel(target == .overview ? "总览" : target.title)
    }

    private var quickLaunchDock: some View {
        HStack(spacing: 6) {
            dockButton(icon: "doc.on.clipboard", title: "完整剪贴板", shortcut: "⇧⌘J") {
                AppRouter.shared.send(.clipboard)
            }
            dockButton(icon: "person.text.rectangle", title: "求职悬浮窗", shortcut: nil) {
                AppRouter.shared.send(.profile)
            }
        }
    }

    private func dockButton(icon: String, title: String, shortcut: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.tint)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let shortcut {
                    AetherKeycap(shortcut)
                } else {
                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 32)
            .frame(maxWidth: .infinity)
            .background(AetherTheme.cardBackground, in: RoundedRectangle(cornerRadius: AetherTheme.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: AetherTheme.cardRadius, style: .continuous).strokeBorder(AetherTheme.cardBorder, lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func shortTitle(_ tab: ControlCenterTab) -> String {
        switch tab {
        case .overview: "总览"
        case .clipboard: "剪贴板"
        case .shortcuts: "快捷"
        case .memo: "备忘"
        case .prompt: "提示词"
        }
    }
}

private struct TabDropDelegate: DropDelegate {
    let destination: ControlCenterTab
    let navigation: ControlCenterNavigation
    @Binding var dragging: ControlCenterTab?

    func dropEntered(info: DropInfo) {
        guard let dragging else { return }
        navigation.move(dragging, before: destination)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}
