import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SharedSupport

/// Compact local todo page with optional deadlines.
struct MemoWorkspaceView: View {
    @ObservedObject var model: MemoModel
    @State private var draggingID: UUID?
    @State private var dropTargetID: UUID?
    @State private var showingDeadlinePicker = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                composer
                draftPreview
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if let message = model.calendarMessage {
                        HStack(spacing: 6) {
                            Image(systemName: "calendar.badge.exclamationmark")
                            Text(message)
                            Spacer()
                            Button(message == "日历未授权" ? "授权" : "重试") {
                                Task {
                                    if message == "日历未授权" { await MemoModule.shared.requestCalendarAccess() }
                                    else { await model.synchronizePending() }
                                }
                            }.buttonStyle(.borderless)
                        }
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(AetherTheme.subtleFill, in: RoundedRectangle(cornerRadius: AetherTheme.controlRadius))
                    }
                    if let message = model.storageMessage {
                        Label(message, systemImage: "internaldrive.badge.exclamationmark")
                            .font(.system(size: 11)).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if model.sortedItems.isEmpty {
                        emptyState
                    } else {
                        LazyVStack(spacing: 2) {
                            ForEach(model.sortedItems) { item in taskRow(item) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { titleFocused = true }
        .task { await model.activate() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.synchronizePending() }
        }
    }

    private var composer: some View {
        HStack(spacing: 5) {
            TextField("记一笔，如「明天14点开会」", text: $model.draftTitle)
                .font(.system(size: 12))
                .textFieldStyle(.plain)
                .focused($titleFocused)
                .onSubmit(add)
                .accessibilityIdentifier("memo.title")
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(AetherTheme.cardBackground, in: RoundedRectangle(cornerRadius: AetherTheme.controlRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: AetherTheme.controlRadius, style: .continuous).strokeBorder(AetherTheme.cardBorder, lineWidth: 0.5))

            Button {
                showingDeadlinePicker = true
            } label: {
                Image(systemName: model.draftHasDeadline ? "calendar.badge.clock" : "calendar")
                    .font(.system(size: 11.5))
                    .foregroundStyle(model.draftHasDeadline ? Color.accentColor : Color.secondary)
                    .frame(width: 24, height: 24)
                    .background(model.draftHasDeadline ? Color.accentColor.opacity(0.14) : AetherTheme.subtleFill, in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help(model.draftHasDeadline ? "修改截止时间" : "设置截止时间")
            .accessibilityLabel(model.draftHasDeadline ? "修改截止时间" : "设置截止时间")
            .popover(isPresented: $showingDeadlinePicker, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("截止时间").font(.system(size: 13, weight: .semibold))
                    DatePicker("截止时间", selection: $model.draftDeadline, displayedComponents: [.date, .hourAndMinute])
                        .datePickerStyle(.compact)
                    HStack {
                        if model.draftHasDeadline {
                            Button("清除", role: .destructive) {
                                model.draftHasDeadline = false
                                showingDeadlinePicker = false
                            }
                        }
                        Spacer()
                        Button("完成") {
                            model.draftHasDeadline = true
                            showingDeadlinePicker = false
                        }.buttonStyle(.borderedProminent)
                    }
                }
                .padding(12)
            }

            Menu {
                ForEach(MemoSortMode.allCases, id: \.self) { mode in
                    Button { model.setSortMode(mode) } label: {
                        if model.sortMode == mode { Label(mode.title, systemImage: "checkmark") }
                        else { Text(mode.title) }
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(AetherTheme.subtleFill, in: RoundedRectangle(cornerRadius: 5))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(model.sortMode.title).accessibilityLabel("排序")

            Button(action: add) {
                Image(systemName: "plus")
                    .font(.system(size: 11.5, weight: .semibold))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("memo.add")
            .help("添加待办")
        }
    }

    @ViewBuilder
    private var draftPreview: some View {
        switch model.draftResolution {
        case .none:
            EmptyView()
        case .needsReview(let reason):
            Label("请确认时间", systemImage: "exclamationmark.triangle")
                .help(reason)
                .font(.caption).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        case .scheduled:
            VStack(alignment: .leading, spacing: 4) {
                Label(model.draftPreviewTitle, systemImage: "calendar.badge.clock")
                    .font(.caption)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "checklist").font(.title2).foregroundStyle(.tertiary)
            Text("暂时没有待办")
        }
        .frame(maxWidth: .infinity).padding(.vertical, 28)
        .foregroundStyle(.secondary)
    }

    private func taskRow(_ item: MemoItem) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
                .contentShape(Rectangle())
                .onDrag {
                    draggingID = item.id
                    return NSItemProvider(object: item.id.uuidString as NSString)
                }
                .help("拖动排序")
                .accessibilityLabel("拖动排序")
            Button { model.complete(item) } label: {
                Image(systemName: model.completingIDs.contains(item.id) ? "hourglass" : "circle")
                    .font(.system(size: 14)).foregroundStyle(.secondary)
                    .padding(.top, 1)
            }
            .buttonStyle(.plain)
            .disabled(model.completingIDs.contains(item.id))
            .help("完成并取消关联日程")
            .accessibilityLabel("完成并取消日程：\(item.title)")

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.system(size: 12.5, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                if let schedule = model.schedule(for: item) {
                    Label(schedule.summary, systemImage: "calendar")
                        .font(.system(size: 10.5))
                        .foregroundStyle(schedule.end < Date() ? .orange : .secondary)
                } else if let deadline = item.deadline {
                    Label {
                        Text(deadline, format: .dateTime.month().day().hour().minute())
                    } icon: {
                        Image(systemName: "calendar")
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(deadline < Date() ? .orange : .secondary)
                }
            }
            Spacer(minLength: 0)
            if model.schedule(for: item) != nil {
                Image(systemName: model.syncedIDs.contains(item.id) ? "checkmark" : "clock")
                    .font(.system(size: 10)).foregroundStyle(.tertiary)
                    .help(model.syncedIDs.contains(item.id) ? "已同步日历" : "等待同步日历")
                    .accessibilityLabel(model.syncedIDs.contains(item.id) ? "已同步日历" : "等待同步日历")
            }
        }
        .padding(.vertical, 6)
        .background(dropTargetID == item.id ? Color.accentColor.opacity(0.08) : .clear)
        .onDrop(of: [.text], delegate: MemoDropDelegate(target: item.id, model: model,
                                                        draggingID: $draggingID, targetID: $dropTargetID))
        .contextMenu {
            Button("上移") { model.move(item, by: -1) }
                .disabled(model.sortedItems.first?.id == item.id)
            Button("下移") { model.move(item, by: 1) }
                .disabled(model.sortedItems.last?.id == item.id)
        }
        .overlay(alignment: .bottom) { AetherTheme.hairline.frame(height: 0.5) }
    }

    private func add() {
        guard model.addDraft() else { return }
        titleFocused = true
    }
}

private struct MemoDropDelegate: DropDelegate {
    let target: UUID
    let model: MemoModel
    @Binding var draggingID: UUID?
    @Binding var targetID: UUID?

    func validateDrop(info: DropInfo) -> Bool { draggingID != nil }
    func dropEntered(info: DropInfo) { if draggingID != nil { targetID = target } }
    func dropExited(info: DropInfo) { if targetID == target { targetID = nil } }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool {
        guard let id = draggingID else { return false }
        model.move(id, to: target)
        draggingID = nil
        targetID = nil
        return true
    }
}
