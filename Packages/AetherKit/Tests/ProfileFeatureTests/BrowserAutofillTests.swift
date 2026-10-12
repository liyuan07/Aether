import XCTest
import WebKit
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

}
