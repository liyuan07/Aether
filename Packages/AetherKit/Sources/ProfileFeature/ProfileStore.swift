import AppKit
import SwiftUI
import SharedSupport

@MainActor public final class ProfileStore: ObservableObject {
    public let autofill = BrowserAutofill()
    @Published public var document = ProfileDocument() { didSet { if ready && !applying && document != oldValue { scheduleAutosave() } } }
    @Published public var message = ""
    @Published public var revisions: [String] = []
    @Published public var busy = false
    public let directory: URL
    private var storageBlocked = false
    private var ready = false
    private var applying = false
    private var hasPendingEdits = false
    private var pendingSave: Task<Void, Never>?
    private let persistenceQueue = DispatchQueue(label: "aether.profile.persistence", qos: .utility)
    public init(directory: URL = AppEnvironment.directory("profile")) {
        self.directory = directory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if FileManager.default.fileExists(atPath: file.path) { document = try JSONDecoder().decode(ProfileDocument.self, from: Data(contentsOf: file)); guard document.version == 1 else { throw ProfileError.message("资料版本较新，请更新 Aether；原文件已保留。") }; try document.validate() }
            _ = try git(["init", "--quiet"])
            refreshHistory()
        } catch { storageBlocked = true; message = "资料加载失败：\(error.localizedDescription)" }
        ready = true
    }
    private var file: URL { directory.appendingPathComponent("profile.json") }
    @discardableResult private func git(_ arguments: [String]) throws -> String {
        try Self.runGit(directory, arguments)
    }
    nonisolated private static func runGit(_ directory: URL, _ arguments: [String]) throws -> String {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = ["-C", directory.path] + arguments
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        try p.run(); let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw ProfileError.message("本机 Git 操作失败，资料文件仍保留。") }
        return String(decoding: data, as: UTF8.self)
    }
    public func save(_ reason: String = "编辑资料") {
        do { try commit(document, reason: reason); message = "已保存到本机，并记录版本。" } catch { message = error.localizedDescription }
    }
    public func commit(_ value: ProfileDocument, reason: String) throws {
        guard !storageBlocked else { throw ProfileError.message("原资料无法读取，已停止写入以保留原文件。请修复数据后重新打开 Aether。") }
        pendingSave?.cancel()
        try value.validate()
        let history = try persistenceQueue.sync { try Self.persist(value, directory: directory, reason: reason) }
        applying = true; document = value; applying = false
        revisions = history
        hasPendingEdits = false
    }
    public func flushPendingEdits() { if hasPendingEdits { save("自动保存资料") } }
    private func scheduleAutosave() {
        hasPendingEdits = true
        pendingSave?.cancel()
        guard !storageBlocked else { return }
        pendingSave = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            guard let self else { return }
            let snapshot = self.document
            do {
                try snapshot.validate()
                let directory = self.directory
                let history: [String] = try await withCheckedThrowingContinuation { continuation in
                    self.persistenceQueue.async {
                        do { continuation.resume(returning: try Self.persist(snapshot, directory: directory, reason: "自动保存资料")) }
                        catch { continuation.resume(throwing: error) }
                    }
                }
                if self.document == snapshot { self.revisions = history; self.message = "已自动保存"; self.hasPendingEdits = false }
            } catch { if self.document == snapshot { self.message = "尚未保存：" + error.localizedDescription } }
        }
    }
    nonisolated private static func persist(_ value: ProfileDocument, directory: URL, reason: String) throws -> [String] {
        let file = directory.appendingPathComponent("profile.json")
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        let previous = try? Data(contentsOf: file)
        if previous != data {
            if let previous { try previous.write(to: directory.appendingPathComponent("previous.json"), options: .atomic) }
            try data.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        _ = try runGit(directory, ["add", "--", "profile.json"])
        if !(try runGit(directory, ["diff", "--cached", "--name-only", "--", "profile.json"])).isEmpty {
            _ = try runGit(directory, ["-c", "user.name=Aether", "-c", "user.email=local@aether.invalid", "-c", "commit.gpgSign=false", "-c", "core.hooksPath=/dev/null", "commit", "--quiet", "-m", reason])
        }
        return try runGit(directory, ["log", "-30", "--format=%h %s"]).split(separator: "\n").map(String.init)
    }
    public func importFile(_ url: URL) {
        do {
            let data = try Data(contentsOf: url); let imported = try ProfileDocument.importing(data)
            try imported.validate()
            try data.write(to: directory.appendingPathComponent("import-\(UUID().uuidString).json"), options: .atomic)
            try commit(imported, reason: "导入资料")
            message = "已导入 \(imported.sections.count) 个分类，原始文件已备份。"
        } catch { message = error.localizedDescription }
    }
    public func chooseImport() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url { importFile(url) }
    }
    public func mergeDates(_ url: URL) {
        do {
            let source = try ProfileDocument.importing(Data(contentsOf: url))
            let updated = try document.mergingDates(from: source)
            if updated != document { try commit(updated, reason: "同步权威资料日期") }
            message = "已同步匹配条目的日期，并保留其他资料和原版本。"
        } catch { message = error.localizedDescription }
    }
    public func exportFile() {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "aether-profile.json"; panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            do { try document.validate(); let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; try encoder.encode(document).write(to: url, options: .atomic); message = "资料已导出。" }
            catch { message = error.localizedDescription }
        }
    }
    public func refreshHistory() { revisions = ((try? git(["log", "-30", "--format=%h %s"])) ?? "").split(separator: "\n").map(String.init) }
    public func diff(_ revision: String) -> String {
        guard let hash = revision.split(separator: " ").first, hash.allSatisfy(\.isHexDigit) else { return "版本标识无效。" }
        return (try? git(["show", "--format=short", "--no-ext-diff", String(hash), "--", "profile.json"])) ?? "无法读取版本。"
    }
    public func restore(_ revision: String) {
        guard let hash = revision.split(separator: " ").first, hash.allSatisfy(\.isHexDigit) else { return }
        do { let text = try git(["show", "\(hash):profile.json"]); let value = try JSONDecoder().decode(ProfileDocument.self, from: Data(text.utf8)); try commit(value, reason: "恢复版本 \(hash)"); message = "已恢复，并保留恢复前的版本。" } catch { message = error.localizedDescription }
    }
}
