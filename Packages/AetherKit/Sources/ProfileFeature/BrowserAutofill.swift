import AppKit
import SharedSupport

public enum AutofillBrowser: String, CaseIterable, Identifiable {
    case chrome = "Google Chrome", edge = "Microsoft Edge", brave = "Brave Browser"
    public var id: String { rawValue }
    var bundleID: String {
        switch self { case .chrome: "com.google.Chrome"; case .edge: "com.microsoft.edgemac"; case .brave: "com.brave.Browser" }
    }
}

struct AutofillTarget: Equatable {
    let window: Int
    let tab: Int
    let url: String
    let title: String
}

struct AutofillSnapshot: Decodable {
    var run: String
    var done: Bool
    var result: Result?
    var state: State?
    var requests: [Request]
    struct Result: Decodable { var ok: Bool; var filled: Int?; var failed: Int?; var skipped: Int?; var reason: String?; var aiUsage: AIUsage?
        struct AIUsage: Decodable { var message: String? }
    }
    struct State: Decodable {
        var autofillProgress: Progress?
        struct Progress: Decodable { var stage: String?; var detail: String?; var percent: Int? }
    }
    struct Request: Decodable { var id: String; var messages: [[String: String]] }
}

/// Runs Apple Events off the UI thread. Pins both the tab ID and its URL.
actor AutofillBrowserDriver {
    func target(_ browser: AutofillBrowser) throws -> AutofillTarget {
        let text = try run("""
        tell application id "\(browser.bundleID)"
          if (count of windows) is 0 then error "NO_WINDOW"
          set w to front window
          set t to active tab of w
          return (id of w as text) & linefeed & (id of t as text) & linefeed & (URL of t) & linefeed & (title of t)
        end tell
        """)
        let parts = text.split(separator: "\n", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, let window = Int(parts[0]), let tab = Int(parts[1]),
              let url = URL(string: parts[2]), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else {
            throw ProfileError.message("请先在浏览器打开招聘网站的表单页面。")
        }
        return AutofillTarget(window: window, tab: tab, url: parts[2], title: parts[3])
    }
    func execute(_ script: String, browser: AutofillBrowser, target: AutofillTarget) throws -> String {
        try run("""
        tell application id "\(browser.bundleID)"
          set w to first window whose id is \(target.window)
          set t to first tab of w whose id is \(target.tab)
          if (URL of t) is not \(Self.literal(target.url)) then error "PAGE_CHANGED"
          tell t to execute javascript \(Self.literal(script))
        end tell
        """)
    }
    nonisolated static func literal(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
    private func run(_ source: String) throws -> String {
        var error: NSDictionary?
        guard let script = NSAppleScript(source: "with timeout of 8 seconds\n" + source + "\nend timeout") else { throw ProfileError.message("浏览器脚本无法创建。") }
        let result = script.executeAndReturnError(&error)
        if let error {
            let number = error[NSAppleScript.errorNumber] as? Int
            if let profile = AppEnvironment.resourceProfile {
                try? Data(String(number ?? 0).utf8).write(to: profile.directory.appendingPathComponent("browser-error-code.txt"), options: .atomic)
            }
            if number == -1712 { throw ProfileError.message("浏览器连接超时，请确认目标浏览器已响应，再重新选择页面。首次使用时请处理系统的自动化权限提示。") }
            // Chromium reports kJavaScriptUnsupported as 12. It is distinct from macOS automation denial.
            if number == 12 { throw ProfileError.message("浏览器尚未允许 Apple 事件中的 JavaScript。请在浏览器菜单“显示 → 开发者”中勾选该项，再开始填写。") }
            if number == -1743 { throw ProfileError.message("Aether 尚未获得浏览器自动化权限，请在“系统设置 → 隐私与安全性 → 自动化”中允许访问所选浏览器。") }
            // Do not include AppleScript diagnostics: they can contain injected profile values.
            throw ProfileError.message("无法操作目标页面。请保持原标签页打开，允许 Aether 的“自动化”权限，并在浏览器菜单“查看 → 开发者”中启用“允许来自 Apple 事件的 JavaScript”。页面跳转后请重新选择目标。")
        }
        return result.stringValue ?? ""
    }
}

struct AutofillPayload {
    static func profile(_ document: ProfileDocument) throws -> String {
        try document.validate()
        var sections: [String: Any] = [:]
        for (index, section) in document.sections.enumerated() {
            sections["section-\(index)"] = ["title": section.title, "kind": "repeat", "items": section.entries.map { entry in
                ["title": entry.title, "values": [String: String](), "custom": entry.fields.filter { !$0.value.isEmpty }.map { ["label": $0.label, "value": $0.value] }] as [String: Any]
            }]
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: ["schemaVersion": 2, "sections": sections, "customSections": []]), as: UTF8.self)
    }
    static func script(document: ProfileDocument, run: String, ai: Bool) throws -> String {
        func resource(_ name: String) throws -> String {
            guard let url = Bundle.module.url(forResource: name, withExtension: "js") else { throw ProfileError.message("填写引擎资源缺失，请重新安装 Aether。") }
            return try String(contentsOf: url, encoding: .utf8)
        }
        let runtime = try resource("AutofillRuntime")
            .replacingOccurrences(of: "AETHER_RUN_ID", with: jsonString(run))
            .replacingOccurrences(of: "AETHER_USE_AI", with: ai ? "true" : "false")
            .replacingOccurrences(of: "AETHER_PROFILE", with: profile(document))
        return """
        (() => {
        \(runtime)
        \(try resource("AutofillMapping"))
        delete window.__OJAF_AUTOFILL_VERSION__;
        \(try resource("AutofillEngine").replacingOccurrences(of: "AETHER_USE_AI", with: ai ? "true" : "false"))
        window.__OJAF_AUTOFILL_MESSAGE_HANDLER__({type:"OJAF_START_AUTOFILL"},null,response => {
          aetherSession.result = response.ok ? response.data : {ok:false,reason:"填写失败"};
          aetherSession.done = true;
          aetherSession.dispose();
        });
        return "AETHER_STARTED";
        })()
        """
    }
    static func jsonString(_ value: String) -> String {
        String(decoding: try! JSONEncoder().encode(value), as: UTF8.self)
    }
    /// Remove known values even if a site's labels/headings contain them. Current input
    /// values and nearby text are omitted by the JS metadata allowlist before this step.
    static func redacted(_ messages: [[String: String]], document: ProfileDocument) -> [[String: String]] {
        let values = Set(document.sections.flatMap { section in section.entries.flatMap { entry in
            entry.fields.map(\.value) + (entry.title == section.title ? [] : [entry.title])
        }}).filter { $0.count >= 2 }.sorted { $0.count > $1.count }
        return messages.map { message in
            var result = message
            if var content = result["content"] {
                for value in values { content = content.replacingOccurrences(of: value, with: "【本机资料值】") }
                result["content"] = content
            }
            return result
        }
    }
}

@MainActor public final class BrowserAutofill: ObservableObject {
    @Published public var browser: AutofillBrowser = .chrome
    @Published public var useAI = false
    @Published public private(set) var targetTitle = "尚未选择页面"
    @Published public private(set) var status = "打开招聘表单后，选择页面并开始填写。最终提交由你完成。"
    @Published public private(set) var busy = false
    @Published public private(set) var progress = 0
    private var target: AutofillTarget?
    private var targetBrowser: AutofillBrowser?
    private let driver = AutofillBrowserDriver()
    private var task: Task<Void, Never>?
    private var selectionID: UUID?
    private var runID: String?
    public init() {}
    public func selectTarget() {
        guard !busy else { return }
        target = nil; targetBrowser = nil; targetTitle = "正在选择页面…"
        let selection = UUID(); selectionID = selection
        let browser = browser
        Task {
            do {
                guard NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).first != nil else { throw ProfileError.message("请先打开 \(browser.rawValue) 和招聘表单。") }
                let value = try await driver.target(browser)
                guard self.browser == browser, selectionID == selection else { return }
                target = value; targetBrowser = browser
                targetTitle = value.title.isEmpty ? (URL(string: value.url)?.host ?? "招聘页面") : value.title
                status = "已选择页面，请确认标题后开始填写。"
            } catch { if selectionID == selection { targetTitle = "尚未选择页面"; status = error.localizedDescription } }
        }
    }
    public func start(document: ProfileDocument, configuration: AIServiceConfiguration?) {
        guard !busy else { return }
        guard let target, targetBrowser == browser else { status = "请先选择浏览器当前页面。"; return }
        guard document.sections.contains(where: { $0.entries.contains { $0.fields.contains { !$0.value.isEmpty } } }) else { status = "请先建立求职资料。"; return }
        let browser = browser, run = UUID().uuidString
        runID = run; busy = true; progress = 0; status = "正在扫描目标页面…"
        task = Task {
            defer { busy = false; task = nil }
            do {
                let script = try AutofillPayload.script(document: document, run: run, ai: useAI && configuration != nil)
                _ = try await driver.execute(script, browser: browser, target: target)
                var aiFailure = ""
                let deadline = Date().addingTimeInterval(240)
                while Date() < deadline {
                    try Task.checkCancellation()
                    try await Task.sleep(for: .milliseconds(300))
                    let poll = "window.__AETHER_AUTOFILL__?.poll() || '{}'"
                    let text = try await driver.execute(poll, browser: browser, target: target)
                    guard let data = text.data(using: .utf8), data.count < 2_000_000,
                          let snapshot = try? JSONDecoder().decode(AutofillSnapshot.self, from: data), snapshot.run == run else { throw ProfileError.message("页面已刷新或填写会话丢失，请重新选择页面。") }
                    if snapshot.done {
                        let r = snapshot.result
                        if r?.ok == true { status = "已填写 \(r?.filled ?? 0) 项，待处理 \((r?.failed ?? 0) + (r?.skipped ?? 0)) 项。请检查绿色与橙色标记后手动提交。"
                            if !aiFailure.isEmpty { status += " AI 未完成：" + aiFailure }
                            else if let aiStatus = r?.aiUsage?.message { status += " " + aiStatus }
                        }
                        else { status = "本页未完成自动填写，请检查橙色标记并手动处理。" }
                        progress = 100; return
                    }
                    progress = snapshot.state?.autofillProgress?.percent ?? progress
                    status = snapshot.state?.autofillProgress?.stage ?? "正在处理页面…"
                    guard snapshot.requests.count <= 2 else { throw ProfileError.message("页面请求异常，已停止填写。") }
                    for request in snapshot.requests {
                        try Task.checkCancellation()
                        var reply: [String: Any] = ["ok": false, "error": "字段识别不可用"]
                        if let configuration, request.messages.count == 2,
                           request.messages.allSatisfy({ ["system", "user"].contains($0["role"] ?? "") }) {
                            do {
                                let content = try await AutofillAI.complete(messages: AutofillPayload.redacted(request.messages, document: document), configuration: configuration)
                                reply = ["ok": true, "content": content]
                            } catch {
                                try Task.checkCancellation()
                                aiFailure = error is URLError ? "连接失败或超时，请检查服务地址与网络。" : error.localizedDescription
                                reply = ["ok": false, "error": aiFailure]
                            }
                        }
                        let json = String(decoding: try JSONSerialization.data(withJSONObject: reply), as: UTF8.self)
                        _ = try await driver.execute("if(window.__AETHER_AUTOFILL__?.run === \(AutofillPayload.jsonString(run))) window.__AETHER_AUTOFILL__.reply(\(AutofillPayload.jsonString(request.id)),\(json)); 'OK'", browser: browser, target: target)
                    }
                }
                throw ProfileError.message("填写超时，已停止，请检查页面后重试。")
            } catch {
                _ = try? await driver.execute("if(window.__AETHER_AUTOFILL__?.run === \(AutofillPayload.jsonString(run))) window.__AETHER_AUTOFILL__.dispose(); 'OK'", browser: browser, target: target)
                status = Task.isCancelled ? "已停止填写，已填入的内容保留，请检查页面。" : error.localizedDescription
            }
        }
    }
    public func cancel() {
        task?.cancel()
        guard let target, let browser = targetBrowser, let run = runID else { return }
        Task { _ = try? await driver.execute("if(window.__AETHER_AUTOFILL__?.run === \(AutofillPayload.jsonString(run))) window.__AETHER_AUTOFILL__.dispose(); 'OK'", browser: browser, target: target) }
    }
    public func clearMarks() {
        guard !busy, targetBrowser == browser, let target, let browser = targetBrowser else { return }
        Task {
            do {
                _ = try await driver.execute("window.__OJAF_AUTOFILL_MESSAGE_HANDLER__?.({type:'OJAF_CLEAR_MARKS'},null,()=>{}); 'OK'", browser: browser, target: target)
                status = "已清除页面标记，表单内容保留。"
            } catch { status = error.localizedDescription }
        }
    }
}

