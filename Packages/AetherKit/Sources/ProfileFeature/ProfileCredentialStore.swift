import Foundation
import SharedSupport
import RustCore

/// Separate plaintext files outside the profile's Git history; never accesses Keychain.
struct ProfileCredentialStore {
    let directory: URL
    init(directory: URL = AppEnvironment.directory("ProfileAI")) { self.directory = directory }
    func file(for use: ProfileAIUse) -> URL {
        directory.appendingPathComponent(use.rawValue + "-api-key.txt")
    }
    func load(_ use: ProfileAIUse) throws -> String {
        do {
            guard let data = try RustDisk.read(file(for: use)) else { return "" }
            guard let value = String(data: data, encoding: .utf8) else { throw ProfileError.message("无法读取本机 AI 密钥文件，请重新保存设置。") }
            return value
        } catch { throw ProfileError.message("无法读取本机 AI 密钥文件，请重新保存设置。") }
    }
    func save(_ key: String, for use: ProfileAIUse) throws {
        do { try RustDisk.write(Data(key.utf8), to: file(for: use), privateFile: true, synchronize: true) }
        catch { throw ProfileError.message("无法保存本机 AI 密钥文件，设置尚未应用。") }
    }
}
