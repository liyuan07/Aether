import SharedSupport
/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import SwiftUI
import Defaults

#if canImport(AppKit)
import AppKit

struct VisualEffectView: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}
#endif

struct TimerPopover: View {
    @ObservedObject var timerManager = TimerManager.shared
    @ObservedObject private var eyeCareManager = EyeCareManager.shared
    @Default(.timerPresets) private var timerPresets
    @Default(.showRealtimeClock) private var showRealtimeClock
    @Default(.eyeCareEnabled) private var eyeCareEnabled
    @AppStorage("customTimerDuration", store: AppEnvironment.appDefaults) private var customTimerDuration: Double = 600
    @State private var customHours: Int = 0
    @State private var customMinutes: Int = 10
    @State private var customSeconds: Int = 0

    private var customDurationInSeconds: TimeInterval {
        TimeInterval(customHours * 3600 + customMinutes * 60 + customSeconds)
    }

    var body: some View {
        AetherCard(padding: 10) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "timer")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.tint)
                    Text("倒计时")
                        .font(.system(size: 12, weight: .semibold))
                    StatusPill(statusText, color: timerManager.isOvertime ? .red : (timerManager.isTimerActive ? .indigo : .secondary))
                    Spacer(minLength: 4)
                    Toggle("刘海时钟", isOn: $showRealtimeClock)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .help("在刘海显示实时时间")
                }

                if timerManager.isTimerActive {
                    ActiveTimerSection(timerManager: timerManager)
                } else {
                    CustomTimerSection(hours: $customHours, minutes: $customMinutes, seconds: $customSeconds, startAction: startCustomTimer)
                        .onChange(of: customHours) { _, _ in updateStoredCustomDuration() }
                        .onChange(of: customMinutes) { _, _ in updateStoredCustomDuration() }
                        .onChange(of: customSeconds) { _, _ in updateStoredCustomDuration() }
                }

                if !timerPresets.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(timerPresets) { preset in
                                let active = timerManager.activePresetId == preset.id
                                Button { startPreset(preset) } label: {
                                    HStack(spacing: 4) {
                                        Circle().fill(preset.color).frame(width: 5.5, height: 5.5)
                                        Text(preset.name).font(.system(size: 11, weight: active ? .semibold : .medium))
                                        Text(preset.formattedDuration)
                                            .font(.system(size: 10))
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 7).padding(.vertical, 4)
                                    .background(
                                        active ? preset.color.opacity(0.16) : AetherTheme.subtleFill,
                                        in: Capsule()
                                    )
                                    .overlay(Capsule().strokeBorder(active ? preset.color.opacity(0.45) : AetherTheme.cardBorder, lineWidth: 0.5))
                                }
                                .buttonStyle(.plain)
                                .help("开始 \(preset.name) · \(preset.formattedDuration)")
                            }
                        }
                    }
                }

                if eyeCareEnabled {
                    Divider()
                    EyeCareStatusCard(manager: eyeCareManager)
                }
            }
        }
        .onAppear {
            syncCustomDuration(with: customTimerDuration)
        }
        .onChange(of: customTimerDuration) { _, newValue in
            syncCustomDuration(with: newValue)
        }
    }

    private var statusText: String {
        if timerManager.isOvertime {
            return "超时"
        } else if timerManager.isPaused {
            return "已暂停"
        } else if timerManager.isTimerActive {
            return "运行中"
        } else {
            return "待开始"
        }
    }

    private func syncCustomDuration(with value: Double) {
        let components = TimerPreset.components(for: value)
        customHours = components.hours
        customMinutes = components.minutes
        customSeconds = components.seconds
    }

    private func updateStoredCustomDuration() {
        let newValue = customDurationInSeconds
        customTimerDuration = newValue
    }

    private func startCustomTimer() {
        let duration = customDurationInSeconds
        guard duration > 0 else { return }
        withAnimation(.smooth) {
            timerManager.startTimer(duration: duration, name: "自定义倒计时")
        }
    }

    private func startPreset(_ preset: TimerPreset) {
        withAnimation(.smooth) {
            timerManager.startTimer(duration: preset.duration, name: preset.name, preset: preset)
        }
    }
}

