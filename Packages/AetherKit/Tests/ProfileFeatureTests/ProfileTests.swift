import XCTest
import AppKit
import SwiftUI
@testable import ProfileFeature

final class ProfileTests: XCTestCase {
    @MainActor func testCopyTextLayoutMeasurementDoesNotMutateLiveContainer() {
        let representable = ProfileCopyText(value: "示例内容", label: "字段") {}
        // Repeated sizing at different widths must not keep resizing the live text
        // container, which can re-enter a hosting view's layout during searching.
        let view = ProfileCopyText.CopyTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 20))
        view.string = String(repeating: "可选择的长文本。", count: 100)
        view.font = .systemFont(ofSize: 14)
        let original = view.textContainer?.containerSize
        // Use the same pure sizing method as the representable without a SwiftUI context.
        for width in [CGFloat(180), 300, 500, 180] {
            let size = representable.measuredSize(width: width, view: view)
            XCTAssertTrue(size.height.isFinite)
            XCTAssertGreaterThan(size.height, 20)
        }
        XCTAssertEqual(view.textContainer?.containerSize, original)
        XCTAssertEqual(view.measuredHeights.count, 3)
    }
    @MainActor func testAutosaveCoalescesEditsAndPreservesValidFile() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileStore(directory: dir)
        try store.commit(ProfileDocument(sections: [ProfileSection(title: "原始分类")]), reason: "测试初始版")
        store.document.sections[0].title = "中间名称"
        store.document.sections[0].title = "最终名称"
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(100))
            if store.message == "已自动保存" { break }
        }
        let file = dir.appendingPathComponent("profile.json")
        let saved = try JSONDecoder().decode(ProfileDocument.self, from: Data(contentsOf: file))
        XCTAssertEqual(saved.sections[0].title, "最终名称")
        XCTAssertEqual(store.revisions.count, 2)
        store.document.sections[0].entries.append(ProfileEntry(title: "日期", fields: [ProfileField(label: "日期", value: "2024-02-30", precision: "日")]))
        try await Task.sleep(for: .milliseconds(850))
        XCTAssertEqual(try JSONDecoder().decode(ProfileDocument.self, from: Data(contentsOf: file)), saved)
        XCTAssertTrue(store.message.hasPrefix("尚未保存"))
        store.document.sections[0].entries = []
        store.document.sections[0].title = "退出前修改"
        store.flushPendingEdits()
        XCTAssertEqual(try JSONDecoder().decode(ProfileDocument.self, from: Data(contentsOf: file)).sections[0].title, "退出前修改")
        XCTAssertEqual(store.revisions.count, 3)
    }
    func testDateMergePreservesIdentityAndTextAndSkipsAmbiguity() throws {
        let entry = ProfileEntry(title: "学校", fields: [ProfileField(label: "开始时间", value: "2024-09", precision: "月"), ProfileField(label: "备注", value: "自定义")])
        let doc = ProfileDocument(sections: [ProfileSection(title: "教育", entries: [entry])])
        let source = ProfileDocument(sections: [ProfileSection(title: "教育", entries: [ProfileEntry(title: "学校", fields: [ProfileField(label: "开始时间", value: "2024-09-06", precision: "日"), ProfileField(label: "备注", value: "替换"), ProfileField(label: "毕业日期", value: "2027-06-30", precision: "日")])])])
        let updated = try doc.mergingDates(from: source)
        XCTAssertEqual(updated.sections[0].entries[0].id, entry.id)
        XCTAssertEqual(updated.sections[0].entries[0].fields[0].id, entry.fields[0].id)
        XCTAssertEqual(updated.sections[0].entries[0].fields[0].value, "2024-09-06")
        XCTAssertEqual(updated.sections[0].entries[0].fields[1], entry.fields[1])
        XCTAssertEqual(updated.sections[0].entries[0].fields.count, 3)
        XCTAssertEqual(try updated.mergingDates(from: doc), updated)
        var ambiguous = doc
        ambiguous.sections[0].entries.append(ProfileEntry(title: "学校"))
        XCTAssertEqual(try ambiguous.mergingDates(from: source), ambiguous)
    }
    func testImportPreservesCustomFieldsAndTitles() throws {
        let data = Data(#"{"profileV2":{"sections":{"education":{"title":"学习记录","items":[{"title":"本科","values":{"开始时间":"2020-09","学校":"示例大学"},"custom":[{"label":"导师","value":"示例导师"}]}]},"extra":{"title":"自建分类","values":{"备注":"内容"}}},"customSections":[]}}"#.utf8)
        let document = try ProfileDocument.importing(data)
        XCTAssertEqual(document.sections.count, 2)
        let entry = document.sections[0].entries[0]
        XCTAssertEqual(entry.title, "本科")
        XCTAssertEqual(entry.fields.first(where: { $0.label == "开始时间" })?.precision, "月")
        XCTAssertEqual(entry.fields.last?.label, "导师")
        try document.validate()
        XCTAssertEqual(try ProfileDocument.importing(JSONEncoder().encode(document)), document)
    }
    func testSearchMatchesEntryWithAllTerms() {
        let entry = ProfileEntry(title: "本科", fields: [ProfileField(label: "导师", value: "示例导师")])
        let section = ProfileSection(title: "教育经历", entries: [entry]); let doc = ProfileDocument(sections: [section])
        XCTAssertTrue(doc.matches("教育 导师", section: section, entry: entry))
        XCTAssertFalse(doc.matches("教育 实习", section: section, entry: entry))
    }
    func testDateDoesNotInventDayAndRejectsInvalidDates() throws {
        var doc = ProfileDocument(sections: [ProfileSection(title: "日期", entries: [ProfileEntry(title: "条目", fields: [ProfileField(label: "开始", value: "2024-02", precision: "月")])])])
        try doc.validate()
        doc.sections[0].entries[0].fields[0].precision = "日"
        XCTAssertThrowsError(try doc.validate())
        doc.sections[0].entries[0].fields[0].value = "2024-02-30"
        XCTAssertThrowsError(try doc.validate())
        doc.sections[0].entries[0].fields[0].value = "2024-02-29"
        try doc.validate()
    }
    @MainActor func testGitRestoreKeepsHistory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileStore(directory: dir)
        try store.commit(ProfileDocument(sections: [ProfileSection(title: "第一版")]), reason: "测试第一版")
        let first = try XCTUnwrap(store.revisions.first)
        try store.commit(ProfileDocument(sections: [ProfileSection(title: "第二版")]), reason: "测试第二版")
        store.restore(first)
        XCTAssertEqual(store.document.sections.first?.title, "第一版")
        XCTAssertEqual(store.revisions.count, 3)
    }
}

