import XCTest
import WebKit
import SharedSupport
@testable import ProfileFeature

final class BrowserAutofillTests: XCTestCase {
    func testExportKeepsDuplicateLabelsRecordsAndDatePrecision() throws {
        let document = ProfileDocument(sections: [ProfileSection(title: "教育经历", entries: [ProfileEntry(title: "硕士", fields: [ProfileField(label: "学校", value: "示例学校"), ProfileField(label: "学校", value: "另一学校"), ProfileField(label: "入学时间", value: "2024-09", precision: "月")]), ProfileEntry(title: "本科", fields: [ProfileField(label: "学校", value: "本科示例学校")])])])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(AutofillPayload.profile(document).utf8)) as? [String: Any])
        let sections = try XCTUnwrap(json["sections"] as? [String: [String: Any]])
        let entries = try XCTUnwrap(sections["section-0"]?["items"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 2)
        let fields = try XCTUnwrap(entries[0]["custom"] as? [[String: String]])
        XCTAssertEqual(fields.map { $0["value"] }, ["示例学校", "另一学校", "2024-09"])
        XCTAssertEqual(entries[1]["title"] as? String, "本科")
    }
    func testRedactsKnownValuesAndRecordTitlesBeforeSending() {
        let document = ProfileDocument(sections: [ProfileSection(title: "教育经历", entries: [ProfileEntry(title: "某某学校硕士", fields: [ProfileField(label: "学校", value: "某某学校"), ProfileField(label: "邮箱", value: "synthetic@example.test")])])])
        let result = AutofillPayload.redacted([["role":"user", "content":"教育经历 学校 某某学校硕士 synthetic@example.test"]], document: document)
        XCTAssertFalse(result[0]["content"]!.contains("某某学校"))
        XCTAssertFalse(result[0]["content"]!.contains("synthetic@example.test"))
        XCTAssertTrue(result[0]["content"]!.contains("教育经历 学校"))
        XCTAssertEqual(result[0]["role"], "user")
    }
    func testAppleScriptLiteralDoesNotPermitCodeInjection() {
        XCTAssertEqual(AutofillBrowserDriver.literal("a\" & do shell script \"oops\\b"), "\"a\\\" & do shell script \\\"oops\\\\b\"")
    }
    @MainActor func testRealDOMFillMarkClearAndRerun() async throws {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 1000, height: 800), configuration: config)
        page.loadHTMLString("""
        <html><body><h2>基本信息</h2><form onsubmit="window.submitted=true; return false">
        <div><label for="name">姓名</label><input id="name"></div>
        <div><label for="email">电子邮箱</label><input id="email" type="email"></div>
        <div><label for="gender">性别</label><select id="gender"><option value="">请选择</option><option>男</option><option>女</option></select></div>
        <div><label for="dob">出生日期</label><input id="dob" type="date"></div>
        <div><label for="unknown">未提供的字段</label><input id="unknown"></div>
        <button type="submit">提交申请</button></form></body></html>
        """, baseURL: URL(string: "https://fixture.example.test"))
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(50))
            if !page.isLoading, (try? await page.evaluateJavaScript("document.querySelector('#name') !== null")) as? Bool == true { break }
        }
        let document = ProfileDocument(sections: [ProfileSection(title: "基本信息", entries: [ProfileEntry(title: "基本信息", fields: [ProfileField(label: "姓名", value: "示例甲"), ProfileField(label: "电子邮箱", value: "demo@example.test"), ProfileField(label: "性别", value: "男"), ProfileField(label: "出生日期", value: "2000-01", precision: "月")])])])
        for run in ["fixture-first", "fixture-again"] {
            let result = try await page.evaluateJavaScript(AutofillPayload.script(document: document, run: run, ai: false))
            XCTAssertEqual(result as? String, "AETHER_STARTED")
            var done = false
            for _ in 0..<160 {
                try await Task.sleep(for: .milliseconds(50))
                done = (try await page.evaluateJavaScript("window.__AETHER_AUTOFILL__.done")) as? Bool == true
                if done { break }
            }
            XCTAssertTrue(done)
            let evaluatedValues = try await page.evaluateJavaScript("JSON.stringify({name:document.querySelector('#name').value,email:document.querySelector('#email').value,gender:document.querySelector('#gender').value,dob:document.querySelector('#dob').value,unknown:document.querySelector('#unknown').value,submitted:!!window.submitted,pending:document.querySelector('#unknown').getAttribute('data-ojaf-mark'),mark:document.querySelector('#name').getAttribute('data-ojaf-mark')})")
            let values = try XCTUnwrap(evaluatedValues as? String)
            let actual = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(values.utf8)) as? [String: Any])
            XCTAssertEqual(actual["name"] as? String, "示例甲")
            XCTAssertEqual(actual["email"] as? String, "demo@example.test")
            XCTAssertEqual(actual["gender"] as? String, "男")
            XCTAssertEqual(actual["dob"] as? String, "")
            XCTAssertEqual(actual["unknown"] as? String, "")
            XCTAssertEqual(actual["submitted"] as? Bool, false)
            XCTAssertEqual(actual["pending"] as? String, "uncertain")
            let panelCount = try await page.evaluateJavaScript("document.querySelectorAll('#ojaf-profile-panel').length")
            XCTAssertEqual(panelCount as? Int, 0)
            XCTAssertEqual(actual["mark"] as? String, "filled")
        }
        _ = try await page.evaluateJavaScript("window.__OJAF_AUTOFILL_MESSAGE_HANDLER__({type:'OJAF_CLEAR_MARKS'},null,()=>{}); 'OK'")
        try await Task.sleep(for: .milliseconds(50))
        let count = try await page.evaluateJavaScript("document.querySelectorAll('[data-ojaf-mark]').length")
        XCTAssertEqual(count as? Int, 0)
        let name = try await page.evaluateJavaScript("document.querySelector('#name').value")
        XCTAssertEqual(name as? String, "示例甲")
    }
    @MainActor func testAliasLabelsRequiredSuffixAndChoices() async throws {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 900, height: 700), configuration: config)
        page.loadHTMLString("""
        <h2>个人基本信息</h2>
        <div class="form-item"><label for="phone">手机号码＊</label><input id="phone"></div>
        <div class="form-item"><label for="country">国籍/地区*</label><select id="country"><option value="">请选择</option><option>测试国</option></select></div>
        <div class="form-item"><span class="form-label">性别*</span><label><input id="male" name="gender" type="radio" value="M">男</label><label><input id="female" name="gender" type="radio" value="F">女</label></div>
        <div class="form-item"><label for="unknown">紧急联系人电话</label><input id="unknown"></div>
        """, baseURL: URL(string: "https://fixture.hotjob.cn"))
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(50))
            if !page.isLoading, (try? await page.evaluateJavaScript("!!document.querySelector('#phone')")) as? Bool == true { break }
        }
        let document = ProfileDocument(sections: [ProfileSection(title: "基本信息", entries: [ProfileEntry(title: "本人", fields: [ProfileField(label: "联系方式", value: "00012345678"), ProfileField(label: "国家", value: "测试国"), ProfileField(label: "性别", value: "女")])])])
        _ = try await page.evaluateJavaScript(AutofillPayload.script(document: document, run: "alias-fixture", ai: false))
        for _ in 0..<160 {
            try await Task.sleep(for: .milliseconds(50))
            if (try await page.evaluateJavaScript("window.__AETHER_AUTOFILL__.done")) as? Bool == true { break }
        }
        let phone = try await page.evaluateJavaScript("document.querySelector('#phone').value")
        let country = try await page.evaluateJavaScript("document.querySelector('#country').value")
        let male = try await page.evaluateJavaScript("document.querySelector('#male').checked")
        let female = try await page.evaluateJavaScript("document.querySelector('#female').checked")
        let unknown = try await page.evaluateJavaScript("document.querySelector('#unknown').value")
        XCTAssertEqual(phone as? String, "00012345678")
        XCTAssertEqual(country as? String, "测试国")
        XCTAssertEqual(male as? Bool, false)
        XCTAssertEqual(female as? Bool, true)
        XCTAssertEqual(unknown as? String, "")
    }

    @MainActor func testExpandedAliasesFillInBothDirectionsAndKeepSemanticBoundaries() async throws {
        let groups: [(String, [(String, String)])] = [
            ("基本信息", [("联系方式", "电话号码"), ("邮箱", "电子邮件地址"), ("姓名", "中文全名"), ("国籍", "Nationality"), ("现居住详细地址", "现住地址")]),
            ("教育经历", [("学校名称", "就读院校"), ("专业名称", "学习专业"), ("学院名称", "所在院系"), ("专业课程", "主要课程"), ("学位", "学位名称")]),
            ("工作经历", [("单位名称", "雇主名称"), ("职位名称", "Job Title"), ("部门", "所属部门"), ("工作内容", "岗位职责"), ("工作成果", "工作成就")]),
            ("项目经历", [("项目名称", "参与项目名称"), ("项目内容", "项目简介"), ("本人职责", "项目分工"), ("项目成果", "项目主要成果"), ("项目链接", "作品网址")]),
            ("奖惩情况", [("奖惩名称", "获奖名称"), ("颁奖单位", "颁奖机构"), ("奖励等级", "获奖级别")]),
            ("证书技能", [("证书", "职业资格证书名称"), ("证书编号", "证书注册号"), ("证书颁发单位", "颁证机构")])
        ]
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 900, height: 900), configuration: config)
        for (category, pairs) in groups {
            for reverse in [false, true] {
                let labels = pairs.map { reverse ? $0.0 : $0.1 }
                let html = "<h2>" + category + "</h2>" + labels.enumerated().map { i, label in
                    "<div class='form-item'><label for='f\(i)'>\(label)</label><input id='f\(i)'></div>"
                }.joined()
                page.loadHTMLString(html, baseURL: URL(string: "https://fixture.example.test"))
                for _ in 0..<100 {
                    try await Task.sleep(for: .milliseconds(20))
                    if !page.isLoading, (try? await page.evaluateJavaScript("document.querySelector('label').textContent")) as? String == labels.first { break }
                }
                let fields = pairs.enumerated().map { i, pair in ProfileField(label: reverse ? pair.1 : pair.0, value: "虚构字段值\(i)") }
                let document = ProfileDocument(sections: [ProfileSection(title: category, entries: [ProfileEntry(title: category, fields: fields)])])
                _ = try await page.evaluateJavaScript(AutofillPayload.script(document: document, run: UUID().uuidString, ai: false))
                for _ in 0..<160 {
                    try await Task.sleep(for: .milliseconds(20))
                    if (try await page.evaluateJavaScript("window.__AETHER_AUTOFILL__.done")) as? Bool == true { break }
                }
                let values = try await page.evaluateJavaScript("Array.from(document.querySelectorAll('input')).map(e=>e.value)")
                XCTAssertEqual(values as? [String], fields.map(\.value), "\(category), reverse=\(reverse)")
            }
        }
        let traps = ["紧急联系人电话号码", "证明人联系电话", "固定电话", "期望月薪", "专业类型", "最高全日制学历"]
        let html = "<h2>基本信息</h2>" + traps.enumerated().map { i, label in
            "<div class='form-item'><label for='trap\(i)'>\(label)</label><input id='trap\(i)'></div>"
        }.joined()
        page.loadHTMLString(html, baseURL: URL(string: "https://fixture.example.test"))
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(20))
            if !page.isLoading, (try? await page.evaluateJavaScript("!!document.querySelector('#trap0')")) as? Bool == true { break }
        }
        let document = ProfileDocument(sections: [ProfileSection(title: "基本信息", entries: [ProfileEntry(title: "本人", fields: [ProfileField(label: "手机号码", value: "00012345678"), ProfileField(label: "期望年收入", value: "12万"), ProfileField(label: "专业名称", value: "示例专业"), ProfileField(label: "最高学历", value: "示例学历")])])])
        _ = try await page.evaluateJavaScript(AutofillPayload.script(document: document, run: "alias-boundaries", ai: false))
        for _ in 0..<160 {
            try await Task.sleep(for: .milliseconds(20))
            if (try await page.evaluateJavaScript("window.__AETHER_AUTOFILL__.done")) as? Bool == true { break }
        }
        let values = try await page.evaluateJavaScript("Array.from(document.querySelectorAll('input')).map(e=>e.value)")
        XCTAssertEqual(values as? [String], Array(repeating: "", count: traps.count))
    }

    @MainActor func testServiceAddressNormalizationAndValidation() throws {
        for (base, expected) in [("https://fixture.example.test", "https://fixture.example.test/v1/chat/completions"), ("https://fixture.example.test/v1/", "https://fixture.example.test/v1/chat/completions"), ("http://localhost:1234/v1/chat/completions", "http://localhost:1234/v1/chat/completions")] {
            let result = try ProfileAIConfiguration.validated(AIServiceConfiguration(endpoint: base, model: " demo ", key: ""))
            XCTAssertEqual(result.endpoint, expected)
            XCTAssertEqual(result.model, "demo")
        }
        for base in ["http://remote.example.test", "https://user:password@fixture.example.test", "https://fixture.example.test?secret=1", "https://fixture.example.test/#fragment"] {
            XCTAssertThrowsError(try ProfileAIConfiguration.validated(AIServiceConfiguration(endpoint: base, model: "demo", key: "")))
        }
        XCTAssertNotEqual(ProfileAIUse.assistant.prefix, ProfileAIUse.autofill.prefix)
        XCTAssertNotEqual(ProfileCredentialStore(directory: URL(fileURLWithPath: "/synthetic")).file(for: .assistant), ProfileCredentialStore(directory: URL(fileURLWithPath: "/synthetic")).file(for: .autofill))
    }

    @MainActor func testAIQueueContainsMetadataOnlyAndCancelPreventsWrites() async throws {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        page.loadHTMLString("<h2>基本信息</h2><label for='name'>姓名</label><input id='name'><label for='note'>备注</label><input id='note' value='页面已填秘密'>", baseURL: URL(string: "https://fixture.example.test/?token=private"))
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(50))
            if !page.isLoading, (try? await page.evaluateJavaScript("!!document.querySelector('#name')")) as? Bool == true { break }
        }
        let document = ProfileDocument(sections: [ProfileSection(title: "基本信息", entries: [ProfileEntry(title: "基本信息", fields: [ProfileField(label: "姓名", value: "示例秘密姓名"), ProfileField(label: "备注", value: "资料秘密正文")])])])
        _ = try await page.evaluateJavaScript(AutofillPayload.script(document: document, run: "cancel-fixture", ai: true))
        var queued = false
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(50))
            queued = (try await page.evaluateJavaScript("window.__AETHER_AUTOFILL__.requests.length > 0")) as? Bool == true
            if queued { break }
        }
        XCTAssertTrue(queued)
        let evaluated = try await page.evaluateJavaScript("JSON.stringify(window.__AETHER_AUTOFILL__.requests)")
        let request = try XCTUnwrap(evaluated as? String)
        for secret in ["示例秘密姓名", "资料秘密正文", "页面已填秘密", "token=private", "\\\"currentValue\\\"", "\\\"nearbyText\\\""] { XCTAssertFalse(request.contains(secret), secret) }
        _ = try await page.evaluateJavaScript("window.__AETHER_AUTOFILL__.dispose(); 'OK'")
        try await Task.sleep(for: .milliseconds(100))
        let name = try await page.evaluateJavaScript("document.querySelector('#name').value")
        XCTAssertEqual(name as? String, "")
        let pending = try await page.evaluateJavaScript("window.__AETHER_AUTOFILL__.pending.size")
        XCTAssertEqual(pending as? Int, 0)
        _ = try await page.evaluateJavaScript(AutofillPayload.script(document: document, run: "after-cancel", ai: false))
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(50))
            if (try await page.evaluateJavaScript("window.__AETHER_AUTOFILL__.done")) as? Bool == true { break }
        }
        let rerunName = try await page.evaluateJavaScript("document.querySelector('#name').value")
        XCTAssertEqual(rerunName as? String, "示例秘密姓名")
    }

    @MainActor func testRepeatedRecordsAndUnmatchedSelectPreserveOrderAndValue() async throws {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 900, height: 700), configuration: config)
        page.loadHTMLString("""
        <h2>教育经历</h2>
        <div class="resume-block"><label for="school1">学校</label><input id="school1"></div>
        <div class="resume-block"><label for="school2">学校</label><input id="school2"></div>
        <h2>基本信息</h2><div><label for="nation">民族</label><select id="nation"><option value="">请选择</option><option value="existing" selected>原有选择</option><option>另一选项</option></select></div>
        """, baseURL: URL(string: "https://fixture.example.test"))
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(50))
            if !page.isLoading, (try? await page.evaluateJavaScript("!!document.querySelector('#school1')")) as? Bool == true { break }
        }
        let document = ProfileDocument(sections: [ProfileSection(title: "教育经历", entries: [ProfileEntry(title: "硕士", fields: [ProfileField(label: "学校", value: "示例研究生学校")]), ProfileEntry(title: "本科", fields: [ProfileField(label: "学校", value: "示例本科学校")])]), ProfileSection(title: "基本信息", entries: [ProfileEntry(title: "本人", fields: [ProfileField(label: "民族", value: "未列出的民族")])])])
        _ = try await page.evaluateJavaScript(AutofillPayload.script(document: document, run: "repeat-fixture", ai: false))
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(50))
            if (try await page.evaluateJavaScript("window.__AETHER_AUTOFILL__.done")) as? Bool == true { break }
        }
        let first = try await page.evaluateJavaScript("document.querySelector('#school1').value")
        let second = try await page.evaluateJavaScript("document.querySelector('#school2').value")
        let choice = try await page.evaluateJavaScript("document.querySelector('#nation').value")
        XCTAssertEqual(first as? String, "示例研究生学校")
        XCTAssertEqual(second as? String, "示例本科学校")
        XCTAssertEqual(choice as? String, "existing")
        _ = try await page.evaluateJavaScript("document.querySelector('#nation').selectedIndex=0; 'OK'")
        _ = try await page.evaluateJavaScript(AutofillPayload.script(document: document, run: "unmatched-fixture", ai: false))
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(50))
            if (try await page.evaluateJavaScript("window.__AETHER_AUTOFILL__.done")) as? Bool == true { break }
        }
        let blankChoice = try await page.evaluateJavaScript("document.querySelector('#nation').value")
        let blankMark = try await page.evaluateJavaScript("document.querySelector('#nation').getAttribute('data-ojaf-mark')")
        XCTAssertEqual(blankChoice as? String, "")
        XCTAssertEqual(blankMark as? String, "uncertain")
    }

    @MainActor func testConnectionChecksModelResponseWithoutSendingProfileOrSaving() async throws {
        func session() -> URLSession {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [ConnectionTestProtocol.self]
            return URLSession(configuration: config)
        }
        let c = AIServiceConfiguration(endpoint: "https://connection.example.test/valid", model: "draft-model", key: "draft-key")
        try await ProfileAIConfiguration.testConnection(c, session: session())
        for (path, expected) in [("empty", "空内容"), ("truncated", "返回不完整"), ("invalid", "响应格式不兼容"), ("unauthorized", "认证失败"), ("timeout", "连接超时")] {
            do {
                try await ProfileAIConfiguration.testConnection(AIServiceConfiguration(endpoint: "https://connection.example.test/" + path, model: c.model, key: c.key), session: session())
                XCTFail("Must not accept " + path)
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(expected))
                XCTAssertFalse(error.localizedDescription.contains("private-provider-body"))
            }
        }
    }

    func testNativeAITransportSendsRedactedMetadataAndRejectsBadResponses() async throws {
        let document = ProfileDocument(sections: [ProfileSection(title: "基本信息", entries: [ProfileEntry(title: "本人", fields: [ProfileField(label: "姓名", value: "虚构保密姓名")])])])
        let messages = AutofillPayload.redacted([["role":"system", "content":"识别表单字段"], ["role":"user", "content":"姓名 / 虚构保密姓名"]], document: document)
        func session() -> URLSession {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [AutofillMockProtocol.self]
            config.urlCache = nil; config.httpCookieStorage = nil
            return URLSession(configuration: config)
        }
        let c = AIServiceConfiguration(endpoint: "https://fixture.example.test/valid", model: "fixture-model", key: "fixture-key")
        let content = try await AutofillAI.complete(messages: messages, configuration: c, session: session())
        XCTAssertEqual(content, "{\"mappings\":[]}")
        for (path, expected) in [("failure", "AI 认证失败"), ("missing", "AI 接口或模型不存在"), ("limited", "AI 服务限流或额度不足")] {
            do {
                _ = try await AutofillAI.complete(messages: messages, configuration: AIServiceConfiguration(endpoint: "https://fixture.example.test/" + path, model: c.model, key: c.key), session: session())
                XCTFail("Must report service failure")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(expected))
                XCTAssertFalse(error.localizedDescription.contains("服务私密错误正文"))
            }
        }
        for path in ["truncated", "invalid", "failure"] {
            do {
                _ = try await AutofillAI.complete(messages: messages, configuration: AIServiceConfiguration(endpoint: "https://fixture.example.test/" + path, model: c.model, key: c.key), session: session())
                XCTFail("Must reject " + path)
            } catch {
                XCTAssertFalse(error.localizedDescription.contains("服务私密错误正文"))
            }
        }
        for endpoint in ["http://remote.example.test/valid", "https://user:password@fixture.example.test/valid"] {
            do {
                _ = try await AutofillAI.complete(messages: messages, configuration: AIServiceConfiguration(endpoint: endpoint, model: c.model, key: c.key), session: session())
                XCTFail("Must reject invalid service URL")
            } catch { XCTAssertEqual(error.localizedDescription, "AI 服务配置无效。") }
        }
    }

}


