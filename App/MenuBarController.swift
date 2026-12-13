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
    var body: some View {
        VStack(spacing: 0) {
            if startup.ready {
                topStrip
                Divider()
                switch navigation.tab {
                case .clipboard: ClipboardModule.shared.compactPanel()
                case .shortcuts: ShortcutsModule.shared.quickActions()
                case .memo: MemoModule.shared.compactPanel()
                case .prompt: PromptModule.shared.compactPanel()
                case .overview:
                    ScrollView {
                        VStack(spacing: 8) {
                            ControlCenterEntries(navigation: navigation)
                            TimerModule.shared.overview(isVisible: navigation.showing)
                            PortsModule.shared.summary()
                        }.padding(8)
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "tray.and.arrow.down").font(.title).foregroundStyle(.indigo)
                    Text("欢迎使用 Aether").font(.headline)
                    Text(startup.message).font(.caption).foregroundStyle(.secondary)
                    Button("继续迁移") { startup.prepare() }.disabled(startup.importing)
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

    private var topStrip: some View {
        HStack(spacing: 3) {
            stripButton(.overview, icon: "square.grid.2x2", label: "首页")
            ForEach(navigation.tabOrder) { tab in
                stripButton(tab, icon: tab.symbol, label: shortTitle(tab))
            }
            Spacer(minLength: 2)
            Button { AppRouter.shared.send(.profile) } label: {
                Image(systemName: "person.text.rectangle")
                    .font(.system(size: 12))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("求职资料悬浮窗").accessibilityLabel("求职资料悬浮窗")
            Button { AppRouter.shared.send(.settings(.general)) } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("设置").accessibilityLabel("设置")
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
    }

    private func stripButton(_ target: ControlCenterTab, icon: String, label: String) -> some View {
        let active = navigation.tab == target
        return Button { navigation.tab = target } label: {
            HStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 11, weight: active ? .semibold : .regular))
                if active {
                    Text(label).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                }
            }
            .padding(.horizontal, active ? 7 : 6)
            .frame(height: 24)
            .foregroundStyle(active ? Color.accentColor : Color.secondary)
            .background(active ? Color.accentColor.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(target == .overview ? "首页" : target.title)
        .accessibilityLabel(target == .overview ? "首页" : target.title)
    }

    private func shortTitle(_ tab: ControlCenterTab) -> String {
        switch tab {
        case .overview: "首页"
        case .clipboard: "剪贴板"
        case .shortcuts: "快捷"
        case .memo: "备忘"
        case .prompt: "提示词"
        }
    }
}

private struct ControlCenterEntries: View {
    @ObservedObject var navigation: ControlCenterNavigation
    @State private var dragging: ControlCenterTab?

    var body: some View {
        VStack(spacing: 6) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(navigation.tabOrder) { tab in
                    Button { navigation.tab = tab } label: {
                        HStack(spacing: 6) {
                            Image(systemName: tab.symbol)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.tint)
                                .frame(width: 16)
                            Text(tab.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 8).frame(minHeight: 30)
                        .background(AetherTheme.cardBackground, in: RoundedRectangle(cornerRadius: AetherTheme.controlRadius))
                        .overlay(RoundedRectangle(cornerRadius: AetherTheme.controlRadius).strokeBorder(AetherTheme.cardBorder, lineWidth: 0.5))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onDrag {
                        dragging = tab
                        return NSItemProvider(object: tab.rawValue as NSString)
                    }
                    .onDrop(of: [.text], delegate: TabDropDelegate(destination: tab, navigation: navigation, dragging: $dragging))
                    .accessibilityHint("按住并拖动调整入口位置")
                    .accessibilityIdentifier("control-center.tab.\(tab.rawValue)")
                }
            }
            .accessibilityLabel("功能入口，可拖动调整顺序")

            Button { AppRouter.shared.send(.profile) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "person.text.rectangle")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.tint)
                        .frame(width: 16)
                    Text("求职资料悬浮窗").font(.system(size: 12, weight: .medium))
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.forward").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 8).frame(minHeight: 28)
                .background(AetherTheme.cardBackground, in: RoundedRectangle(cornerRadius: AetherTheme.controlRadius))
                .overlay(RoundedRectangle(cornerRadius: AetherTheme.controlRadius).strokeBorder(AetherTheme.cardBorder, lineWidth: 0.5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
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
