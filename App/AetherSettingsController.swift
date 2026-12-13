import AppKit
import ApplicationServices
import CoreGraphics
import ServiceManagement
import SwiftUI
import SharedSupport
import ClipboardFeature
import ShortcutsFeature
import TimerFeature
import PromptFeature
import PortsFeature
import ProfileFeature
import MemoFeature

@MainActor final class LoginService: ObservableObject {
    static let shared = LoginService()
    @Published private(set) var enabled = AppEnvironment.appDefaults.bool(forKey: "launchAtLogin")
    @Published private(set) var error: String?
    var status: String {
        if AppEnvironment.isResourceProfiling { return enabled ? "已启用" : "未启用" }
        return switch SMAppService.mainApp.status {
        case .enabled: "已启用"
        case .requiresApproval: "需要在系统设置的登录项中允许"
        case .notRegistered: "未启用"
        case .notFound: "请从 Applications 中运行正式副本"
        @unknown default: "未知状态"
        }
    }
    func synchronize() { set(AppEnvironment.appDefaults.bool(forKey: "launchAtLogin")) }
    func set(_ value: Bool) {
        if AppEnvironment.isResourceProfiling {
            enabled = value
            AppEnvironment.appDefaults.set(value, forKey: "launchAtLogin")
            return
        }
        do {
            if value, SMAppService.mainApp.status != .enabled && SMAppService.mainApp.status != .requiresApproval { try SMAppService.mainApp.register() }
            else if !value, SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval { try SMAppService.mainApp.unregister() }
            enabled = value
            AppEnvironment.appDefaults.set(value, forKey: "launchAtLogin")
            error = nil
        } catch { self.error = "无法更新登录项：\(error.localizedDescription)" }
    }
}

@MainActor private final class SettingsSelection: ObservableObject {
    @Published var page: SharedSupport.SettingsPage = .general { didSet { changed?() } }
    var changed: (() -> Void)?
}

@MainActor final class AetherSettingsController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let navigation = SettingsSelection()
    private let startup: StartupController
    init(startup: StartupController) {
        self.startup = startup
        super.init()
        navigation.changed = { [weak self] in self?.updatePortVisibility() }
    }
    private func updatePortVisibility() {
        PortsModule.shared.setDetailsVisible(window?.isVisible == true && window?.isMiniaturized != true && window?.occlusionState.contains(.visible) == true && navigation.page == .ports)
    }
    func windowWillClose(_ notification: Notification) { PortsModule.shared.setDetailsVisible(false) }
    func windowDidChangeOcclusionState(_ notification: Notification) { updatePortVisibility() }
    func windowDidMiniaturize(_ notification: Notification) { PortsModule.shared.setDetailsVisible(false) }
    func windowDidDeminiaturize(_ notification: Notification) { updatePortVisibility() }
    func hideProfile() { if navigation.page == .profile { window?.orderOut(nil) } }
    var isVisible: Bool { window?.isVisible == true }
    func show(_ page: SharedSupport.SettingsPage) {
        navigation.page = page
        if window == nil {
            let controller = NSHostingController(rootView: AetherSettingsView(navigation: navigation, startup: startup))
            let window = NSWindow(contentViewController: controller)
            window.delegate = self
            window.title = "Aether 设置"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.setContentSize(SettingsLayout.defaultSize)
            window.contentMinSize = SettingsLayout.minimumSize
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.isReleasedWhenClosed = false
            window.center()
            if !AppEnvironment.isResourceProfiling {
                window.setFrameAutosaveName("AetherSettingsWindow")
                window.setFrameUsingName("AetherSettingsWindow")
            }
            self.window = window
        }
        if let window {
            if page == .profile, window.frame.width < 1180 { window.setContentSize(NSSize(width: 1180, height: max(720, window.frame.height - 28))) }
            let screens = NSScreen.screens
            let screen = screens.max { a, b in
                let ai = a.visibleFrame.intersection(window.frame)
                let bi = b.visibleFrame.intersection(window.frame)
                return (ai.isNull ? 0 : ai.width * ai.height) < (bi.isNull ? 0 : bi.width * bi.height)
            } ?? NSScreen.main
            if let screen { window.setFrame(SettingsWindowGeometry.fitting(window.frame, in: screen.visibleFrame), display: true) }
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
        updatePortVisibility()
    }
}

