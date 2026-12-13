import Foundation
import CAetherCore
import RustCore
import SharedSupport

/// Each task owns a frozen service configuration and a separate local credential file.
enum ProfileAIUse: String, CaseIterable, Identifiable {
    case assistant, autofill
    var id: String { rawValue }
    var title: String { self == .assistant ? "AI 补充个人信息" : "AI 网页填写" }
    var prefix: String { self == .assistant ? "profileAI" : "profileAutofillAI" }
}

@MainActor enum ProfileAIConfiguration {
    static func load(_ use: ProfileAIUse) throws -> AIServiceConfiguration {
        let defaults = AppEnvironment.appDefaults
        if !defaults.bool(forKey: "profileAI.connectionsMigrated") {
            let legacy: AIServiceConfiguration
            if let migrated = ProfileAIUse.allCases.first(where: { defaults.bool(forKey: $0.prefix + ".independent") }) {
                legacy = AIServiceConfiguration(endpoint: defaults.string(forKey: migrated.prefix + ".endpoint") ?? "", model: defaults.string(forKey: migrated.prefix + ".model") ?? "", key: try ProfileCredentialStore().load(migrated))
            } else if defaults.object(forKey: "profileAI.reuse") as? Bool ?? true {
                // Snapshot the previous connection once; later prompt settings never affect it.
                legacy = (try? AIServiceProvider.configuration?()) ?? AIServiceConfiguration(endpoint: "", model: "", key: "")
            } else {
                legacy = AIServiceConfiguration(endpoint: defaults.string(forKey: "profileAI.endpoint") ?? "", model: defaults.string(forKey: "profileAI.model") ?? "", key: try ProfileCredentialStore().load(.assistant))
            }
            if !legacy.endpoint.isEmpty && !legacy.model.isEmpty {
                for target in ProfileAIUse.allCases where !defaults.bool(forKey: target.prefix + ".independent") {
                    try save(legacy, for: target)
                }
            }
            defaults.set(true, forKey: "profileAI.connectionsMigrated")
        }
        return AIServiceConfiguration(endpoint: defaults.string(forKey: use.prefix + ".endpoint") ?? "", model: defaults.string(forKey: use.prefix + ".model") ?? "", key: try ProfileCredentialStore().load(use))
    }
    static func configuration(for use: ProfileAIUse) throws -> AIServiceConfiguration {
        let config = try load(use)
        guard !config.endpoint.isEmpty, !config.model.isEmpty else {
            throw ProfileError.message("请在“设置 → 求职资料 → AI 模型”配置“\(use.title)”并保存。")
        }
        return try validated(config)
    }
    static func save(_ configuration: AIServiceConfiguration, for use: ProfileAIUse) throws {
        let config = try validated(configuration)
        try ProfileCredentialStore().save(config.key, for: use)
        let defaults = AppEnvironment.appDefaults
        defaults.set(config.endpoint, forKey: use.prefix + ".endpoint")
        defaults.set(config.model, forKey: use.prefix + ".model")
        defaults.set(true, forKey: use.prefix + ".independent")
    }
    static func testConnection(_ draft: AIServiceConfiguration, session: URLSession? = nil) async throws {
        try Task.checkCancellation()
        let config = try validated(draft)
        do {
            let content = try await AutofillAI.complete(messages: [
                ["role": "user", "content": "This is a connection test. Reply with OK."]
            ], configuration: config, session: session)
            try Task.checkCancellation()
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ProfileError.message("模型返回了空内容，请检查模型是否支持 Chat Completions。")
            }
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            if error.code == .timedOut { throw ProfileError.message("连接超时，请检查服务地址与网络后重试。") }
            throw ProfileError.message("无法连接 AI 服务，请检查服务地址、网络或证书。")
        }
    }

    static func validated(_ config: AIServiceConfiguration) throws -> AIServiceConfiguration {
        let value = config.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var c = URLComponents(string: value), let host = c.host, !host.isEmpty,
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              c.port.map({ (1...65535).contains($0) }) ?? true,
              value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil, !model.isEmpty,
              config.key.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else {
            throw ProfileError.message("请填写有效的 HTTPS 服务地址和模型名称；本机服务可使用 HTTP，密钥不能含空白。")
        }
        let scheme: UInt8 = c.scheme == "https" ? 2 : (c.scheme == "http" ? 1 : 0)
        guard let normalized = try? RustBytes.withUTF8(host, { h in
            try RustBytes.withUTF8(c.path) { p in
                try RustBuffer.take(aether_prompt_endpoint(scheme, h, p))
            }
        }) else {
            throw ProfileError.message("请填写有效的 HTTPS 服务地址和模型名称；本机服务可使用 HTTP，密钥不能含空白。")
        }
        c.path = String(decoding: normalized, as: UTF8.self)
        guard let endpoint = c.url?.absoluteString else { throw ProfileError.message("服务地址无效。") }
        return AIServiceConfiguration(endpoint: endpoint, model: model, key: config.key)
    }
}