private final class AutofillRedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

enum AutofillAI {
    static func complete(messages: [[String: String]], configuration c: AIServiceConfiguration, session injectedSession: URLSession? = nil) async throws -> String {
        guard let url = URL(string: c.endpoint), let host = url.host, url.user == nil, url.password == nil,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(host)), !c.model.isEmpty,
              c.key.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else { throw ProfileError.message("AI 服务配置无效。") }
        var request = URLRequest(url: url); request.httpMethod = "POST"; request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !c.key.isEmpty { request.setValue("Bearer \(c.key)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": c.model, "messages": messages, "temperature": 0])
        let config = URLSessionConfiguration.ephemeral; config.urlCache = nil; config.httpCookieStorage = nil
        let session = injectedSession ?? URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request, delegate: AutofillRedirectBlocker())
        guard let http = response as? HTTPURLResponse else { throw ProfileError.message("AI 服务未返回有效响应。") }
        guard http.statusCode == 200 else {
            let reason: String
            switch http.statusCode {
            case 401, 403: reason = "AI 认证失败，请检查 API 密钥与模型权限。"
            case 404: reason = "AI 接口或模型不存在，请检查服务地址与模型名称。"
            case 429: reason = "AI 服务限流或额度不足，请检查服务额度。"
            default: reason = "AI 服务请求失败（HTTP \(http.statusCode)）。"
            }
            throw ProfileError.message(reason)
        }
        guard
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let choices = raw["choices"] as? [[String: Any]],
              let choice = choices.first, choice["finish_reason"] as? String == "stop", let message = choice["message"] as? [String: Any], let content = message["content"] as? String else { throw ProfileError.message("AI 返回不完整或响应格式不兼容，请检查模型是否支持 Chat Completions。") }
        return content
    }
}