private struct AetherSettingsView: View {
    @ObservedObject var navigation: SettingsSelection
    @ObservedObject var startup: StartupController
    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            Group {
                if !startup.ready && navigation.page != .permissions {
                    setup
                } else {
                    switch navigation.page {
                    case .general, .permissions: GeneralSettingsView(focusPermissions: navigation.page == .permissions)
                    case .clipboard: ClipboardModule.shared.settings()
                    case .shortcuts: ShortcutsModule.shared.settings()
                    case .timer: TimerModule.shared.settings()
                    case .prompt: PromptModule.shared.settings()
                    case .ports: PortsModule.shared.details()
                    case .profile: ProfileModule.shared.settings()
                    }
                }
            }
            .id(navigation.page)
            .accessibilityIdentifier("AetherSettingsPage." + navigation.page.rawValue)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }.tint(.indigo)
        .background(Color(nsColor: .windowBackgroundColor))
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                SettingsIconBadge("square.3.layers.3d", color: .indigo, size: 22)
                Text("Aether").font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 0)
                Text("v" + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"))
                    .font(.system(size: 9.5, weight: .medium)).monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5.5).padding(.vertical, 1.5)
                    .background(AetherTheme.subtleFill, in: Capsule())
            }
            .padding(.horizontal, 12)
            .padding(.top, 34)
            .padding(.bottom, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    sidebarSection("系统")
                    navigationRow(.general, title: "启动与权限", icon: "slider.horizontal.3", color: .indigo)
                    sidebarSection("工具")
                    navigationRow(.clipboard, title: "剪贴板", icon: "doc.on.clipboard", color: .blue)
                    navigationRow(.shortcuts, title: "快捷操作", icon: "command", color: .purple)
                    navigationRow(.timer, title: "计时与护眼", icon: "timer", color: .orange)
                    navigationRow(.prompt, title: "提示词优化", icon: "sparkles", color: .pink)
                    sidebarSection("硬件")
                    navigationRow(.ports, title: "端口与设备", icon: "cable.connector", color: .teal)
                }.padding(.horizontal, 8).padding(.vertical, 8)
            }
        }
        .frame(width: SettingsLayout.sidebarWidth)
        .background(.regularMaterial)
    }

    private func sidebarSection(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.tertiary)
            .padding(.leading, 8)
            .padding(.top, 9)
            .padding(.bottom, 2)
    }

    private func navigationRow(_ page: SharedSupport.SettingsPage, title: String, icon: String, color: Color) -> some View {
        let selected = navigation.page.navigationPage == page
        return SidebarNavRow(title: title, icon: icon, color: color, selected: selected) {
            navigation.page = page
        }
        .accessibilityIdentifier("settings.navigation." + page.rawValue)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
    private var setup: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("迁移现有数据", systemImage: "tray.and.arrow.down").font(.title2.bold())
            Text(startup.message).foregroundStyle(.secondary)
            if startup.importing { ProgressView("正在复制并校验本地数据…") }
            else { Button("继续迁移") { startup.prepare() }.buttonStyle(.borderedProminent) }
        }.padding(32)
    }

}

