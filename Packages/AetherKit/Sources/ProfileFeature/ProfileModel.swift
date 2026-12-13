import Foundation
import CAetherCore
import RustCore

public struct ProfileField: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID().uuidString
    public var label: String
    public var value: String
    public var precision: String = "文本"
    public init(label: String, value: String = "", precision: String = "文本") { self.label = label; self.value = value; self.precision = precision }
}
public struct ProfileEntry: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID().uuidString
    public var title: String
    public var fields: [ProfileField]
    public init(title: String, fields: [ProfileField] = []) { self.title = title; self.fields = fields }
    public var text: String { ([title] + fields.map { "\($0.label)：\($0.value)" }).joined(separator: "\n") }
}
public struct ProfileSection: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID().uuidString
    public var title: String
    public var entries: [ProfileEntry]
    public init(title: String, entries: [ProfileEntry] = []) { self.title = title; self.entries = entries }
}
public struct ProfileDocument: Codable, Equatable, Sendable {
    public var version = 1
    public var sections: [ProfileSection] = []
    public init(sections: [ProfileSection] = []) { self.sections = sections }

    public static func importing(_ data: Data) throws -> Self {
        let imported = try profileCoreCall {
            RustBytes.withData(data) { aether_profile_import($0) }
        }
        return try JSONDecoder().decode(Self.self, from: imported)
    }

    public func matches(_ query: String, section: ProfileSection, entry: ProfileEntry) -> Bool {
        let terms = query.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current).split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return true }
        let haystack = (section.title + "\n" + entry.text).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
        return terms.allSatisfy { haystack.contains($0) }
    }

    public func validate() throws {
        let data = try JSONEncoder().encode(self)
        _ = try profileCoreCall {
            RustBytes.withData(data) { aether_profile_validate($0) }
        }
    }

    public func mergingDates(from source: Self) throws -> Self {
        let baseData = try JSONEncoder().encode(self)
        let sourceData = try JSONEncoder().encode(source)
        let merged = try profileCoreCall {
            RustBytes.withData(baseData) { b in
                RustBytes.withData(sourceData) { s in
                    aether_profile_merge_dates(b, s)
                }
            }
        }
        return try JSONDecoder().decode(Self.self, from: merged)
    }
}

func profileCoreCall(_ call: () -> UnsafeMutableRawPointer?) throws -> Data {
    do {
        return try RustBuffer.takeOrMessage(call())
    } catch let error as RustMessageError {
        throw ProfileError.message(error.message.isEmpty ? "资料处理失败。" : error.message)
    }
}

public enum ProfileError: LocalizedError {
    case message(String)
    public var errorDescription: String? { if case let .message(text) = self { return text }; return nil }
}
