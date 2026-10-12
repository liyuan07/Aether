import SwiftUI
import AppKit
import SharedSupport

public struct ProfileWorkspaceView: View {
    @ObservedObject var store: ProfileStore
    let compact: Bool
    @State private var selected: String?
    @State private var query = ""
    @State private var searchQuery = ""
    @State private var assistant = false
    @State private var instruction = ""
    @State private var conversation = ""
    @State private var answer = "用自然语言添加、更新或整理资料。"
    @State private var showConfig = false
    @State private var endpoint = AppEnvironment.appDefaults.string(forKey: "profileAI.endpoint") ?? ""
    @State private var model = AppEnvironment.appDefaults.string(forKey: "profileAI.model") ?? ""
    @State private var key = ""
    @State private var reuseService = AppEnvironment.appDefaults.object(forKey: "profileAI.reuse") as? Bool ?? true
    @State private var versionDetail: String?
    @State private var renaming: String?
    @State private var categoryName = ""
    public init(store: ProfileStore, compact: Bool = false) { self.store = store; self.compact = compact; _selected = State(initialValue: compact ? nil : store.document.sections.first?.id) }
    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                if compact && selected != nil && searchQuery.isEmpty { Button { selected = nil } label: { Image(systemName: "chevron.left") }.help("返回资料目录") }
                Label("求职资料", systemImage: "person.text.rectangle").font(.title2.bold())
                Spacer()
                if compact {
                    Button("收起", systemImage: "sidebar.right") { ProfileModule.shared.collapse() }
                    Button("设置") { AppRouter.shared.send(.settings(.profile)) }
                } else {
                    Button("悬浮窗", systemImage: "rectangle.on.rectangle") { AppRouter.shared.send(.profile) }
                }
                Button { assistant.toggle(); if compact { ProfileModule.shared.setAssistantVisible(assistant) } } label: { Image(systemName: "sparkles") }.help("AI 助手")
            }.padding(.horizontal, 12).padding(.vertical, 10)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索分类、标题、字段或内容", text: $query)
                if !query.isEmpty { Button("清除") { query = ""; searchQuery = "" } }
            }.padding(10).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7)).padding(.horizontal, 16).padding(.bottom, 12)
            AutofillControls(controller: store.autofill, store: store)
            Divider()
            HStack(spacing: 0) {
                if !compact { directory.frame(width: 210); Divider() }
                ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        Color.clear.frame(height: 0).id("profile.top")
                        if store.document.sections.isEmpty { ContentUnavailableView("建立你的资料库", systemImage: "tray", description: Text("导入 OpenJobAutofill JSON，或创建自定义分类。")) }
                        ForEach(visibleSectionIDs, id: \.self) { id in
                            if let index = store.document.sections.firstIndex(where: { $0.id == id }) {
                                if compact && searchQuery.isEmpty && selected == nil { categoryCard(store.document.sections[index]) }
                                else { sectionView(sectionBinding(id)) }
                            }
                        }
                        if !searchQuery.isEmpty && !store.document.sections.contains(where: { s in s.entries.contains { store.document.matches(searchQuery, section: s, entry: $0) } }) { Text("未找到匹配条目，试试其他关键词。").foregroundStyle(.secondary).padding() }
                    }.padding(10)
                }.id(selected ?? "all")
                .onChange(of: searchQuery) { _, _ in proxy.scrollTo("profile.top", anchor: .top) }
                }
                if assistant { Divider(); assistantView.frame(width: compact ? 250 : 280) }
            }
            if !compact {
            Divider()
            HStack {
                if !compact {
                    Button("导入") { store.chooseImport() }.disabled(store.busy)
                    Button("导出") { store.exportFile() }
                }
                Spacer()
                Text("\(store.document.sections.count) 分类 · \(store.document.sections.reduce(0) { $0 + $1.entries.reduce(0) { $0 + $1.fields.count } }) 字段").font(.caption).foregroundStyle(.secondary)
            }.padding(8)
            }
            if !store.message.isEmpty { Text(store.message).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.bottom, 8) }
        }.tint(Color(nsColor: .controlAccentColor)).buttonStyle(.borderless).background(Color(nsColor: .windowBackgroundColor))
        .task(id: query) {
            if query.isEmpty { searchQuery = ""; return }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            searchQuery = query
        }
        .alert("修改分类名称", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("分类名称", text: $categoryName)
            Button("取消", role: .cancel) { renaming = nil }
            Button("确定") { if let id = renaming, let i = store.document.sections.firstIndex(where: { $0.id == id }), !categoryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { store.document.sections[i].title = categoryName }; renaming = nil }
        }
    }
    private var visibleSectionIDs: [String] {
        if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let selected { return store.document.sections.filter { $0.id == selected }.map(\.id) }
            return store.document.sections.map(\.id)
        }
        return store.document.sections.filter { section in section.entries.contains { store.document.matches(searchQuery, section: section, entry: $0) } }.map(\.id)
    }
    private func sectionBinding(_ id: String) -> Binding<ProfileSection> {
        Binding(get: { store.document.sections.first(where: { $0.id == id }) ?? ProfileSection(title: "") },
                set: { value in if let i = store.document.sections.firstIndex(where: { $0.id == id }) { store.document.sections[i] = value } })
    }
    private var directory: some View {
        VStack(spacing: 0) {
            HStack {
                Text("资料目录").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                Button { let section = ProfileSection(title: "新分类"); store.document.sections.append(section); selected = section.id; categoryName = section.title; renaming = section.id } label: { Image(systemName: "plus") }.help("新增分类")
            }.padding(10)
            ScrollView {
                VStack(spacing: 2) {
                    Button { query = ""; searchQuery = ""; selected = nil } label: { Text("全部资料").frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).padding(.horizontal, 8).contentShape(Rectangle()) }.buttonStyle(.plain)
                    ForEach(store.document.sections) { section in
                        HStack(spacing: 4) {
                            Button { query = ""; searchQuery = ""; selected = section.id } label: {
                                HStack(spacing: 4) { Text(section.title).lineLimit(1); Spacer(minLength: 2); Text("\(section.entries.count)").font(.caption).foregroundStyle(.tertiary) }.frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Menu {
                                Button("修改名称") { categoryName = section.title; renaming = section.id }
                                Button("删除分类", role: .destructive) { removeSection(section.id) }
                            } label: { Image(systemName: "ellipsis").font(.caption).foregroundStyle(.secondary) }.menuStyle(.borderlessButton).menuIndicator(.hidden).tint(Color(nsColor: .secondaryLabelColor)).fixedSize().frame(width: 18)
                        }.padding(.horizontal, 8).padding(.vertical, 2)
                            .background(selected == section.id ? Color(nsColor: .controlAccentColor).opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .contextMenu { Button("修改名称") { categoryName = section.title; renaming = section.id }; Button("删除分类", role: .destructive) { removeSection(section.id) } }
                    }
                }.padding(.horizontal, 6)
            }
        }.background(Color(nsColor: .textBackgroundColor))
    }
    private func removeSection(_ id: String) {
        store.document.sections.removeAll { $0.id == id }
        if selected == id { selected = store.document.sections.first?.id }
    }
    private func categoryCard(_ section: ProfileSection) -> some View {
        let fields = section.entries.flatMap(\.fields).filter { !$0.value.isEmpty }
        return Button { query = ""; searchQuery = ""; selected = section.id } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack { Text(section.title).font(.headline); Spacer(); Text("\(fields.count)").font(.subheadline.bold()).padding(.horizontal, 10).padding(.vertical, 5).background(Color.primary.opacity(0.06), in: Capsule()); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
                Text(fields.isEmpty ? "暂无内容 · 前往设置添加" : fields.prefix(5).map(\.label).joined(separator: "、")).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
        }.buttonStyle(.plain)
    }
    private func sectionView(_ section: Binding<ProfileSection>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if searchQuery.isEmpty || section.wrappedValue.entries.contains(where: { store.document.matches(searchQuery, section: section.wrappedValue, entry: $0) }) {
                HStack {
                    if compact { Text(section.wrappedValue.title).font(.headline) }
                    else { TextField("分类标题", text: section.title).font(.headline).textFieldStyle(.plain) }
                    Spacer()
                    if !compact {
                        Button { section.wrappedValue.entries.append(ProfileEntry(title: "新条目", fields: [ProfileField(label: "新字段")])) } label: { Image(systemName: "plus") }.help("新增条目")
                        Button(role: .destructive) { removeSection(section.wrappedValue.id) } label: { Image(systemName: "trash") }.help("删除分类；可从版本历史恢复")
                    }
                }
                if section.wrappedValue.entries.isEmpty { Text("暂无条目，点击右上角 + 添加。").font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 12) }
                ForEach(section.entries) { entry in
                    if store.document.matches(searchQuery, section: section.wrappedValue, entry: entry.wrappedValue) { entryView(entry, section: section) }
                }
            }
        }.disabled(store.busy)
    }
    private func entryView(_ entry: Binding<ProfileEntry>, section: Binding<ProfileSection>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if compact { ProfileCopyText(value: entry.wrappedValue.title, label: "条目标题") {}.font(.headline) }
                else { TextField("条目标题", text: entry.title).font(.headline).textFieldStyle(.plain) }
                Spacer(minLength: 0)
                if !compact { Button(role: .destructive) { section.wrappedValue.entries.removeAll { $0.id == entry.wrappedValue.id } } label: { Image(systemName: "trash") } }
            }
            if compact {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(entry.wrappedValue.fields.filter { !$0.value.isEmpty }) { field in
                        HStack(alignment: .top, spacing: 10) {
                            Text(field.label).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 104, alignment: .leading)
                            ProfileCopyText(value: field.value, label: field.label) {}.frame(maxWidth: .infinity, alignment: .leading)
                        }.padding(.vertical, 3)
                    }
                }
            } else {
                ProfileFieldEditor(fields: entry.fields).frame(height: min(320, CGFloat(entry.wrappedValue.fields.count * 30 + 28)))
                Button("添加字段", systemImage: "plus") { entry.wrappedValue.fields.append(ProfileField(label: "新字段")) }
            }
        }.padding(10).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.08)))
    }
    private var assistantView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Label("AI 编辑", systemImage: "sparkles").font(.headline); Spacer(); Button { showConfig.toggle(); if showConfig { key = ProfileKeychain.read() } } label: { Image(systemName: "gearshape") } }
            if showConfig {
                Toggle("复用提示词优化服务", isOn: $reuseService).onChange(of: reuseService) { _, value in AppEnvironment.appDefaults.set(value, forKey: "profileAI.reuse") }
                if reuseService { Text("地址、模型和密钥跟随提示词优化设置；编辑规则独立。").font(.caption).foregroundStyle(.secondary) }
                else {
                TextField("Chat Completions 完整接口 URL", text: $endpoint)
                TextField("模型名称", text: $model)
                SecureField("API Key（系统钥匙串）", text: $key)
                Button("保存 API 设置") {
                    do { try ProfileKeychain.save(key); AppEnvironment.appDefaults.set(endpoint, forKey: "profileAI.endpoint"); AppEnvironment.appDefaults.set(model, forKey: "profileAI.model"); showConfig = false; answer = "API 设置已保存。" } catch { answer = error.localizedDescription }
                }
                }
            }
            Text("发送时会将当前资料和请求发送到你配置的服务。密钥不进入导出文件或 Git。").font(.caption).foregroundStyle(.secondary)
            ScrollView { Text(answer).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            TextEditor(text: $instruction).frame(height: 100).overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            HStack {
                Button("发送", systemImage: "arrow.up") { send() }.buttonStyle(.borderedProminent).disabled(store.busy || instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if store.busy { ProgressView().controlSize(.small) }
                Button("新对话") { conversation = ""; answer = "已开始新对话。" }.disabled(store.busy)
            }
            Divider()
            Text("本机 Git 版本").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(store.revisions, id: \.self) { revision in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(revision).font(.caption).lineLimit(2)
                            HStack { Button("查看变更") { versionDetail = store.diff(revision) }; Button("恢复") { store.restore(revision) }.disabled(store.busy) }.font(.caption)
                        }
                    }
                }
            }.frame(maxHeight: 130)
        }.padding(14).background(.regularMaterial)
        .sheet(item: Binding(get: { versionDetail.map { VersionDetail(text: $0) } }, set: { versionDetail = $0?.text })) { detail in
            VStack(alignment: .leading) { Text("版本变更").font(.headline); ScrollView { Text(detail.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }; Button("关闭") { versionDetail = nil } }.padding(20).frame(width: 620, height: 460)
        }
    }
    private struct VersionDetail: Identifiable { let id = "diff"; let text: String }
    private func send() {
        let snapshot = store.document
        let request = conversation + "\n用户：" + instruction
        instruction = ""; store.busy = true; answer = "正在整理修改…"
        Task { @MainActor in
            defer { store.busy = false }
            do {
                let config: AIServiceConfiguration
                if reuseService {
                    guard let provider = AIServiceProvider.configuration else { throw ProfileError.message("提示词服务未就绪。") }
                    config = try provider()
                } else { config = AIServiceConfiguration(endpoint: endpoint, model: model, key: ProfileKeychain.read()) }
                let reply = try await ProfileAssistant.edit(document: snapshot, instruction: request, endpoint: config.endpoint, model: config.model, key: config.key)
                guard store.document == snapshot else { throw ProfileError.message("资料在请求期间发生变化，请重新发送。") }
                if let question = reply.question, !question.isEmpty { answer = question; conversation = request + "\n助手：" + question }
                else if !(reply.operations ?? []).isEmpty { let result = try reply.applying(to: snapshot); try store.commit(result, reason: "AI 编辑资料"); answer = reply.summary; conversation = ""; store.message = "AI 修改已保存，页面已刷新。" }
                else { answer = reply.summary }
            } catch { answer = error.localizedDescription }
        }
    }
}
