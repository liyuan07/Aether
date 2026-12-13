import SharedSupport
import SwiftUI

struct PromptSettingsView: View {
    @ObservedObject var model: PromptModel
    @State private var showingEndpointHelp = false
    @State private var showingPrivacyHelp = false

    var body: some View {
        SettingsContent("提示词优化", subtitle: "连接兼容 OpenAI Chat Completions 的模型服务，管理本地历史与系统指令。") {
            VStack(spacing: 0) {
                SettingsForm {
                    HStack(alignment: .top, spacing: 12) {
                        SettingsGroup {
                            SettingsField("服务地址") {
                                TextField("Base URL", text: $model.draftConfiguration.baseURL, prompt: Text("https://api.example.com/v1"))
                                    .textFieldStyle(.roundedBorder)
                                    .accessibilityIdentifier("prompt.settings.baseURL")
                                    .labelsHidden()
                            }
                            SettingsField("模型名称") {
                                TextField("模型名称", text: $model.draftConfiguration.model, prompt: Text("模型 ID"))
                                    .textFieldStyle(.roundedBorder)
                                    .accessibilityIdentifier("prompt.settings.model")
                                    .labelsHidden()
                            }
                            SettingsField("API 密钥") {
                                SecureField("API Key", text: $model.draftAPIKey, prompt: Text("本地服务可留空"))
                                    .textFieldStyle(.roundedBorder)
                                    .accessibilityIdentifier("prompt.settings.apiKey")
                                    .labelsHidden()
                            }
                        } header: {
                            HStack {
                                Text("模型服务连接")
                                Spacer()
                                AetherIconButton("info.circle", help: "了解接口与密钥安全") {
                                    showingEndpointHelp.toggle()
                                }
                                .popover(isPresented: $showingEndpointHelp, arrowEdge: .bottom) {
                                    Text("支持兼容 OpenAI Chat Completions 的接口，可填根地址、/v1 或完整 /chat/completions 地址。API Key 仅保存在本机 0600 私有文件，修改后需点击“保存设置”。")
                                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(width: 280).padding(12)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)

                        SettingsGroup {
                            SettingsToggleRow("保存优化历史", description: "记录原文、结果与模型", isOn: $model.draftConfiguration.saveHistory)
                                .accessibilityIdentifier("prompt.settings.saveHistory")
                            SettingsRow("最多保留") {
                                TextField("历史记录条数", value: $model.draftConfiguration.historyLimit, format: .number.grouping(.never))
                                    .labelsHidden()
                                    .textFieldStyle(.roundedBorder).frame(width: 58)
                                    .accessibilityIdentifier("prompt.settings.historyLimit")
                                Text("条").foregroundStyle(.secondary)
                                Stepper("调整历史记录条数", value: $model.draftConfiguration.historyLimit, in: 1...1000)
                                    .labelsHidden().controlSize(.small)
                            }
                            .disabled(!model.draftConfiguration.saveHistory)
                        } header: {
                            HStack {
                                Text("本地历史与隐私")
                                Spacer()
                                AetherIconButton("lock.shield", help: "了解数据发送范围") {
                                    showingPrivacyHelp.toggle()
                                }
                                .popover(isPresented: $showingPrivacyHelp, arrowEdge: .bottom) {
                                    Text("点击优化时，仅发送原始提示词与优化指令至你配置的服务。Aether 不会自动读取剪贴板，也不会上传历史列表。")
                                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(width: 260).padding(12)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }

                    SettingsGroup {
                        TextEditor(text: $model.draftConfiguration.systemPrompt)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(minHeight: 170, idealHeight: 200)
                            .padding(6)
                            .scrollContentBackground(.hidden)
                            .background(AetherTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: AetherTheme.controlRadius, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: AetherTheme.controlRadius, style: .continuous).strokeBorder(AetherTheme.cardBorder, lineWidth: 0.5))
                            .padding(.vertical, 8)
                            .accessibilityLabel("优化指令")
                            .accessibilityIdentifier("prompt.settings.systemPrompt")
                    } header: {
                        HStack {
                            Text("优化指令（系统提示词）")
                            Spacer()
                            Button("恢复默认") { model.restoreDefaultInstruction() }
                                .buttonStyle(.borderless)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("prompt.settings.restoreDefault")
                        }
                    }
                }
                Divider()
                settingsFooter
            }
        }
    }

    private var settingsFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error = model.configurationLoadError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                Button("重新读取设置") { model.reloadConfiguration() }
                    .accessibilityIdentifier("prompt.settings.reload")
            }
            if let message = model.settingsMessage {
                Label(message, systemImage: model.settingsSaveFailed ? "exclamationmark.triangle" : "checkmark.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(model.settingsSaveFailed ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .accessibilityIdentifier("prompt.settings.status")
            }
            HStack(spacing: 12) {
                Button { AppRouter.shared.send(.prompt) } label: {
                    Label("打开提示词优化", systemImage: "sparkles")
                }.accessibilityIdentifier("prompt.settings.openWorkspace")
                Spacer(minLength: 0)
                Button("保存设置") { model.saveSettings() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("prompt.settings.save")
            }

        }.padding(.horizontal, SettingsLayout.pageInset).padding(.vertical, 9)
    }
}
