import AppKit
import SharedSupport
import ShortcutCore
import SwiftUI

@MainActor public final class ShortcutsModule {
    public static let shared = ShortcutsModule()
    let runtime = ShortcutsRuntime()
    let navigation = SettingsNavigationModel()
    public var rulesChanged: (() -> Void)?
    private(set) var externalApplication: NSRunningApplication?
    public func captureTarget() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        externalApplication = app
    }
    func sendToCapturedApplication(_ shortcut: KeyCombination) {
        guard let app = externalApplication, !app.isTerminated else {
            runtime.model.reportError("原应用已退出，无法执行快捷键。")
            return
        }
        AppRouter.shared.send(.dismissPanels)
        app.activate()
        Task { @MainActor in
            for _ in 0..<40 {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
                    SyntheticKeySender.send(shortcut)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
            }
            runtime.model.reportError("无法激活原应用，快捷键未发送。")
        }
    }
    private init() {}
    public func start() { runtime.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification)) }
    public func stop() { runtime.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)) }
    public func refreshPermissions() { runtime.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification)) }
    public var claimsClipboardHotKey: Bool {
        ShortcutRegistrationPolicy.userRulesClaim(
            KeyCombination(keyCode: 38, modifiers: [.command, .shift]),
            rules: runtime.model.rules
        )
    }

    public func settings() -> AnyView { AnyView(SettingsView(model: runtime.model, navigation: navigation)) }
    public func controls() -> AnyView { AnyView(ShortcutControlsView(model: runtime.model)) }
    public func quickActions() -> AnyView { AnyView(ShortcutActionsView(model: runtime.model, navigation: navigation)) }
}

private struct ShortcutControlsView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(spacing: 12) {
            Toggle("显示实体按钮", isOn: binding(\.showModifierButtons))
            Toggle("屏蔽 ABC 自动切换", isOn: binding(\.blockAutomaticABC))
        }
    }
    private func binding(_ keyPath: WritableKeyPath<AppGeneralPreferences, Bool>) -> Binding<Bool> {
        Binding(get: { model.appPreferences.app[keyPath: keyPath] }, set: { value in
            model.updateAppPreferences { $0.app[keyPath: keyPath] = value }
        })
    }
}

private struct ShortcutActionsView: View {
    private enum Mode: String, CaseIterable, Identifiable {
        case favorites = "收藏动作", applications = "应用启动"
        var id: String { rawValue }
    }

    @ObservedObject var model: AppModel
    @ObservedObject var navigation: SettingsNavigationModel
    @State private var query = ""
    @State private var mode: Mode = .favorites
    @State private var applicationShortcuts: [CatalogShortcut] = []