extension ProfileTests {
    func testAIPatchPreservesUnrelatedDataAndFailsAtomically() throws {
        let entry = ProfileEntry(title: "本科", fields: [ProfileField(label: "学校", value: "示例大学")])
        let section = ProfileSection(title: "教育", entries: [entry])
        let doc = ProfileDocument(sections: [section])
        let json = """
        {"summary":"添加导师","operations":[{"action":"addField","sectionID":"\(section.id)","entryID":"\(entry.id)","label":"导师","value":"示例导师"}]}
        """
        let reply = try JSONDecoder().decode(ProfileAIReply.self, from: Data(json.utf8))
        let updated = try reply.applying(to: doc)
        XCTAssertEqual(updated.sections[0].entries[0].fields.first, entry.fields.first)
        XCTAssertEqual(updated.sections[0].entries[0].fields.count, 2)
        let invalid = json.replacingOccurrences(of: section.id, with: "missing")
        XCTAssertThrowsError(try JSONDecoder().decode(ProfileAIReply.self, from: Data(invalid.utf8)).applying(to: doc))
        XCTAssertEqual(doc.sections[0].entries[0].fields.count, 1)
    }
    @MainActor func testCorruptStorageCannotBeOverwritten() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("profile.json"); let original = Data("broken".utf8); try original.write(to: file)
        let store = ProfileStore(directory: dir)
        XCTAssertThrowsError(try store.commit(ProfileDocument(), reason: "不可覆盖"))
        XCTAssertEqual(try Data(contentsOf: file), original)
    }
}

private final class ProfileMockProtocol: URLProtocol {
    nonisolated(unsafe) static var content = ""
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        let data = try! JSONSerialization.data(withJSONObject: ["choices": [["finish_reason":"stop", "message":["content":Self.content]]]])
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
extension ProfileTests {
    func testAIRequestClarifiesInsteadOfEditing() async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ProfileMockProtocol.self]
        ProfileMockProtocol.content = #"{"question":"需要添加到哪条教育经历？","summary":"等待确认","operations":[]}"#
        let reply = try await ProfileAssistant.edit(document: ProfileDocument(), instruction: "添加导师", endpoint: "https://example.invalid/v1/chat/completions", model: "test-model", key: "", session: URLSession(configuration: config))
        XCTAssertNotNil(reply.question)
        XCTAssertThrowsError(try reply.applying(to: ProfileDocument()))
        ProfileMockProtocol.content = #"{"question":"哪一项？","summary":"矛盾输出","operations":[{"action":"addSection","title":"不应新增"}]}"#
        do {
            _ = try await ProfileAssistant.edit(document: ProfileDocument(), instruction: "添加导师", endpoint: "https://example.invalid/v1/chat/completions", model: "test-model", key: "", session: URLSession(configuration: config))
            XCTFail("矛盾输出应被拒绝")
        } catch {}
    }
}
