import AppKit
import SharedSupport
import SwiftUI

@MainActor public final class ClipboardModule: ObservableObject {
    public static let shared = ClipboardModule()
    @Published public var hotKeyError: String?
    public var builtInHotKeyAllowed = true
    private init() {}
    public func start() {
        PreferenceKeys.registerDefaults()
        _ = ClipboardStore.shared
        if AppEnvironment.clipboardDefaults.bool(forKey: PreferenceKeys.monitoringEnabled) {
            ClipboardStore.shared.startMonitoring()
        }
        refreshHotKey()
    }
    public func stop() {
        AccessibilityPermissionMonitor.shared.stop()
        ClipboardStore.shared.stopMonitoring()
        ClipboardStore.shared.flushArchive()
        HotKeyManager.shared.unregister()
    }
    public func refreshHotKey() {
        guard builtInHotKeyAllowed else {
            HotKeyManager.shared.unregister()
            hotKeyError = "⇧⌘J 已由你的自定义快捷键占用；剪贴板内置快捷键暂未注册。"
            return
        }
        hotKeyError = nil
        HotKeyManager.shared.refresh()
    }
    public func captureTarget() { PasteCoordinator.shared.captureCurrentApplication() }
    public func showWindow() { ClipboardPanelController.shared.togglePanel() }
    public func presentWindow() { ClipboardPanelController.shared.presentPanel() }
    public func hideWindow() { ClipboardPanelController.shared.hidePanel() }
    public func settings() -> AnyView { AnyView(ClipboardSettingsView()) }
    public func compactPanel() -> AnyView { AnyView(CompactClipboardView()) }
    public func monitoringControl() -> AnyView { AnyView(ClipboardMonitoringControl()) }
}

private struct ClipboardMonitoringControl: View {
    @AppStorage(PreferenceKeys.monitoringEnabled, store: AppEnvironment.clipboardDefaults) private var enabled = true
    var body: some View {
        Toggle("记录剪贴板历史", isOn: $enabled)
            .onChange(of: enabled) { _, _ in
                NotificationCenter.default.post(name: .clipboardPreferencesDidChange, object: nil)
            }
    }
}

private struct CompactClipboardView: View {
    private enum Filter: String, CaseIterable, Identifiable {
        case all = "历史", favorites = "收藏", groups = "分组"
        var id: String { rawValue }
        var tab: ClipboardTab {
            switch self { case .all: .all; case .favorites: .favorites; case .groups: .groups }
        }
    }

    @StateObject private var model = ClipboardPanelViewModel()
    @StateObject private var search = ClipboardSearchModel()
    @State private var filter: Filter = .all
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                HStack(spacing: 5) {
                    AetherSearchField("搜索剪贴板…", text: $search.text)
                        .accessibilityIdentifier("AetherClipboardSearch")
                    AetherIconButton("macwindow.on.rectangle", help: "打开完整剪贴板 (⇧⌘J)") {
                        AppRouter.shared.send(.clipboard)
                    }
                    AetherIconButton("gearshape", help: "剪贴板设置") {
                        AppRouter.shared.send(.settings(.clipboard))
                    }
                }
                AetherSegmentedBar(Filter.allCases, selection: $filter, title: \.rawValue)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()

            if let error {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
                    Text(error).font(.system(size: 11))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.orange)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Color.orange.opacity(0.08))
            }

            ScrollView {
                LazyVStack(spacing: 3) {
                    if model.state.isSearching {
                        ProgressView().controlSize(.small).padding(.vertical, 8)
                    }
                    if filter == .groups {
                        ForEach(model.state.groups) { group in
                            CompactClipboardRow(title: group.title, detail: group.preview, icon: "square.stack.3d.up") {
                                guard ClipboardStore.shared.activateGroup(group) else { error = "无法读取这组内容。"; return }
                                paste { PasteCoordinator.shared.pasteGroupIntoCapturedApplication(group) }
                            }
                        }
                    } else {
                        ForEach(model.state.items) { item in
                            CompactClipboardRow(title: item.displayPreview, detail: item.type.displayName, icon: item.type.icon) {
                                guard ClipboardStore.shared.activateItem(item) else { error = "无法读取这条内容。"; return }
                                paste { PasteCoordinator.shared.pasteIntoCapturedApplication() }
                            }
                        }
                    }
                    if !model.state.isSearching && model.state.items.isEmpty && model.state.groups.isEmpty {
                        ContentUnavailableView("暂无内容", systemImage: "doc.on.clipboard", description: Text("复制内容后会显示在这里"))
                            .padding(.vertical, 24)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
            }

            Divider()
            Button { AppRouter.shared.send(.clipboard) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard").font(.system(size: 11)).foregroundStyle(.tint)
                    Text("打开完整剪贴板").font(.system(size: 11.5, weight: .medium))
                    Spacer()
                    AetherKeycap("⇧⌘J")
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .background(SearchSurfaceVisibility { model.setActive($0) }.frame(width: 0, height: 0).allowsHitTesting(false))
        .onDisappear { model.setActive(false) }
        .onChange(of: search.query) { _, value in model.updateQuery(value) }
        .onChange(of: filter) { _, value in model.selectTab(value.tab) }
    }

    private func paste(_ action: () -> Void) {
        guard AccessibilityController.isTrusted else {
            error = "已复制到剪贴板；自动粘贴需要辅助功能权限。"
            return
        }
        action()
    }
}

private struct CompactClipboardRow: View {
    let title: String
    let detail: String
    let icon: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.tint)
                    .frame(width: 24, height: 24)
                    .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 12))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if hovered {
                    AetherKeycap("↩")
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(hovered ? AetherTheme.hoverFill : Color.clear, in: RoundedRectangle(cornerRadius: AetherTheme.controlRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

extension ClipboardModule {
    nonisolated public static func validateMigration(at root: URL) throws {
        let url = root.appendingPathComponent("history.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let archive = try JSONDecoder().decode(ClipboardArchive.self, from: Data(contentsOf: url))
        let items = archive.history + archive.pinnedItems + (archive.groups ?? []).flatMap(\.items)
        for item in items {
            for name in [item.imageFileName, item.rtfFileName].compactMap({ $0 }) {
                guard name == (name as NSString).lastPathComponent, name != "..", name != "." else { throw CocoaError(.fileReadCorruptFile) }
            }
        }
    }
}