private struct SidebarNavRow: View {
    let title: String
    let icon: String
    let color: Color
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                SettingsIconBadge(icon, color: color, size: 19)
                Text(title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.primary : Color.primary.opacity(0.86))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(height: 30)
            .background(
                selected
                    ? AetherTheme.selectedFill
                    : (hovered ? AetherTheme.hoverFill : Color.clear),
                in: RoundedRectangle(cornerRadius: AetherTheme.controlRadius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct GeneralSettingsView: View {
    let focusPermissions: Bool
    @ObservedObject private var login = LoginService.shared
    @State private var showingHelp = false

    var body: some View {
        SettingsContent("启动与权限", subtitle: "管理系统授权、开机自启与本机数据。") {
            SettingsForm(initialFocus: focusPermissions ? "permissions" : nil) {
                PermissionSettingsView().id("permissions")

                HStack(alignment: .top, spacing: 12) {
                    AetherCard(padding: 12) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                SettingsIconBadge("power", color: .indigo, size: 22)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("开机自启").font(.system(size: 13, weight: .semibold))
                                    Text(login.status).font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 4)
                                Toggle("登录时启动 Aether", isOn: Binding(get: { login.enabled }, set: login.set))
                                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                            }
                            if let error = login.error {
                                Label(error, systemImage: "exclamationmark.triangle")
                                    .font(.system(size: 11)).foregroundStyle(.orange)
                            }
                        }
                    }

                    AetherCard(padding: 12) {
                        HStack(spacing: 8) {
                            SettingsIconBadge("internaldrive", color: .blue, size: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("本机数据目录").font(.system(size: 13, weight: .semibold))
                                Text("剪贴板、备忘录与配置均仅保存在本机").font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Button("打开") {
                                NSWorkspace.shared.activateFileViewerSelecting([AppEnvironment.root])
                            }
                            .buttonStyle(.bordered)
                            AetherIconButton("info.circle", help: "权限与数据说明") {
                                showingHelp.toggle()
                            }
                            .popover(isPresented: $showingHelp, arrowEdge: .bottom) {
                                Text("未授权时仍可记录和复制剪贴板、使用本地计时。若系统要求重新打开应用，请使用菜单栏右键的“重新启动”。系统时钟镜像受 macOS 版本及系统接口限制。")
                                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(width: 280).padding(12)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct PermissionSettingsView: View {
    @State private var accessibility = AXIsProcessTrusted()
    @State private var monitoring = CGPreflightListenEventAccess()
    @State private var calendar = MemoModule.shared.calendarAccess

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("系统权限状态")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 3)
                Spacer()
                let grantedCount = [accessibility, monitoring, calendar == .authorized].filter { $0 }.count
                StatusPill("\(grantedCount)/3 已授权", color: grantedCount == 3 ? .green : .orange)
            }
            HStack(spacing: 10) {
                permissionCard(
                    title: "辅助功能",
                    icon: "hand.raised.fill",
                    color: .blue,
                    granted: accessibility,
                    purpose: "自动粘贴、快捷键映射与跨屏窗口移动"
                ) { open("Privacy_Accessibility") }

                permissionCard(
                    title: "输入监控",
                    icon: "keyboard.fill",
                    color: .purple,
                    granted: monitoring,
                    purpose: "识别左右修饰键与物理中英键，呼出快捷键表"
                ) { open("Privacy_ListenEvent") }

                permissionCard(
                    title: "系统日历",
                    icon: "calendar",
                    color: .red,
                    granted: calendar == .authorized,
                    purpose: "备忘录自然语言时间自动同步至系统日历"
                ) {
                    if calendar == .authorized { open("Privacy_Calendars") }
                    else {
                        Task {
                            await MemoModule.shared.requestCalendarAccess()
                            calendar = MemoModule.shared.calendarAccess
                        }
                    }
                }
            }
        }
        .task {
            while !Task.isCancelled {
                accessibility = AXIsProcessTrusted()
                monitoring = CGPreflightListenEventAccess()
                let currentCalendar = MemoModule.shared.calendarAccess
                if currentCalendar != calendar {
                    calendar = currentCalendar
                    if calendar == .authorized { await MemoModule.shared.synchronizeCalendarIfAuthorized() }
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    private func permissionCard(
        title: String,
        icon: String,
        color: Color,
        granted: Bool,
        purpose: String,
        action: @escaping () -> Void
    ) -> some View {
        AetherCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    SettingsIconBadge(icon, color: color, size: 22)
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 2)
                    StatusPill(granted ? "已授权" : "未授权",
                               color: granted ? .green : .orange,
                               icon: granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                }
                Text(purpose)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 28, alignment: .topLeading)
                Button(granted ? "查看权限" : "前往授权", action: action)
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func open(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + anchor) { NSWorkspace.shared.open(url) }
    }
}
