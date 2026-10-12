import Foundation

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
        if let native = try? JSONDecoder().decode(Self.self, from: data), native.version == 1 { return native }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = (root["profileV2"] as? [String: Any]) ?? (root["sections"] != nil ? root : nil),
              let sections = profile["sections"] as? [String: Any] else { throw ProfileError.message("无法识别资料格式，请选择 Aether 或 OpenJobAutofill JSON。") }
        func entry(_ raw: [String: Any], title: String) -> ProfileEntry {
            let values = raw["values"] as? [String: Any] ?? [:]
            var fields = values.keys.sorted().map { key -> ProfileField in
                let value = values[key].map { $0 as? String ?? String(describing: $0) } ?? ""
                let parts = value.split(separator: "-")
                let isDate = parts.count >= 1 && parts.count <= 3 && parts.first?.count == 4 && parts.allSatisfy { $0.allSatisfy(\.isNumber) }
                return ProfileField(label: key, value: value, precision: isDate ? [1: "年", 2: "月", 3: "日"][parts.count]! : "文本")
            }
            fields += (raw["custom"] as? [[String: Any]] ?? []).map { ProfileField(label: $0["label"] as? String ?? "自定义字段", value: $0["value"] as? String ?? "") }
            return ProfileEntry(title: raw["title"] as? String ?? title, fields: fields)
        }
        let order = ["basic", "intention", "education", "internship", "work", "performance", "project", "student", "awards", "language", "computer", "certificates", "family", "training", "papers", "patent", "self", "declarations", "other"]
        let keys = order.filter { sections[$0] != nil } + sections.keys.filter { !order.contains($0) }.sorted()
        var result = keys.compactMap { key -> ProfileSection? in
            guard let raw = sections[key] as? [String: Any] else { return nil }
            let title = raw["title"] as? String ?? key
            let entries = (raw["items"] as? [[String: Any]]).map { $0.enumerated().map { entry($0.element, title: "条目 \($0.offset + 1)") } } ?? [entry(raw, title: title)]
            return ProfileSection(title: title, entries: entries)
        }
        for raw in profile["customSections"] as? [[String: Any]] ?? [] {
            let title = raw["title"] as? String ?? "自定义分类"
            result.append(ProfileSection(title: title, entries: (raw["items"] as? [[String: Any]] ?? [raw]).map { entry($0, title: title) }))
        }
        return Self(sections: result)
    }
    public func matches(_ query: String, section: ProfileSection, entry: ProfileEntry) -> Bool {
        let terms = query.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current).split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return true }
        let haystack = (section.title + "\n" + entry.text).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
        return terms.allSatisfy { haystack.contains($0) }
    }
    public func validate() throws {
        let ids = sections.map(\.id) + sections.flatMap { $0.entries.map(\.id) } + sections.flatMap { $0.entries.flatMap { $0.fields.map(\.id) } }
        guard Set(ids).count == ids.count else { throw ProfileError.message("资料包含重复标识。") }
        for f in sections.flatMap({ $0.entries.flatMap(\.fields) }) where f.precision != "文本" && !f.value.isEmpty {
            let format = ["年":"yyyy", "月":"yyyy-MM", "日":"yyyy-MM-dd"][f.precision]
            guard let format else { throw ProfileError.message("日期精度无效。") }
            let parser = DateFormatter(); parser.locale = Locale(identifier: "en_US_POSIX"); parser.dateFormat = format; parser.isLenient = false
            guard let date = parser.date(from: f.value), parser.string(from: date) == f.value else { throw ProfileError.message("日期“\(f.label)”须采用 \(format) 格式；至今等文字请选择文本。") }
        }
    }
    public func mergingDates(from source: Self) throws -> Self {
        try source.validate()
        var result = self
        for section in source.sections {
            let matches = result.sections.indices.filter { result.sections[$0].title == section.title }
            guard matches.count == 1, let s = matches.first else { continue }
            for entry in section.entries {
                let entries = result.sections[s].entries.indices.filter { result.sections[s].entries[$0].title == entry.title }
                guard entries.count == 1, let e = entries.first else { continue }
                for field in entry.fields where field.precision != "文本" && !field.value.isEmpty {
                    let fields = result.sections[s].entries[e].fields.indices.filter { result.sections[s].entries[e].fields[$0].label == field.label }
                    if fields.isEmpty {
                        result.sections[s].entries[e].fields.append(ProfileField(label: field.label, value: field.value, precision: field.precision))
                    } else {
                        for f in fields {
                            let current = result.sections[s].entries[e].fields[f]
                            // More detailed local dates must not be downgraded by a month/year source.
                            let rank = ["文本": 0, "年": 1, "月": 2, "日": 3]
                            guard rank[field.precision, default: 0] >= rank[current.precision, default: 0] else { continue }
                            result.sections[s].entries[e].fields[f].value = field.value
                            result.sections[s].entries[e].fields[f].precision = field.precision
                        }
                    }
                }
            }
        }
        try result.validate()
        return result
    }
}
public enum ProfileError: LocalizedError {
    case message(String)
    public var errorDescription: String? { if case let .message(text) = self { return text }; return nil }
}