    private var listed: [ShortcutRule] {
        model.rules.filter { rule in
            query.isEmpty ? model.shortcutGuideFavoriteIDs.contains("custom|" + rule.id.uuidString)
                : matches(rule.name) || matches(rule.action.summary)
        }
    }
    private var catalog: [CatalogShortcut] {
        let system = SystemShortcutCatalog.shortcuts.filter {
            query.isEmpty ? model.shortcutGuideFavoriteIDs.contains("favorite|" + $0.id) : matches($0.name)
        }
        let app = ShortcutsModule.shared.externalApplication
        let prefix = "application|" + (app?.bundleIdentifier ?? app?.localizedName ?? "") + "|"
        return system + applicationShortcuts.filter {
            query.isEmpty ? model.shortcutGuideFavoriteIDs.contains(prefix + $0.id) : matches($0.name)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                HStack(spacing: 5) {
                    AetherSearchField(mode == .applications ? "搜索已安装的应用…" : "搜索快捷动作…", text: $query)
                    AetherIconButton("gearshape", help: "快捷操作设置") {
                        open(mode == .applications ? .applications : .shortcuts)
                    }
                }
                AetherSegmentedBar(Mode.allCases, selection: $mode, title: \.rawValue)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if mode == .applications {
                        ForEach(model.registeredApplications.filter { query.isEmpty || matches($0.displayName) }) { app in
                            ShortcutQuickRow(title: app.displayName, keycap: "⌥" + app.initial) {
                                AppRouter.shared.send(.dismissPanels)
                                ShortcutsModule.shared.runtime.execute(.application(target: ApplicationTarget(displayName: app.displayName, bundleIdentifier: app.bundleIdentifier, applicationPath: app.applicationPath), mode: .activateExisting))
                            }
                        }
                    } else {
                        ForEach(listed) { rule in
                            ShortcutQuickRow(title: rule.name, keycap: rule.source.displayString, disabled: !model.executableRuleIDs.contains(rule.id)) {
                                if case let .remap(shortcut) = rule.action { ShortcutsModule.shared.sendToCapturedApplication(shortcut) }
                                else { AppRouter.shared.send(.dismissPanels); ShortcutsModule.shared.runtime.execute(rule.action) }
                            }
                        }
                        ForEach(catalog) { item in
                            ShortcutQuickRow(title: item.name, keycap: item.shortcut.displayString, disabled: !model.permissionGranted) {
                                ShortcutsModule.shared.sendToCapturedApplication(item.shortcut)
                            }
                        }
                        if listed.isEmpty && catalog.isEmpty {
                            ContentUnavailableView(
                                query.isEmpty ? "暂无收藏动作" : "没有匹配项",
                                systemImage: "command",
                                description: Text(query.isEmpty ? "长按双 ⌘ 呼出提示面板即可收藏常用动作" : "试试其他关键词")
                            )
                            .padding(.vertical, 24)
                        }
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
            }

            if let error = model.lastError {
                Text(error).font(.system(size: 11)).foregroundStyle(.orange).padding(.horizontal, 10).padding(.bottom, 4)
            }
            Divider()
            HStack(spacing: 6) {
                Button {
                    AppRouter.shared.send(.dismissPanels)
                    ShortcutsModule.shared.runtime.restoreLastWindowLayout()
                } label: {
                    Label("恢复布局", systemImage: "arrow.uturn.backward").font(.system(size: 11.5))
                }
                .buttonStyle(.borderless)
                .disabled(!model.canRestoreWindowLayout)
                Spacer()
                Button { open(.general) } label: {
                    Label("按键与实体按钮", systemImage: "keyboard").font(.system(size: 11.5))
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
        }
        .onChange(of: mode) { _, _ in query = "" }
        .onAppear {
            guard model.permissionGranted, let app = ShortcutsModule.shared.externalApplication else { return }
            ApplicationShortcutCatalogProvider.shared.load(for: app) { applicationShortcuts = $0.shortcuts }
        }
    }

    private func matches(_ value: String) -> Bool { value.localizedCaseInsensitiveContains(query) }
    private func open(_ section: SettingsSection) {
        navigation.section = section
        AppRouter.shared.send(.settings(.shortcuts))
    }
}

private struct ShortcutQuickRow: View {
    let title: String
    let keycap: String
    var disabled: Bool = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 12)).lineLimit(1)
                Spacer(minLength: 4)
                AetherKeycap(keycap)
            }
            .padding(.horizontal, 8).padding(.vertical, 5.5)
            .background(hovered && !disabled ? AetherTheme.hoverFill : Color.clear, in: RoundedRectangle(cornerRadius: AetherTheme.controlRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .onHover { hovered = $0 }
    }
}

extension ShortcutsModule {
    nonisolated public static func validateMigration(at root: URL) throws {
        let rules = root.appendingPathComponent("shortcuts.json")
        if FileManager.default.fileExists(atPath: rules.path) { _ = try ShortcutRuleStore(fileURL: rules).load() }
        let preferences = root.appendingPathComponent("preferences.json")
        let legacy = root.appendingPathComponent("input-automation.json")
        if FileManager.default.fileExists(atPath: preferences.path) || FileManager.default.fileExists(atPath: legacy.path) {
            _ = try AppPreferencesStore(fileURL: preferences, legacyFileURL: legacy).load()
        }
    }
}
