import SharedSupport
/*
 * Clipboard
 * Copyright (C) 2026 Li Yuan
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import AppKit
import SwiftUI

struct ClipboardSettingsView: View {
    @AppStorage(PreferenceKeys.shortcutEnabled, store: AppEnvironment.clipboardDefaults)
    private var shortcutEnabled = true
    @AppStorage(PreferenceKeys.monitoringEnabled, store: AppEnvironment.clipboardDefaults)
    private var monitoringEnabled = true
    @AppStorage(PreferenceKeys.historyLimit, store: AppEnvironment.clipboardDefaults)
    private var historyLimit = 5_000
    @AppStorage(PreferenceKeys.expirationDays, store: AppEnvironment.clipboardDefaults)
    private var expirationDays = 30
    @AppStorage(PreferenceKeys.searchDebounceEnabled, store: AppEnvironment.clipboardDefaults)
    private var searchDebounceEnabled = true
    @AppStorage(PreferenceKeys.searchDebounceMilliseconds, store: AppEnvironment.clipboardDefaults)
    private var searchDebounceMilliseconds =
        ClipboardSearchDebounce.defaultMilliseconds
    @State private var accessibilityTrusted = false

    @ObservedObject private var module = ClipboardModule.shared

    var body: some View {
        SettingsContent("剪贴板", subtitle: "管理记录策略、搜索响应、快捷唤起与面板背景。") {
            SettingsForm {
                HStack(alignment: .top, spacing: 12) {
                    SettingsGroup("记录策略") {
                        SettingsToggleRow("记录剪贴板历史", description: "自动保存文字、图片与文件", isOn: $monitoringEnabled)
                        SettingsStepperRow("记录上限", display: "\(historyLimit) 条", value: $historyLimit, in: 50...20_000, step: 50)
                        SettingsStepperRow("保留时间", display: expirationDays == 0 ? "永久" : "\(expirationDays) 天", value: $expirationDays, in: 0...365)
                    }
                    .frame(maxWidth: .infinity)

                    SettingsGroup("搜索与唤起") {
                        SettingsToggleRow("输入停顿后搜索", isOn: $searchDebounceEnabled)
                        SettingsStepperRow("等待时间", display: "\(searchDebounceMilliseconds) ms",
                                           value: $searchDebounceMilliseconds,
                                           in: ClipboardSearchDebounce.supportedMilliseconds,
                                           step: ClipboardSearchDebounce.stepMilliseconds)
                        .disabled(!searchDebounceEnabled)
                        SettingsRow("打开剪贴板") {
                            AetherKeycap("⇧⌘J")
                            Toggle("启用剪贴板快捷键", isOn: $shortcutEnabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                        if let error = module.hotKeyError {
                            Label(error, systemImage: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(.orange).padding(.vertical, 4)
                        }
                        SettingsRow("自动粘贴") {
                            if accessibilityTrusted {
                                StatusPill("已授权", color: .green, icon: "checkmark.circle.fill")
                            } else {
                                Button("前往授权") { AppRouter.shared.send(.settings(.permissions)) }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }

                BackgroundSettingsView()
            }
        }
        .onAppear {
            searchDebounceMilliseconds = ClipboardSearchDebounce.clamped(
                searchDebounceMilliseconds
            )
            refreshStatus()
        }
        .onChange(of: shortcutEnabled) { _, _ in
            ClipboardModule.shared.refreshHotKey()
        }
        .onChange(of: monitoringEnabled) { _, _ in
            notifyPreferenceChange()
        }
        .onChange(of: historyLimit) { _, _ in
            notifyPreferenceChange()
        }
        .onChange(of: expirationDays) { _, _ in
            notifyPreferenceChange()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: .clipboardAccessibilityDidChange
            )
        ) { _ in
            refreshStatus()
        }
    }

    private func refreshStatus() {
        accessibilityTrusted = AccessibilityController.isTrusted
    }

    private func notifyPreferenceChange() {
        NotificationCenter.default.post(
            name: .clipboardPreferencesDidChange,
            object: nil
        )
    }


}

@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    func show() { AppRouter.shared.send(.settings(.clipboard)) }
}
