import SwiftUI
import SharedSupport

struct AutofillControls: View {
    @ObservedObject var controller: BrowserAutofill
    @ObservedObject var store: ProfileStore
    @State private var expanded = false
    @State private var help = false
    @State private var configurationError = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { expanded.toggle() } label: { Label("网页填写", systemImage: "\(expanded ? "chevron.down" : "chevron.right")") }
                Spacer()
                if controller.busy { ProgressView().controlSize(.small); Button("停止") { controller.cancel() } }
            }
            if expanded {
                HStack {
                    Picker("浏览器", selection: $controller.browser) { ForEach(AutofillBrowser.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().frame(maxWidth: 170)
                    Button("选择当前页面") { controller.selectTarget() }
                    Spacer(minLength: 0)
                    Button { help = true } label: { Image(systemName: "questionmark.circle") }.help("浏览器权限与使用说明")
                }.disabled(controller.busy)
                Text(controller.targetTitle).font(.caption).lineLimit(2).textSelection(.enabled)
                HStack {
                    Toggle("AI 识别字段", isOn: $controller.useAI).toggleStyle(.checkbox).disabled(controller.busy)
                    Spacer()
                    Button("清除标记") { controller.clearMarks() }.disabled(controller.busy)
                    Button("开始填写") { start() }.buttonStyle(.borderedProminent).disabled(controller.busy || store.busy)
                }
                if controller.busy { ProgressView(value: Double(controller.progress), total: 100) }
                Text(configurationError.isEmpty ? controller.status : configurationError).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.horizontal, 14).padding(.vertical, 8)
        .sheet(isPresented: $help) {
            VStack(alignment: .leading, spacing: 14) {
                Text("网页填写").font(.title2.bold())
                Text("1. 在 Chrome、Edge 或 Brave 打开招聘表单。\n2. 在浏览器菜单“查看 → 开发者”启用“允许来自 Apple 事件的 JavaScript”，并允许系统提示的 Aether 自动化权限。\n3. 点击“选择当前页面”，核对标题，再点击“开始填写”。\n4. 绿色为已填写，橙色为待处理。检查后手动提交；进入下一页后重新选择页面。")
                Text("默认使用本地规则。启用 AI 时复用资料助手的服务配置，仅发送字段结构与已脱敏的资料字段目录；密钥保留在 Aether。复杂控件、跨域内嵌表单和附件上传可能需要手动处理。停止会保留已填内容。").font(.callout).foregroundStyle(.secondary)
                Button("知道了") { help = false }.buttonStyle(.borderedProminent)
            }.padding(24).frame(width: 460)
        }
    }
    private func start() {
        configurationError = ""
        do {
            let config: AIServiceConfiguration?
            if controller.useAI {
                if AppEnvironment.appDefaults.object(forKey: "profileAI.reuse") as? Bool ?? true {
                    guard let provider = AIServiceProvider.configuration else { throw ProfileError.message("请先配置提示词优化的 AI 服务。") }
                    config = try provider()
                } else {
                    config = AIServiceConfiguration(endpoint: AppEnvironment.appDefaults.string(forKey: "profileAI.endpoint") ?? "", model: AppEnvironment.appDefaults.string(forKey: "profileAI.model") ?? "", key: ProfileKeychain.read())
                }
            } else { config = nil }
            controller.start(document: store.document, configuration: config)
        } catch { configurationError = error.localizedDescription }
    }
}
