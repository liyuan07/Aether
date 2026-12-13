import SwiftUI
import SharedSupport

struct ProfileSettingsView: View {
    private enum Section: String, CaseIterable, Identifiable {
        case ai = "AI 模型", data = "资料管理"
        var id: String { rawValue }
        var icon: String { self == .ai ? "sparkles" : "person.text.rectangle" }
    }
    @ObservedObject var store: ProfileStore
    @State private var section: Section = .ai
    var body: some View {
        SettingsContent("求职资料", subtitle: "配置 AI 模型与本机求职资料库。") {
            VStack(spacing: 0) {
                HStack(spacing: 3) {
                    ForEach(Section.allCases) { item in
                        Button { section = item } label: {
                            Label(item.rawValue, systemImage: item.icon)
                                .font(.system(size: 12, weight: section == item ? .semibold : .regular))
                                .frame(maxWidth: .infinity).padding(.vertical, 5)
                                .background(section == item ? AetherTheme.cardBackground : .clear,
                                            in: RoundedRectangle(cornerRadius: AetherTheme.controlRadius))
                                .foregroundStyle(section == item ? Color.primary : Color.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3).background(AetherTheme.subtleFill, in: RoundedRectangle(cornerRadius: AetherTheme.cardRadius))
                .padding(.horizontal, SettingsLayout.pageInset).padding(.vertical, 8)
                Divider()
                switch section {
                case .ai:
                    SettingsForm {
                        ForEach(ProfileAIUse.allCases) { use in ProfileAIServiceEditor(use: use) }
                    }
                case .data:
                    ProfileWorkspaceView(store: store)
                }
            }
        }
    }
}

private struct ProfileAIServiceEditor: View {
    let use: ProfileAIUse
    @State private var endpoint = ""
    @State private var model = ""
    @State private var key = ""
    @State private var message = ""
    @State private var testing = false
    @State private var connectionTask: Task<Void, Never>?
    var body: some View {
        SettingsGroup(use.title) {
            Text(use == .assistant ? "用于侧边栏对话，按你的要求补充或更新个人资料。发送当前资料与编辑请求。" : "用于识别网页字段并匹配本机资料。仅发送脱敏后的字段结构与资料目录。")
                .font(.callout).foregroundStyle(.secondary)
            SettingsField("服务地址") {
                TextField("https://api.example.com/v1", text: $endpoint).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier(use.prefix + ".endpoint").disabled(testing)
            }
            SettingsField("模型名称") {
                TextField("服务商提供的模型 ID", text: $model).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier(use.prefix + ".model").disabled(testing)
            }
            SettingsField("API 密钥") {
                SecureField("本机无鉴权服务可留空", text: $key).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier(use.prefix + ".key").disabled(testing)
            }
            Text("支持兼容 Chat Completions 的接口，可填根地址、/v1 地址或完整接口地址。密钥保存在本机文件，无需系统密码。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("保存设置") {
                    do {
                        try ProfileAIConfiguration.save(AIServiceConfiguration(endpoint: endpoint, model: model, key: key), for: use)
                        message = "\(use.title)设置已保存。"
                    } catch { message = error.localizedDescription }
                }.buttonStyle(.borderedProminent).disabled(testing)
                if testing {
                    ProgressView().controlSize(.small)
                    Button("取消测试") { connectionTask?.cancel() }
                } else {
                    Button("测试连接") { testConnection() }
                        .accessibilityIdentifier(use.prefix + ".testConnection")
                }
            }
            Text(message).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("测试当前输入的配置，无需先保存；仅发送一条测试消息，服务可能计费。")
                .font(.caption).foregroundStyle(.secondary)
        }.task {
            do {
                let config = try ProfileAIConfiguration.load(use)
                endpoint = config.endpoint; model = config.model; key = config.key
            } catch { message = error.localizedDescription }
        }.onDisappear { connectionTask?.cancel() }
    }
    private func testConnection() {
        let draft = AIServiceConfiguration(endpoint: endpoint, model: model, key: key)
        testing = true; message = "正在测试连接…"
        connectionTask = Task { @MainActor in
            defer { testing = false; connectionTask = nil }
            do {
                try await ProfileAIConfiguration.testConnection(draft)
                message = "连接成功，模型已返回有效响应。"
            } catch is CancellationError {
                message = "已取消测试。"
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
