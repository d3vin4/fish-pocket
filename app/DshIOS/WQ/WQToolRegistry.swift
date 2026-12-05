import Foundation
import UIKit

// WQToolRegistry — an MCP-style tool surface exposed to the on-device model
// and to any local/remote MCP client that speaks JSON-RPC 2.0.
// Every mutation is gated: the AI cannot change a file unless the operator
// switched "Allow AI writes" on in the app.

public struct WQToolDescriptor {
    public let name: String
    public let description: String
    public let parameters: [String: String]
    /// Full JSON Schema from an external server (MCP), preserved as-is.
    public let inputSchema: [String: Any]?
    public let mutating: Bool

    public init(_ name: String, _ description: String,
                parameters: [String: String] = [:], inputSchema: [String: Any]? = nil,
                mutating: Bool = false) {
        self.name = name
        self.description = description
        self.parameters = parameters
        self.inputSchema = inputSchema
        self.mutating = mutating
    }

    /// Local tools use a string schema; external MCP tools keep their own.
    public var schema: [String: Any] {
        inputSchema ?? [
            "type": "object",
            "properties": parameters.mapValues { ["type": "string", "description": $0] },
        ]
    }
}

public enum WQToolError: Error, LocalizedError {
    case unknown(String)
    case missing(String)
    case denied(String)

    public var errorDescription: String? {
        switch self {
        case .unknown(let n): return "Unknown tool: \(n)"
        case .missing(let p): return "Missing parameter: \(p)"
        case .denied(let m): return m
        }
    }
}

public final class WQToolRegistry {
    public static let shared = WQToolRegistry()

    public var allowMutations = false
    public var onMutation: ((String) async -> Bool)?
    public var onToolStarted: ((UUID, String, [String: Any]) -> Void)?
    public var onToolFinished: ((UUID, String, Bool) -> Void)?

    private var descriptors: [String: WQToolDescriptor] = [:]
    private var handlers: [String: ([String: Any]) async throws -> String] = [:]
    private let lock = NSRecursiveLock()

    public init() {
        registerCoreTools()
    }

    public func register(_ descriptor: WQToolDescriptor,
                         handler: @escaping ([String: Any]) async throws -> String) {
        lock.lock(); defer { lock.unlock() }
        descriptors[descriptor.name] = descriptor
        handlers[descriptor.name] = handler
    }

    public func unregister(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        descriptors.removeValue(forKey: name)
        handlers.removeValue(forKey: name)
    }

    public func list() -> [WQToolDescriptor] {
        lock.lock(); defer { lock.unlock() }
        return descriptors.values.sorted { $0.name < $1.name }
    }

    private func string(_ args: [String: Any], _ key: String) throws -> String {
        if let value = args[key] as? String, !value.isEmpty { return value }
        let aliases: [String: [String]] = [
            "path": ["file", "filePath", "filepath", "target", "filename", "dir", "directory"],
            "query": ["q", "search", "text", "keyword"],
            "root": ["base", "folder", "dir", "directory"],
            "url": ["uri", "endpoint", "link"],
            "text": ["content", "body", "value"],
            "source": ["code", "src", "content"],
            "bundleId": ["bundle_id", "bundle", "id"],
        ]
        let lower = key.lowercased()
        for (candidate, value) in args {
            if candidate.lowercased() == lower, let text = value as? String, !text.isEmpty { return text }
            if let names = aliases[key], names.contains(where: { $0.lowercased() == candidate.lowercased() }),
               let text = value as? String, !text.isEmpty { return text }
        }
        throw WQToolError.missing(key)
    }

    private func int(_ args: [String: Any], _ key: String, default fallback: Int) -> Int {
        if let n = args[key] as? Int { return n }
        if let n = args[key] as? NSNumber { return n.intValue }
        if let s = args[key] as? String, let n = Int(s) { return n }
        return fallback
    }

    public func call(_ name: String, args: [String: Any]) async throws -> String {
        lock.lock()
        let descriptor = descriptors[name]
        let handler = handlers[name]
        lock.unlock()
        guard let descriptor, let handler else { throw WQToolError.unknown(name) }
        if descriptor.mutating && !allowMutations {
            throw WQToolError.denied("Writes are off. Turn on \"Allow AI writes\" in WQ Coucou settings.")
        }
        if descriptor.mutating, let confirm = onMutation {
            let summary = args.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            guard await confirm("\(name): \(summary)") else { throw WQToolError.denied("The operator denied this action.") }
        }
        let callID = UUID()
        onToolStarted?(callID, name, args)
        do {
            try Task.checkCancellation()
            let output = try await handler(args)
            try Task.checkCancellation()
            onToolFinished?(callID, output, false)
            return output
        } catch {
            onToolFinished?(callID, error.localizedDescription, true)
            throw error
        }
    }

    // MARK: - Built-in tools

