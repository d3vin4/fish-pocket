import Foundation

// WQPoCFinder — on-device PoC lookup and download.
// Search uses GitHub's public repository API (unauthenticated, rate limited);
// downloads are plain source files saved under Documents/PoC/<CVE>/.

public struct WQPoCResult: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let detail: String
    public let stars: Int
    public let url: String
    public let cloneURL: String
    public let defaultBranch: String

    public var fullName: String { name }
}

public enum WQPoCFinder {
    public static func search(_ query: String) async throws -> [WQPoCResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let terms = trimmed.uppercased().contains("CVE-") ? "\(trimmed) poc" : "\(trimmed) poc exploit"
        var components = URLComponents(string: "https://api.github.com/search/repositories")!
        components.queryItems = [
            URLQueryItem(name: "q", value: terms),
            URLQueryItem(name: "sort", value: "stars"),
            URLQueryItem(name: "order", value: "desc"),
            URLQueryItem(name: "per_page", value: "15"),
        ]
        guard let url = components.url else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("WQ-Coucou/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw WQPoCError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let items = json["items"] as? [[String: Any]] ?? []
        return items.map { item in
            WQPoCResult(
                id: String(item["id"] as? Int ?? 0),
                name: item["full_name"] as? String ?? "",
                detail: item["description"] as? String ?? "",
                stars: item["stargazers_count"] as? Int ?? 0,
                url: item["html_url"] as? String ?? "",
                cloneURL: item["clone_url"] as? String ?? "",
                defaultBranch: item["default_branch"] as? String ?? "main"
            )
        }
    }

    public static func download(_ result: WQPoCResult, cve: String) async throws -> [String] {
        let safeCVE = cve.replacingOccurrences(of: "/", with: "-")
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { throw WQPoCError.noFolder }
        let folder = docs.appendingPathComponent("PoC", isDirectory: true)
            .appendingPathComponent(safeCVE, isDirectory: true)
            .appendingPathComponent(result.name.replacingOccurrences(of: "/", with: "_"), isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let api = "https://api.github.com/repos/\(result.name)/git/trees/\(result.defaultBranch)?recursive=1"
        guard let url = URL(string: api) else { throw WQPoCError.badURL }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("WQ-Coucou/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw WQPoCError.http((response as? HTTPURLResponse)?.statusCode ?? 0) }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let tree = json["tree"] as? [[String: Any]] ?? []
        let extensions = Set(["md", "txt", "py", "c", "h", "cpp", "cc", "rs", "js", "ts", "sh", "json", "yaml", "yml", "go", "java", "rb", "pl"])
        var saved: [String] = []
        for entry in tree {
            guard entry["type"] as? String == "blob",
                  let path = entry["path"] as? String,
                  extensions.contains((path as NSString).pathExtension.lowercased()),
                  (entry["size"] as? Int ?? 0) < 512 * 1024 else { continue }
            let raw = "https://raw.githubusercontent.com/\(result.name)/\(result.defaultBranch)/\(path)"
            guard let fileURL = URL(string: raw) else {
                continue
            }
            var fileRequest = URLRequest(url: fileURL, timeoutInterval: 30)
            fileRequest.setValue("WQ-Coucou/1.0", forHTTPHeaderField: "User-Agent")
            guard let (fileData, fileResponse) = try? await URLSession.shared.data(for: fileRequest),
                  (fileResponse as? HTTPURLResponse)?.statusCode == 200 else { continue }
            let destination = folder.appendingPathComponent(path)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileData.write(to: destination, options: .atomic)
            saved.append(destination.path)
            if saved.count >= 40 { break }
        }
        return saved
    }
}

public enum WQPoCError: Error, LocalizedError {
    case http(Int)
    case badURL
    case noFolder
    public var errorDescription: String? {
        switch self {
        case .http(let code): return "GitHub HTTP \(code)"
        case .badURL: return "Bad URL"
        case .noFolder: return "Documents folder unavailable"
        }
    }
}
