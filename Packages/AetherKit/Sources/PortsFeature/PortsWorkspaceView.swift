import SwiftUI
import SharedSupport
import WhatPortCore

struct PortsSummaryView: View {
    @ObservedObject var model: PortsModel
    var body: some View {
        Button { AppRouter.shared.send(.settings(.ports)) } label: {
            AetherCard(padding: 10) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: "cable.connector")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.tint)
                        Text("端口与供电").font(.system(size: 12, weight: .semibold))
                        Spacer()
                        if model.lastUpdated != nil {
                            StatusPill("\(model.manager.activePortCount)/\(model.manager.portCount) 活动",
                                       color: model.manager.activePortCount > 0 ? .green : .secondary)
                        }
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                    }
                    if model.lastUpdated == nil {
                        Text("正在读取端口…").font(.system(size: 11)).foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 6) {
                            metricTile(label: "输入", value: PortPresentation.power(model.manager.ports, direction: .incoming), icon: "bolt.fill", tint: .green)
                            metricTile(label: "输出", value: PortPresentation.power(model.manager.ports, direction: .outgoing), icon: "arrow.up.right", tint: .orange)
                        }
                        let names = model.manager.ports.filter(\.isActive).compactMap(\.deviceName)
                        if !names.isEmpty {
                            Text(names.joined(separator: " · "))
                                .font(.system(size: 10.5)).lineLimit(1).foregroundStyle(.secondary)
                        }
                        if let caveat = capabilityNote(model.manager) {
                            Text(caveat).font(.system(size: 10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("ports.summary")
    }

    private func metricTile(label: String, value: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
            Text(label).font(.system(size: 10.5)).foregroundStyle(.secondary)
            Spacer(minLength: 2)
            Text(value).font(.system(size: 11.5, weight: .semibold)).monospacedDigit()
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(AetherTheme.subtleFill, in: RoundedRectangle(cornerRadius: AetherTheme.controlRadius, style: .continuous))
    }
}

func capabilityNote(_ manager: PortManager) -> String? {
    switch manager.confirmedPortDataTier {
    case .unknown: return nil
    case .full: return nil
    case .thunderboltOnly: return "此 Mac 仅提供部分端口信息；PD 合约、通道及控制器计数可能不可用。"
    case .none:
        return manager.thunderboltControllerPresentButSilent
            ? "检测到 Thunderbolt 控制器，但系统尚未提供端口列表。"
            : "系统未提供可识别的端口信息。"
    }
}

struct PortsWorkspaceView: View {
    @ObservedObject var model: PortsModel
    @State private var selection: Int?
    @State private var showingInfo = false
    var body: some View {
        SettingsContent("端口与设备", subtitle: "查看连接状态、供电与链路信息。") {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Circle().fill(model.collecting ? Color.green : Color.secondary).frame(width: 6, height: 6)
                        Text(model.collecting ? "实时采集中" : "采集已暂停").accessibilityIdentifier("ports.sampling-status")
                        Text("· \(model.manager.ports.count) 个端口").foregroundStyle(.tertiary)
                        Spacer()
                        Button { showingInfo.toggle() } label: { Image(systemName: "info.circle") }
                            .buttonStyle(.plain)
                            .help("数据说明")
                            .popover(isPresented: $showingInfo, arrowEdge: .bottom) {
                                Text("协商速率表示链路能力，实际速度取决于设备与负载。仅在查看时采集，历史仅保留在内存，无法读取的项目显示不可用。")
                                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(width: 260).padding(10)
                            }
                    }
                    if model.lastUpdated != nil && !model.phyAvailable { Text("此 Mac 当前未提供通道状态读数。") }
                    if model.sleeping { Text("系统休眠，采集已暂停。") }
                    if let note = capabilityNote(model.manager) { Text(note) }
                }
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .padding(.horizontal, SettingsLayout.pageInset).padding(.vertical, 7)
                Divider()
                if model.lastUpdated == nil {
                    ProgressView("正在读取端口…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.manager.ports.isEmpty {
                    ContentUnavailableView("端口信息不可用", systemImage: "cable.connector", description: Text(capabilityNote(model.manager) ?? "系统未提供端口数据。"))
                } else {
                    HStack(spacing: 0) {
                        ScrollView {
                            VStack(spacing: 4) {
                                ForEach(model.manager.ports) { port in
                                    let isSelected = selection == port.id
                                    Button { selection = port.id } label: {
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 4) {
                                                Text(PortPresentation.name(port)).font(.system(size: 12, weight: .semibold))
                                                Spacer(minLength: 4)
                                                Circle().fill(port.isActive ? Color.green : Color.secondary.opacity(0.3)).frame(width: 6, height: 6)
                                            }
                                            Text(port.deviceName ?? PortPresentation.summary(port, phase: model.manager.lifecyclePhases[port.id]))
                                                .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                                                .help(PortPresentation.summary(port, phase: model.manager.lifecyclePhases[port.id]))
                                            if let power = port.power {
                                                Text(WattsFormat.string(power.watts))
                                                    .font(.system(size: 10.5, weight: .medium)).monospacedDigit()
                                                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                            }
                                        }
                                        .padding(.horizontal, 9).padding(.vertical, 7)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(
                                            isSelected ? AetherTheme.selectedFill : AetherTheme.cardBackground,
                                            in: RoundedRectangle(cornerRadius: AetherTheme.controlRadius + 1, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: AetherTheme.controlRadius + 1, style: .continuous)
                                                .strokeBorder(isSelected ? Color.accentColor.opacity(0.55) : AetherTheme.cardBorder, lineWidth: isSelected ? 0.75 : 0.5)
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(8)
                        }
                        .frame(width: 158)
                        Divider()
                        if let port = model.manager.ports.first(where: { $0.id == selection }) {
                            PortDetailView(port: port, powerHistory: model.history.points[port.id] ?? [], powerMeteringAvailable: model.manager.powerMeteringAvailable, isCharging: model.manager.isCharging, fullyCharged: model.manager.fullyCharged, chargingStatus: model.manager.chargingStatus, reducedDetail: model.manager.portDataTier == .thunderboltOnly || !model.phyAvailable)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ContentUnavailableView("选择端口", systemImage: "cable.connector")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            }
            .onChange(of: model.lastUpdated) { _, _ in
                if selection == nil { selection = model.manager.ports.first?.id }
            }
        }
        .accessibilityIdentifier("ports.details")
    }
}