    private func registerCoreTools() {
        let escape = WQEscape.shared

        register(WQToolDescriptor("escape_status",
            "Health of the worse_query primitive: App Group, iOS build, patch state, active tokens.",
            parameters: [:])) { _ in
            let status = escape.status().map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "\n")
            return status
        }

        register(WQToolDescriptor("fs_containers",
            "Enumerate MCM container paths by inode with fsgetpath. Kinds: Application, AppGroup, SystemGroup, System, InternalDaemon, PluginKitPlugin.",
            parameters: ["kind": "container family", "limit": "max paths (default 100)"])) { args in
            let kind = (args["kind"] as? String) ?? "Application"
            let roots = WQEscape.containerRoots
            let root = roots.first { $0.localizedCaseInsensitiveContains(kind) } ?? roots[0]
            let limit = self.int(args, "limit", default: 100)
            let paths = escape.enumerate(prefix: root)
            return paths.prefix(limit).map { path in
                let ident = escape.containerIdentifier(path) ?? "(no identifier)"
                return "\(ident): \(path)"
            }.joined(separator: "\n").nilIfEmpty ?? "No containers found under \(root)."
        }

        register(WQToolDescriptor("fs_list", "List a directory inside any reachable container.",
            parameters: ["path": "absolute path"])) { args in
            let path = try self.string(args, "path")
            return try escape.list(path).joined(separator: "\n").nilIfEmpty ?? "(empty directory)"
        }

        register(WQToolDescriptor("fs_read", "Read text from a file in a reachable container.",
            parameters: ["path": "absolute path", "maxBytes": "maximum bytes (default 65536)"])) { args in
            let path = try self.string(args, "path")
            return try escape.text(path, maxBytes: self.int(args, "maxBytes", default: 65_536))
        }

        register(WQToolDescriptor("fs_write", "Write text to a file in a reachable container. Requires Allow AI writes.",
            parameters: ["path": "absolute path", "text": "new contents"], mutating: true)) { args in
            let path = try self.string(args, "path")
            let text = try self.string(args, "text")
            guard let data = text.data(using: .utf8) else { throw WQToolError.missing("text") }
            return try escape.write(path, data: data) ? "Wrote \(text.count) bytes to \(path)" : "Write failed"
        }

        register(WQToolDescriptor("fs_delete", "Delete a file in a reachable container. Requires Allow AI writes.",
            parameters: ["path": "absolute path"], mutating: true)) { args in
            let path = try self.string(args, "path")
            return try escape.remove(path) ? "Deleted \(path)" : "Delete failed"
        }

        register(WQToolDescriptor("fs_grant", "Explicitly acquire a sandbox extension for one path.",
            parameters: ["path": "absolute path"])) { args in
            let path = try self.string(args, "path")
            return escape.grant(path) ? "Token held for \(path)" : "No token for \(path)"
        }

        register(WQToolDescriptor("deep_lookup", "Search containers by bundle ID, identifier or name without loading every app. Optionally limit to one root.",
            parameters: ["query": "bundle id, identifier, name or absolute path", "root": "optional container root", "limit": "max matches (default 20)"])) { args in
            let query = try self.string(args, "query")
            let roots = (args["root"] as? String).map { [$0] }
            let hits = WQDeepTools.lookup(query, roots: roots, limit: self.int(args, "limit", default: 20))
            return hits.map { "\($0.identifier.isEmpty ? "(no id)" : $0.identifier): \($0.path)" }
                .joined(separator: "\n").nilIfEmpty ?? "No matching container."
        }

        register(WQToolDescriptor("deep_search", "Recursively search file and folder names under a path (bounded).",
            parameters: ["root": "directory", "query": "name fragment", "limit": "max results (default 80)"])) { args in
            let root = try self.string(args, "root")
            let query = try self.string(args, "query")
            return WQDeepTools.search(root: root, query: query, limit: self.int(args, "limit", default: 80))
                .joined(separator: "\n").nilIfEmpty ?? "No match."
        }

        register(WQToolDescriptor("plist_read", "Read a property list value or its top-level keys.",
            parameters: ["path": "plist path", "key": "optional key"])) { args in
            let path = try self.string(args, "path")
            return try WQDeepTools.plistRead(path: path, key: args["key"] as? String)
        }

        register(WQToolDescriptor("plist_write", "Set one plist key (string/bool/number) in place. Requires Allow AI writes.",
            parameters: ["path": "plist path", "key": "key", "value": "value"], mutating: true)) { args in
            let path = try self.string(args, "path")
            let key = try self.string(args, "key")
            let value = try self.string(args, "value")
            return try WQDeepTools.plistWrite(path: path, key: key, value: value)
        }