private struct EyeCareStatusCard: View {
    @ObservedObject var manager: EyeCareManager

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "eye.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
                Text("护眼")
                    .font(.system(size: 11.5, weight: .semibold))
                StatusPill(badgeDetail, color: badgeColor)
                Spacer(minLength: 4)
                inlineActions
            }
            if let message = manager.message {
                Text(message)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var inlineActions: some View {
        switch manager.state {
        case .stopped:
            Button(action: start) {
                Label("开始", systemImage: "play.fill").font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.bordered).controlSize(.mini)
            .help(ruleSummary)
        case .working:
            compactControls(primaryTitle: "暂停", primaryIcon: "pause.fill") { manager.pause() }
        case let .paused(_, _, reason):
            compactControls(primaryTitle: "继续", primaryIcon: "play.fill", primaryAction: resume)
                .help(pauseDescription(reason))
        case .resting:
            EmptyView()
        case .awaitingCompletion:
            compactControls(primaryTitle: "下一轮", primaryIcon: "play.fill", stopTitle: "停止") {
                _ = manager.completeRest()
            }
        }
    }

    private var badgeDetail: String {
        switch manager.state {
        case .stopped:
            return "\(Int(manager.workDuration / 60))m/\(Int(manager.restDuration))s"
        case .working:
            return EyeCareManager.formattedDuration(manager.remainingTime(at: manager.displayDate))
        case .resting:
            return "休息中"
        case .awaitingCompletion:
            return "待确认"
        case let .paused(_, remaining, _):
            return "暂停 " + EyeCareManager.formattedDuration(remaining)
        }
    }

    private func compactControls(
        primaryTitle: String,
        primaryIcon: String,
        stopTitle: String = "结束",
        primaryAction: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 4) {
            Button(action: primaryAction) {
                Label(primaryTitle, systemImage: primaryIcon)
            }
            .buttonStyle(.bordered).controlSize(.mini)

            Button(role: .destructive, action: manager.stop) {
                Image(systemName: "stop.fill")
            }
            .buttonStyle(.bordered).controlSize(.mini)
            .help(stopTitle).accessibilityLabel(stopTitle)
        }
        .font(.system(size: 10.5, weight: .medium))
    }

    private var ruleSummary: String {
        let workMinutes = Int(manager.workDuration / 60)
        let restSeconds = Int(manager.restDuration)
        return "工作 \(workMinutes) 分钟后，看向约 6 米外休息 \(restSeconds) 秒"
    }

    private var badgeColor: Color {
        switch manager.state {
        case .working: return .green
        case .resting, .awaitingCompletion: return .orange
        case .stopped, .paused: return .secondary
        }
    }

    private func pauseDescription(_ reason: EyeCarePauseReason) -> String {
        switch reason {
        case .user:
            return "护眼循环已暂停，需要手动继续"
        case .timerConflict:
            return "另一项倒计时正在使用，护眼循环已暂停"
        case .away:
            return "离开屏幕期间已暂停"
        }
    }

    private func start() {
        _ = manager.start()
    }

    private func resume() {
        _ = manager.resume()
    }
}

private struct ActiveTimerSection: View {
    @ObservedObject var timerManager: TimerManager
    @Default(.timerShowsProgress) private var showsProgress
    @Default(.timerProgressStyle) private var progressStyle
    @Default(.timerIconColorMode) private var colorMode
    @Default(.timerSolidColor) private var solidColor
    @Default(.timerPresets) private var timerPresets

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 4) {
                Text(timerManager.timerName)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                    .help(timerManager.timerName)

                Text(timerManager.formattedRemainingTime())
                    .font(.system(size: 36, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(timerManager.isOvertime ? Color.red : Color.primary)
                    .contentTransition(.numericText())
            }

            if showsProgress && progressStyle == .bar {
                ProgressView(value: min(timerManager.progress, 1.0))
                    .progressViewStyle(LinearProgressViewStyle(tint: progressTint))
                    .animation(.smooth(duration: 0.2), value: timerManager.progress)
            }

            HStack(spacing: 8) {
                if !timerManager.isOvertime {
                    Button(action: togglePause) {
                        Label(timerManager.isPaused ? "继续" : "暂停", systemImage: timerManager.isPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 12, weight: .medium))
                            .labelStyle(.titleAndIcon)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!timerManager.allowsManualInteraction)
                }

                Button(role: .destructive, action: stopTimer) {
                    Label("停止", systemImage: "stop.fill")
                        .font(.system(size: 12, weight: .medium))
                        .labelStyle(.titleAndIcon)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!timerManager.allowsManualInteraction)
            }
            .controlSize(.regular)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .animation(.smooth, value: timerManager.isPaused)
    }

    private func togglePause() {
        guard timerManager.allowsManualInteraction else { return }
        withAnimation(.smooth) {
            if timerManager.isPaused {
                timerManager.resumeTimer()
            } else {
                timerManager.pauseTimer()
            }
        }
    }

    private func stopTimer() {
        guard timerManager.allowsManualInteraction else {
            timerManager.endExternalTimer(triggerSmoothClose: false)
            return
        }
        withAnimation(.smooth) {
            timerManager.stopTimer()
        }
    }

    private var progressTint: Color {
        switch colorMode {
        case .adaptive:
            return activePresetColor ?? timerManager.timerColor
        case .solid:
            return solidColor
        }
    }

    private var activePresetColor: Color? {
        guard let presetId = timerManager.activePresetId else { return nil }
        return timerPresets.first { $0.id == presetId }?.color
    }
}

private struct CustomTimerSection: View {
    @Binding var hours: Int
    @Binding var minutes: Int
    @Binding var seconds: Int
    let startAction: () -> Void

    private var totalSeconds: Int {
        hours * 3600 + minutes * 60 + seconds
    }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                DurationStepper(title: "时", value: $hours, range: 0...23)
                Text(":").font(.system(size: 13, weight: .bold, design: .monospaced)).foregroundStyle(.tertiary)
                DurationStepper(title: "分", value: $minutes, range: 0...59)
                Text(":").font(.system(size: 13, weight: .bold, design: .monospaced)).foregroundStyle(.tertiary)
                DurationStepper(title: "秒", value: $seconds, range: 0...59)
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .frame(maxWidth: .infinity)
            .background(AetherTheme.subtleFill, in: RoundedRectangle(cornerRadius: AetherTheme.controlRadius, style: .continuous))

            Button(action: startAction) {
                Label("开始", systemImage: "play.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .padding(.horizontal, 6)
                    .frame(height: 30)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(totalSeconds == 0)
        }
    }
}

private struct DurationStepper: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        HStack(spacing: 2) {
            Text(String(format: "%02d", value))
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .fixedSize()
            Stepper("", value: $value, in: range)
                .labelsHidden()
                .controlSize(.mini)
        }
        .accessibilityLabel(title)
        .accessibilityValue("\(value)")
    }
}

#Preview {
    TimerPopover()
        .frame(maxWidth: .infinity)
        .padding()
        .background(Color.black)
}
