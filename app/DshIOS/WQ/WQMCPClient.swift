import Foundation

// WQMCPClient — real outbound MCP support, separate from the local WQMCPServer
// bridge. Each config has its own identity, endpoint and Keychain token.
// Tools from every connected server are registered into WQToolRegistry with a
// server-prefixed name so the AI can call them like any local tool.

public struct WQMCPServerConfig: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var url: String
    public var enabled: Bool
    /// Optional extra non-secret headers. Secrets go in the Keychain.
    public var headers: [String: String]

    public init(id: UUID = UUID(), name: String, url: String, enabled: Bool = true, headers: [String: String] = [:]) {
        self.id = id; self.name = name; self.url = url; self.enabled = enabled; self.headers = headers
    }
}

public struct WQMCPTool: Equatable, Identifiable {
    public let serverID: UUID
    public let name: String
    public let description: String
    public let parameters: [String: String]
    public let schema: [String: Any]
    public var id: String { "\(serverID.uuidString)-\(name)" }
    public var exposedName: String { "mcp_\(serverID.uuidString.prefix(8))_\(name)" }

    public static func == (lhs: WQMCPTool, rhs: WQMCPTool) -> Bool {
        lhs.id == rhs.id
    }
}

public enum WQMCPError: Error, LocalizedError {
    case badURL
    case http(Int)
    case invalid(String)
    case serverError(String)

    public var errorDescription: String? {
        switch self {
        case .badURL: return "Invalid MCP endpoint URL."
        case .http(let code): return "MCP server returned HTTP \(code)."
        case .invalid(let s): return s
        case .serverError(let s): return s
        }
    }
}

@MainActor
@Observable
public final class WQMCPClient {
    public static let shared = WQMCPClient()

    private let defaults = UserDefaults.standard
    private let configsKey = "wq.mcp.configs"
    public private(set) var configs: [WQMCPServerConfig] = []
    public private(set) var tools: [UUID: [WQMCPTool]] = [:]
    public private(set) var status: [UUID: String] = [:]
    public private(set) var connecting: Set<UUID> = []

    private var nextID = 1
    private var sessionIDs: [UUID: String] = [:]
    private var protocolVersions: [UUID: String] = [:]

    private init() { load() }

    private func load() {
        if let data = defaults.data(forKey: configsKey),
           let saved = try? JSONDecoder().decode([WQMCPServerConfig].self, from: data) {
            configs = saved
        }
        for config in configs where status[config.id] == nil { status[config.id] = "idle" }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(configs) { defaults.set(data, forKey: configsKey) }
    }

    public func add(_ config: WQMCPServerConfig) {
        configs.append(config)
        status[config.id] = "idle"
        save()
    }

    public func update(_ config: WQMCPServerConfig) {
        guard let index = configs.firstIndex(where: { $0.id == config.id }) else { return }
        configs[index] = config
        save()
    }

    public func delete(_ id: UUID) {
        if let config = configs.first(where: { $0.id == id }) { unregisterTools(for: config) }
        configs.removeAll { $0.id == id }
        tools[id] = nil
        status[id] = nil
        WQKeychain.delete("mcp-\(id.uuidString)")
        save()
    }

    public func setToken(_ token: String, for id: UUID) { WQKeychain.set(token, for: "mcp-\(id.uuidString)") }
    public func hasToken(_ id: UUID) -> Bool { WQKeychain.get("mcp-\(id.uuidString)") != nil }

    // MARK: - JSON-RPC transport (Streamable HTTP)

    private func post(_ config: WQMCPServerConfig, method: String, params: [String: Any] = [:]) async throws -> [String: Any] {
        guard let url = URL(string: config.url) else { throw WQMCPError.badURL }
        var request = URLRequest(url: url, timeoutInterval: 45)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        for (key, value) in config.headers { request.setValue(value, forHTTPHeaderField: key) }
        if let token = WQKeychain.get("mcp-\(config.id.uuidString)"), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let session = sessionIDs[config.id] { request.setValue(session, forHTTPHeaderField: "Mcp-Session-Id") }
        if let version = protocolVersions[config.id] { request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version") }
        let id = nextID; nextID += 1
        let body: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        guard (http?.statusCode ?? 0) == 200 else { throw WQMCPError.http(http?.statusCode ?? 0) }
        if let session = http?.value(forHTTPHeaderField: "Mcp-Session-Id") {
            sessionIDs[config.id] = session
        }
        let text = String(data: data, encoding: .utf8) ?? ""
        // Streamable HTTP may return plain JSON or SSE with several events.
        // Pick the JSON-RPC response that matches our request id.
        var payloads: [String] = []
        if text.contains("data:") {
            for line in text.split(separator: "\n") where line.hasPrefix("data:") {
                payloads.append(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces))
            }
        } else {
            payloads = [text]
        }
        var fallback: [String: Any]?
        for payload in payloads {
            guard let json = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { continue }
            fallback = json
            let responseID = json["id"] as? Int
            guard responseID == id else { continue }
            if let error = json["error"] as? [String: Any], let message = error["message"] as? String {
                throw WQMCPError.serverError(message)
            }
            return json["result"] as? [String: Any] ?? [:]
        }
        if let json = fallback, let error = json["error"] as? [String: Any], let message = error["message"] as? String {
            throw WQMCPError.serverError(message)
        }
        if let result = fallback?["result"] as? [String: Any] { return result }
        throw WQMCPError.invalid("MCP response did not contain a matching JSON-RPC result")
    }