        register(WQToolDescriptor("sqlite_query", "Copy a SQLite database (with -wal/-shm) and run a read-only SQL query.",
            parameters: ["path": "database path", "sql": "SQL query"])) { args in
            let path = try self.string(args, "path")
            let sql = try self.string(args, "sql")
            return try WQDeepTools.sqliteQuery(path: path, sql: sql)
        }

        register(WQToolDescriptor("cache_clean", "Clear Library/Caches and tmp of an app's containers. Requires Allow AI writes.",
            parameters: ["bundleId": "bundle identifier"], mutating: true)) { args in
            let bundle = try self.string(args, "bundleId")
            return try WQDeepTools.cacheClean(bundleID: bundle)
        }

        register(WQToolDescriptor("app_backup", "Zip an app's Documents and Library into Exports. Requires Allow AI writes.",
            parameters: ["bundleId": "bundle identifier"], mutating: true)) { args in
            let bundle = try self.string(args, "bundleId")
            return try WQDeepTools.backupApp(bundleID: bundle)
        }

        register(WQToolDescriptor("fs_export", "Copy a reachable file into the app's Exports folder and return its shareable path.",
            parameters: ["path": "absolute path"])) { args in
            let path = try self.string(args, "path")
            return try escape.exportToDocuments(path)
        }

        register(WQToolDescriptor("fs_mkdir", "Create a directory inside a reachable container. Requires Allow AI writes.",
            parameters: ["path": "absolute path"], mutating: true)) { args in
            let path = try self.string(args, "path")
            return try escape.createDirectory(path) ? "Created \(path)" : "mkdir failed"
        }

        register(WQToolDescriptor("fs_copy", "Copy a file or folder. Requires Allow AI writes.",
            parameters: ["from": "source path", "to": "destination path"], mutating: true)) { args in
            let from = try self.string(args, "from"), to = try self.string(args, "to")
            return try escape.copyItem(from, to) ? "Copied \(from) → \(to)" : "copy failed"
        }

        register(WQToolDescriptor("fs_move", "Move a file or folder. Requires Allow AI writes.",
            parameters: ["from": "source path", "to": "destination path"], mutating: true)) { args in
            let from = try self.string(args, "from"), to = try self.string(args, "to")
            return try escape.moveItem(from, to) ? "Moved \(from) → \(to)" : "move failed"
        }

        register(WQToolDescriptor("cve_search", "Search the on-device CVE and PoC index by ID, product or keyword.",
            parameters: ["query": "CVE ID or keyword", "limit": "results (default 8)"])) { args in
            let query = try self.string(args, "query")
            let items = await WQVault.shared.search(query, limit: self.int(args, "limit", default: 8))
            return items.map { WQVault.brief($0) }.joined(separator: "\n").nilIfEmpty
                ?? "No local match. Try cve_remote."
        }

        register(WQToolDescriptor("cve_details", "Full details and references for one CVE ID.",
            parameters: ["id": "CVE ID"])) { args in
            let id = try self.string(args, "id")
            guard let item = await WQVault.shared.details(for: id) else { return "No local entry for \(id)." }
            return "\(item.id): \(item.summary)\nFixed: \(item.fixed)\nPoC/reference: \(item.poc)\nLinks: \(item.references.joined(separator: ", "))"
        }

        register(WQToolDescriptor("cve_remote", "Look up a CVE or keyword on the public NVD 2.0 API (network required).",
            parameters: ["query": "CVE ID or keyword", "limit": "results (default 5)"])) { args in
            let query = try self.string(args, "query")
            let items = try await WQVault.shared.remoteSearch(query, limit: self.int(args, "limit", default: 5))
            return items.map { WQVault.brief($0) }.joined(separator: "\n").nilIfEmpty ?? "Nothing from NVD."
        }

        register(WQToolDescriptor("skill_list", "List installed AI skills and what they do.",
            parameters: [:])) { _ in
            let skills = await WQSkillRunner.shared.list()
            return skills.map { "\($0.name): \($0.summary)" }.joined(separator: "\n").nilIfEmpty ?? "No skills installed."
        }

        register(WQToolDescriptor("skill_run", "Run a skill by name with a JSON input string. Requires Allow AI writes.",
            parameters: ["name": "skill name", "input": "JSON object as text"], mutating: true)) { args in
            let name = try self.string(args, "name")
            let input = args["input"] as? String ?? "{}"
            return try await WQSkillRunner.shared.run(name: name, input: input)
        }