private final class AutofillMockProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fixture.example.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(); var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            body = data
        }
        guard let body, let payload = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        XCTAssertEqual(payload["model"] as? String, "fixture-model")
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("虚构保密姓名"))
        XCTAssertTrue(String(decoding: body, as: UTF8.self).contains("【本机资料值】"))
        let path = request.url!.lastPathComponent
        let raw: String
        switch path {
        case "valid": raw = #"{"choices":[{"finish_reason":"stop","message":{"content":"{\"mappings\":[]}"}}]}"#
        case "truncated": raw = #"{"choices":[{"finish_reason":"length","message":{"content":"{}"}}]}"#
        case "failure", "missing", "limited": raw = #"{"error":"服务私密错误正文"}"#
        default: raw = "not JSON"
        }
        let statusCode = ["failure": 401, "missing": 404, "limited": 429][path] ?? 200
        let response = HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: ["Content-Type":"application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(raw.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class ConnectionTestProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "connection.example.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer draft-key")
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(body?["model"] as? String, "draft-model")
        XCTAssertEqual(body?["messages"] as? [[String: String]], [["role": "user", "content": "This is a connection test. Reply with OK."]])
        XCTAssertEqual(Set(body?.keys.map { $0 } ?? []), Set(["model", "messages", "temperature"]))
        let path = request.url!.path.split(separator: "/").first.map(String.init) ?? ""
        if path == "timeout" {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return
        }
        let raw: String
        switch path {
        case "empty": raw = #"{"choices":[{"finish_reason":"stop","message":{"content":" "}}]}"#
        case "truncated": raw = #"{"choices":[{"finish_reason":"length","message":{"content":"O"}}]}"#
        case "invalid", "unauthorized": raw = "private-provider-body"
        default: raw = #"{"choices":[{"finish_reason":"stop","message":{"content":"OK"}}]}"#
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: path == "unauthorized" ? 401 : 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(raw.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