    // MARK: - Connect / tools

    public func connect(_ config: WQMCPServerConfig) async {
        guard config.enabled, !connecting.contains(config.id) else { return }
        connecting.insert(config.id)
        status[config.id] = "connecting"
        defer { connecting.remove(config.id) }
        do {
            var negotiated = "2025-06-18"
            do {
                let result = try await post(config, method: "initialize", params: [
                    "protocolVersion": negotiated,
                    "capabilities": ["tools": [:]],
                    "clientInfo": ["name": "wq-coucou", "version": "1.0.0"],
                ])
                negotiated = result["protocolVersion"] as? String ?? negotiated
            } catch {
                // Older servers may only speak the first public revision.
                negotiated = "2024-11-05"
                let result = try await post(config, method: "initialize", params: [
                    "protocolVersion": negotiated,
                    "capabilities": ["tools": [:]],
                    "clientInfo": ["name": "wq-coucou", "version": "1.0.0"],
                ])
                negotiated = result["protocolVersion"] as? String ?? negotiated
            }
            protocolVersions[config.id] = negotiated
            var cursor: String?
            var all: [[String: Any]] = []
            repeat {
                var params: [String: Any] = [:]
                if let cursor { params["cursor"] = cursor }
                let result = try await post(config, method: "tools/list", params: params)
                all += result["tools"] as? [[String: Any]] ?? []
                cursor = result["nextCursor"] as? String
            } while (cursor?.isEmpty == false)
            let mapped = all.map { item -> WQMCPTool in
                let name = item["name"] as? String ?? "tool"
                let description = item["description"] as? String ?? ""
                let schema = item["inputSchema"] as? [String: Any] ?? [:]
                let properties = schema["properties"] as? [String: Any] ?? [:]
                var parameters: [String: String] = [:]
                for (key, value) in properties {
                    let info = value as? [String: Any] ?? [:]
                    parameters[key] = info["description"] as? String ?? (info["type"] as? String ?? "string")
                }
                return WQMCPTool(serverID: config.id, name: name, description: description, parameters: parameters, schema: schema)
            }
            tools[config.id] = mapped
            registerTools(for: config, tools: mapped)
            status[config.id] = "connected · \(mapped.count) tools"
        } catch {
            status[config.id] = "error: \(error.localizedDescription)"
            tools[config.id] = []
        }
    }

    public func disconnect(_ config: WQMCPServerConfig) {
        unregisterTools(for: config)
        tools[config.id] = nil
        sessionIDs[config.id] = nil
        status[config.id] = "disabled"
    }

    public func setEnabled(_ config: WQMCPServerConfig, _ enabled: Bool) {
        var updated = config
        updated.enabled = enabled
        update(updated)
        if enabled { Task { await connect(updated) } } else { disconnect(updated) }
    }

    public func reconnectAll() {
        for config in configs where config.enabled {
            Task { await connect(config) }
        }
    }

    private func registerTools(for config: WQMCPServerConfig, tools: [WQMCPTool]) {
        unregisterTools(for: config)
        for tool in tools {
            let exposed = tool.exposedName
            let description = "[\(config.name)] \(tool.description)"
            WQToolRegistry.shared.register(WQToolDescriptor(exposed, description, parameters: tool.parameters, inputSchema: tool.schema)) { args in
                try await self.callTool(config: config, name: tool.name, args: args)
            }
        }
    }

    private func unregisterTools(for config: WQMCPServerConfig) {
        let existing = tools[config.id] ?? []
        for tool in existing { WQToolRegistry.shared.unregister(tool.exposedName) }
    }

    public func callTool(config: WQMCPServerConfig, name: String, args: [String: Any]) async throws -> String {
        let result = try await post(config, method: "tools/call", params: ["name": name, "arguments": args])
        if let content = result["content"] as? [[String: Any]] {
            let texts = content.compactMap { $0["text"] as? String }
            if !texts.isEmpty { return texts.joined(separator: "\n") }
        }
        return String(describing: result)
    }
}