        register(WQToolDescriptor("probe_run",
            "Run a native on-device probe. Names: file_stat, container_metadata, plist_keys, http_probe, tcp_probe, own_entitlements, defaults_keys.",
            parameters: ["name": "probe name", "args": "JSON object of arguments"])) { args in
            let probe = try self.string(args, "name")
            var probeArgs: [String: Any] = [:]
            if let text = args["args"] as? String,
               let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
                probeArgs = object
            } else if let object = args["args"] as? [String: Any] {
                probeArgs = object
            }
            return try await WQProbe.run(name: probe, args: probeArgs)
        }

        for language in WQCompiler.languages {
            let name = "compile_\(language)"
            register(WQToolDescriptor(name,
                "Compile \(language) source with Compiler Explorer and return the real build log and optional stdout. Source leaves the device.",
                parameters: ["source": "full source code", "run": "true to execute on Compiler Explorer"], mutating: false)) { args in
                let source = try self.string(args, "source")
                let run = (args["run"] as? Bool) ?? ((args["run"] as? String) == "true")
                return try await WQCompiler.compile(language: language, source: source, run: run)
            }
        }

        register(WQToolDescriptor("poc_search", "Search GitHub for public PoC repositories for a CVE or keyword.",
            parameters: ["query": "CVE ID or keyword"])) { args in
            let query = try self.string(args, "query")
            let results = try await WQPoCFinder.search(query)
            return results.map { "\($0.name) ★\($0.stars)\n\($0.url)\n\($0.detail)" }
                .joined(separator: "\n\n").nilIfEmpty ?? "No PoC repository found."
        }

        register(WQToolDescriptor("poc_download", "Download source files from the top PoC repositories for a CVE into Documents/PoC.",
            parameters: ["query": "CVE ID or keyword", "limit": "max repositories (default 3)"])) { args in
            let query = try self.string(args, "query")
            let limit = self.int(args, "limit", default: 3)
            let results = try await WQPoCFinder.search(query)
            var saved: [String] = []
            for result in results.prefix(max(1, limit)) {
                saved += (try? await WQPoCFinder.download(result, cve: query)) ?? []
            }
            return saved.isEmpty ? "No source files downloaded." : saved.joined(separator: "\n")
        }

        register(WQToolDescriptor("device_audit", "Run a local defensive audit of this app and device: passcode, ATS, App Group, file protection, keychain.",
            parameters: [:])) { _ in
            WQSecurityAudit.report()
        }

        register(WQToolDescriptor("device_info",
            "Device facts: model, iOS version, build, language, intelligence availability.",
            parameters: [:])) { _ in
            let device = UIDevice.current
            let lang = Locale.current.language.languageCode?.identifier ?? "en"
            return """
            model=\(device.model) name=\(device.name)
            ios=\(device.systemVersion) build=\(escape.systemBuild())
            language=\(lang) patchedEscape=\(escape.isPatchedBuild())
            """
        }
    }

    // MARK: - JSON-RPC / MCP

    public func handleJSONRPC(_ body: Data) async -> Data {
        var id: Any = NSNull()
        var method = ""
        var params: [String: Any] = [:]
        do {
            let object = try JSONSerialization.jsonObject(with: body)
            guard let dict = object as? [String: Any] else { return rpcError(-32600, "Invalid Request", id: id) }
            id = dict["id"] ?? NSNull()
            method = dict["method"] as? String ?? ""
            if let p = dict["params"] as? [String: Any] { params = p }
        } catch {
            return rpcError(-32700, "Parse error", id: id)
        }

        let result: [String: Any]
        switch method {
        case "initialize":
            result = [
                "protocolVersion": "2025-06-18",
                "capabilities": ["tools": ["listChanged": false], "resources": [:], "prompts": [:]],
                "serverInfo": ["name": "wq-coucou", "version": "1.0.0"],
            ]
        case "ping":
            result = [:]
        case "tools/list":
            result = ["tools": list().map { descriptor in
                [
                    "name": descriptor.name,
                    "description": descriptor.description,
                    "inputSchema": [
                        "type": "object",
                        "properties": descriptor.parameters.mapValues { ["type": "string", "description": $0] },
                    ],
                ] as [String: Any]
            }]
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            do {
                let text = try await call(name, args: args)
                result = ["content": [["type": "text", "text": text]], "isError": false]
            } catch {
                result = ["content": [["type": "text", "text": error.localizedDescription]], "isError": true]
            }
        case "resources/list":
            let roots = WQEscape.containerRoots.map { ["uri": "wqfs://\($0)", "name": $0] }
            result = ["resources": roots]
        case "prompts/list":
            result = ["prompts": [
                ["name": "audit_container", "description": "Audit a container for interesting files.",
                 "arguments": [["name": "path", "required": true]]],
                ["name": "find_cve", "description": "Find CVEs and references for a component.",
                 "arguments": [["name": "query", "required": true]]],
            ]]
        default:
            return rpcError(-32601, "Method not found: \(method)", id: id)
        }
        let payload: [String: Any] = ["jsonrpc": "2.0", "id": id, "result": result]
        return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
    }

    private func rpcError(_ code: Int, _ message: String, id: Any) -> Data {
        let payload: [String: Any] = [
            "jsonrpc": "2.0", "id": id,
            "error": ["code": code, "message": message],
        ]
        return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
