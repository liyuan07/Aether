import Foundation
import SharedSupport

/// Each task owns a frozen service configuration and a separate Keychain account.
enum ProfileAIUse: String, CaseIterable, Identifiable {
    case assistant, autofill
    var id: String { rawValue }
    var title: String { self == .assistant ? "AI 补充个人信息" : "AI 网页填写" }
    var prefix: String { self == .assistant ? "profileAI" : "profileAutofillAI" }
    var account: String { self == .assistant ? "api-key" : "autofill-api-key" }
}

@MainActor enum ProfileAIConfiguration {
    static func load(_ use: ProfileAIUse) throws -> AIServiceConfiguration {
        let defaults = AppEnvironment.appDefaults
        if !defaults.bool(forKey: "profileAI.connectionsMigrated") {
            let legacy: AIServiceConfiguration
            if let migrated = ProfileAIUse.allCases.first(where: { defaults.bool(forKey: $0.prefix + ".independent") }) {
                legacy = AIServiceConfiguration(endpoint: defaults.string(forKey: migrated.prefix + ".endpoint") ?? "", model: defaults.string(forKey: migrated.prefix + ".model") ?? "", key: ProfileKeychain.read(account: migrated.account))
            } else if defaults.object(forKey: "profileAI.reuse") as? Bool ?? true {
                // Snapshot the previous connection once; later prompt settings never affect it.
                legacy = (try? AIServiceProvider.configuration?()) ?? AIServiceConfiguration(endpoint: "", model: "", key: "")
            } else {
                legacy = AIServiceConfiguration(endpoint: defaults.string(forKey: "profileAI.endpoint") ?? "", model: defaults.string(forKey: "profileAI.model") ?? "", key: ProfileKeychain.read())
            }
            if !legacy.endpoint.isEmpty && !legacy.model.isEmpty {
                for target in ProfileAIUse.allCases where !defaults.bool(forKey: target.prefix + ".independent") {
                    try save(legacy, for: target)
                }
            }
            defaults.set(true, forKey: "profileAI.connectionsMigrated")
        }
        return AIServiceConfiguration(endpoint: defaults.string(forKey: use.prefix + ".endpoint") ?? "", model: defaults.string(forKey: use.prefix + ".model") ?? "", key: ProfileKeychain.read(account: use.account))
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
        try ProfileKeychain.save(config.key, account: use.account)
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
              c.scheme == "https" || (c.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(host)),
              value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil, !model.isEmpty,
              config.key.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else {
            throw ProfileError.message("请填写有效的 HTTPS 服务地址和模型名称；本机服务可使用 HTTP，密钥不能含空白。")
        }
        var path = c.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.isEmpty { path = "/v1" }
        if !path.hasSuffix("/chat/completions") { path += "/chat/completions" }
        c.path = path
        guard let endpoint = c.url?.absoluteString else { throw ProfileError.message("服务地址无效。") }
        return AIServiceConfiguration(endpoint: endpoint, model: model, key: config.key)
    }
}
