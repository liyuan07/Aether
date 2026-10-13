import SwiftUI
import SharedSupport

struct ProfileSettingsView: View {
    @ObservedObject var store: ProfileStore
    var body: some View {
        TabView {
            ProfileAISettingsView().tabItem { Label("AI 模型", systemImage: "sparkles") }
            ProfileWorkspaceView(store: store).tabItem { Label("资料管理", systemImage: "person.text.rectangle") }
        }.padding(12)
    }
}

private struct ProfileAISettingsView: View {
    var body: some View {
        SettingsContent("求职资料 AI 模型", subtitle: "补充资料与网页填写分别配置，保存后立即生效。") {
            SettingsForm {
                ForEach(ProfileAIUse.allCases) { use in ProfileAIServiceEditor(use: use) }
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
    var body: some View {
        SettingsGroup(use.title) {
            Text(use == .assistant ? "用于侧边栏对话，按你的要求补充或更新个人资料。发送当前资料与编辑请求。" : "用于识别网页字段并匹配本机资料。仅发送脱敏后的字段结构与资料目录。")
                .font(.callout).foregroundStyle(.secondary)
            SettingsField("服务地址") {
                TextField("https://api.example.com/v1", text: $endpoint).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier(use.prefix + ".endpoint")
            }
            SettingsField("模型名称") {
                TextField("服务商提供的模型 ID", text: $model).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier(use.prefix + ".model")
            }
            SettingsField("API 密钥") {
                SecureField("本机无鉴权服务可留空", text: $key).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier(use.prefix + ".key")
            }
            Text("支持兼容 Chat Completions 的接口，可填根地址、/v1 地址或完整接口地址。密钥保存在系统钥匙串。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("保存设置") {
                    do {
                        try ProfileAIConfiguration.save(AIServiceConfiguration(endpoint: endpoint, model: model, key: key), for: use)
                        message = "\(use.title)设置已保存。"
                    } catch { message = error.localizedDescription }
                }.buttonStyle(.borderedProminent)
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }.task {
            do {
                let config = try ProfileAIConfiguration.load(use)
                endpoint = config.endpoint; model = config.model; key = config.key
            } catch { message = error.localizedDescription }
        }
    }
}
