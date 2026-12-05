import Foundation

// WQVault — a small on-device vulnerability and PoC index.
// Seeds ship inside the app; remote lookups use the public NVD 2.0 API.
// Nothing here executes a payload: entries are references and detection notes.

public struct WQIntelligence: Codable, Sendable, Equatable {
    public let id: String
    public let component: String
    public let title: String
    public let summary: String
    public let fixed: String
    public let tags: [String]
    public let poc: String
    public let references: [String]

    public init(id: String, component: String, title: String, summary: String,
                fixed: String, tags: [String], poc: String, references: [String]) {
        self.id = id; self.component = component; self.title = title; self.summary = summary
        self.fixed = fixed; self.tags = tags; self.poc = poc; self.references = references
    }
}

public enum WQVaultError: Error, LocalizedError {
    case badQuery
    case remoteFailed(String)

    public var errorDescription: String? {
        switch self {
        case .badQuery: return "Enter a CVE ID or a keyword."
        case .remoteFailed(let s): return "NVD lookup failed: \(s)"
        }
    }
}

public actor WQVault {
    public static let shared = WQVault()

    private var entries: [WQIntelligence] = []
    private var loaded = false

    private struct Seed: Decodable { let entries: [WQIntelligence] }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let url = Bundle.main.url(forResource: "cve-seed", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let seed = try? JSONDecoder().decode(Seed.self, from: data) else { return }
        entries = seed.entries
    }

    public func all() -> [WQIntelligence] {
        loadIfNeeded()
        return entries
    }

    /// Local ranked search over the shipped index.
    public func search(_ query: String, limit: Int = 12) -> [WQIntelligence] {
        loadIfNeeded()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return Array(entries.prefix(limit)) }
        let words = q.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let scored = entries.compactMap { item -> (Int, WQIntelligence)? in
            let haystack = "\(item.id) \(item.component) \(item.title) \(item.summary) \(item.tags.joined(separator: " ")) \(item.poc)".lowercased()
            var score = 0
            if haystack.contains(q) { score += 100 }
            for word in words where haystack.contains(word) { score += 10 }
            if item.id.lowercased() == q { score += 500 }
            return score > 0 ? (score, item) : nil
        }
        return scored.sorted { $0.0 > $1.0 }.prefix(limit).map(\.1)
    }

    public func details(for id: String) -> WQIntelligence? {
        loadIfNeeded()
        let needle = id.uppercased()
        return entries.first { $0.id.uppercased() == needle }
    }

    /// Synchronous, dependency-free lookup used by the skill bridge, which
    /// cannot await inside a JavaScript callback.
    nonisolated public static func quickSearch(_ query: String, limit: Int = 5) -> [WQIntelligence] {
        struct Seed: Decodable { let entries: [WQIntelligence] }
        guard let url = Bundle.main.url(forResource: "cve-seed", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let seed = try? JSONDecoder().decode(Seed.self, from: data) else { return [] }
        let q = query.lowercased()
        guard !q.isEmpty else { return Array(seed.entries.prefix(limit)) }
        let words = q.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        return seed.entries.compactMap { item -> (Int, WQIntelligence)? in
            let hay = "\(item.id) \(item.component) \(item.title) \(item.summary) \(item.tags.joined())".lowercased()
            var score = hay.contains(q) ? 100 : 0
            for word in words where hay.contains(word) { score += 10 }
            return score > 0 ? (score, item) : nil
        }.sorted { $0.0 > $1.0 }.prefix(limit).map(\.1)
    }

    /// Live lookup against NVD 2.0. Used by the AI tool when the local index
    /// has no answer. Network is opt-in per query and never sends device data
    /// beyond the search text.
    public func remoteSearch(_ query: String, limit: Int = 5) async throws -> [WQIntelligence] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw WQVaultError.badQuery }
        var components = URLComponents(string: "https://services.nvd.nist.gov/rest/json/cves/2.0")!
        let isID = trimmed.uppercased().hasPrefix("CVE-") && trimmed.count < 30
        components.queryItems = isID
            ? [URLQueryItem(name: "cveId", value: trimmed.uppercased())]
            : [URLQueryItem(name: "keywordSearch", value: trimmed), URLQueryItem(name: "resultsPerPage", value: String(limit))]
        guard let url = components.url else { throw WQVaultError.badQuery }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("WQ-Coucou/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw WQVaultError.remoteFailed("HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        let decoder = JSONDecoder()
        struct CVEMeta: Decodable { let id: String; let published: String? }
        struct CItem: Decodable {
            let cve: CVEMeta
            let descriptions: [Desc]
            struct Desc: Decodable { let lang: String; let value: String }
        }
        struct Payload: Decodable { let vulnerabilities: [CItem]? }
        let payload = try decoder.decode(Payload.self, from: data)
        return (payload.vulnerabilities ?? []).prefix(limit).map { item in
            let text = item.descriptions.first(where: { $0.lang == "en" })?.value ?? item.descriptions.first?.value ?? ""
            return WQIntelligence(
                id: item.cve.id,
                component: "NVD",
                title: String(text.prefix(120)),
                summary: text,
                fixed: "See NVD references",
                tags: ["nvd", "remote"],
                poc: "Open the NVD record for references and patches; no payload is shipped.",
                references: ["https://nvd.nist.gov/vuln/detail/\(item.cve.id)"]
            )
        }
    }

    /// Text renderer kept short enough for the on-device model's context.
    nonisolated public static func brief(_ item: WQIntelligence) -> String {
        let tags = item.tags.prefix(4).joined(separator: ",")
        return "\(item.id) [\(item.component)] \(item.title). Fixed: \(item.fixed). Tags: \(tags). PoC/reference: \(String(item.poc.prefix(180)))"
    }
}
