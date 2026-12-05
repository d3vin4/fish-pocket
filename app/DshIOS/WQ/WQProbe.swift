import Foundation
#if canImport(Network)
import Network
#endif

// WQProbe — native, parameterized probes that run on this iPhone, plus a
// remote compiler bridge for C, C++ and Rust.
//
// iOS has no compiler and no API to run freshly built native code inside an
// app, so the compile tools send source to the public Compiler Explorer API
// and return its real build log and stdout. Device probes (files, metadata,
// HTTP, TCP) run natively on the phone through the same WQEscape grant layer
// as the rest of the app.

public struct WQProbeDescriptor: Sendable {
    public let name: String
    public let summary: String
    public let parameters: [String: String]
    public init(name: String, summary: String, parameters: [String: String]) {
        self.name = name; self.summary = summary; self.parameters = parameters
    }
}

public enum WQProbe {
    public static let descriptors: [WQProbeDescriptor] = [
        WQProbeDescriptor(name: "file_stat", summary: "stat() a path in a reachable container", parameters: ["path": "absolute path"]),
        WQProbeDescriptor(name: "container_metadata", summary: "Read .com.apple.mobile_container_manager.metadata.plist", parameters: ["path": "container path"]),
        WQProbeDescriptor(name: "plist_keys", summary: "List top-level keys of a plist file", parameters: ["path": "absolute path"]),
        WQProbeDescriptor(name: "http_probe", summary: "HTTP status and headers for a URL", parameters: ["url": "http(s) URL"]),
        WQProbeDescriptor(name: "tcp_probe", summary: "Open a TCP connection to host:port", parameters: ["host": "host", "port": "port", "timeout": "seconds (default 4)"]),
        WQProbeDescriptor(name: "own_entitlements", summary: "Read this app's entitlements", parameters: [:]),
        WQProbeDescriptor(name: "defaults_keys", summary: "List this app's NSUserDefaults keys", parameters: [:]),
    ]

    public static func run(name: String, args: [String: Any]) async throws -> String {
        switch name {
        case "file_stat":
            guard let path = args["path"] as? String else { throw WQProbeError.missing("path") }
            let p = path
            guard WQEscape.shared.exists(p) else { return "missing: \(p)" }
            let attrs = try FileManager.default.attributesOfItem(atPath: p)
            let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
            let type = (attrs[.type] as? FileAttributeType)?.rawValue ?? "unknown"
            let modified = (attrs[.modificationDate] as? Date)?.formatted(.iso8601) ?? "?"
            return "exists=true type=\(type) size=\(size) modified=\(modified) path=\(p)"
        case "container_metadata":
            guard let path = args["path"] as? String else { throw WQProbeError.missing("path") }
            let meta = path + "/.com.apple.mobile_container_manager.metadata.plist"
            let text = try WQEscape.shared.text(meta, maxBytes: 256 * 1024)
            return text
        case "plist_keys":
            guard let path = args["path"] as? String else { throw WQProbeError.missing("path") }
            let data = try WQEscape.shared.read(path, maxBytes: 1024 * 1024)
            guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
                return "Not a plist"
            }
            if let dict = obj as? [String: Any] { return dict.keys.sorted().joined(separator: "\n") }
            return "plist root is a list with \((obj as? [Any])?.count ?? 0) entries"
        case "http_probe":
            guard let urlString = args["url"] as? String, let url = URL(string: urlString) else { throw WQProbeError.missing("url") }
            var request = URLRequest(url: url, timeoutInterval: 15)
            request.httpMethod = "HEAD"
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return "Not HTTP" }
            let headers = http.allHeaderFields.map { "\($0.key): \($0.value)" }.sorted().joined(separator: "\n")
            return "status=\(http.statusCode)\n\(headers)"
        case "tcp_probe":
            guard let host = args["host"] as? String else { throw WQProbeError.missing("host") }
            let port = (args["port"] as? Int) ?? Int(args["port"] as? String ?? "") ?? 0
            let timeout = (args["timeout"] as? Double) ?? 4
            guard port > 0, port <= 65535 else { throw WQProbeError.missing("port (1-65535)") }
            return await tcpProbe(host: host, port: UInt16(port), timeout: timeout)
        case "own_entitlements":
            return ["com.apple.security.application-groups", "com.apple.developer.icloud-services", "get-task-allow"]
                .map { "\($0)=\(WQEscape.shared.hasEntitlement($0))" }.joined(separator: "\n")
        case "defaults_keys":
            let keys = UserDefaults.standard.dictionaryRepresentation().keys.sorted()
            return keys.prefix(300).joined(separator: "\n")
        default:
            throw WQProbeError.unknown(name)
        }
    }

    private static func tcpProbe(host: String, port: UInt16, timeout: Double) async -> String {
        #if canImport(Network)
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return "bad port" }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "wq.probe.tcp")
        return await withCheckedContinuation { continuation in
            let box = ResumeBox(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    box.resume("connected to \(host):\(port)")
                case .failed(let error):
                    box.resume("failed: \(error.localizedDescription)")
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                connection.cancel()
                box.resume("timeout after \(timeout)s")
            }
        }
        #else
        return "Network framework unavailable"
        #endif
    }

    private final class ResumeBox {
        let continuation: CheckedContinuation<String, Never>
        private var done = false
        private let lock = NSLock()
        init(_ continuation: CheckedContinuation<String, Never>) { self.continuation = continuation }
        func resume(_ text: String) {
            lock.lock(); defer { lock.unlock() }
            guard !done else { return }
            done = true
            continuation.resume(returning: text)
        }
    }
}

public enum WQProbeError: Error, LocalizedError {
    case missing(String)
    case unknown(String)
    case compile(String)

    public var errorDescription: String? {
        switch self {
        case .missing(let s): return "Missing parameter: \(s)"
        case .unknown(let s): return "Unknown probe: \(s)"
        case .compile(let s): return s
        }
    }
}

// MARK: - Remote compile (Compiler Explorer)

public enum WQCompiler {
    public static let languages = ["c", "cpp", "rust"]

    public static func compile(language: String, source: String, run: Bool) async throws -> String {
        guard languages.contains(language) else { throw WQProbeError.compile("Language must be c, cpp or rust.") }
        let compiler = try await compilerID(for: language)
        guard let url = URL(string: "https://godbolt.org/api/compiler/\(compiler)/compile") else {
            throw WQProbeError.compile("Bad compiler URL")
        }
        var request = URLRequest(url: url, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let body: [String: Any] = [
            "source": source,
            "lang": language,
            "allowStoreCodeDebug": false,
            "options": [
                "userArguments": "",
                "compilerOptions": ["executorRequest": true],
                "executeParameters": ["args": "", "stdin": ""],
                "filters": ["execute": run],
                "tools": [],
                "libraries": [],
            ],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw WQProbeError.compile("Compiler Explorer HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        var out: [String] = []
        out.append("compiler=\(compiler) exit=\(json["code"] ?? 0)")
        if let build = json["buildResult"] as? [String: Any] {
            let code = build["code"] as? Int ?? 0
            out.append("build exit=\(code)")
            out.append(text(build["stderr"]) + text(build["stdout"]))
        }
        if let stderr = json["stderr"] as? [[String: Any]], !stderr.isEmpty {
            out.append(stderr.compactMap { $0["text"] as? String }.joined(separator: "\n"))
        }
        if let stdout = json["stdout"] as? [[String: Any]], !stdout.isEmpty {
            out.append(stdout.compactMap { $0["text"] as? String }.joined(separator: "\n"))
        }
        return out.joined(separator: "\n").nilIfEmpty ?? "(no compiler output)"
    }

    private static func compilerID(for language: String) async throws -> String {
        let known: [String: String] = [
            "c": "cg151",
            "cpp": "g151",
            "rust": "r1900",
        ]
        // Ask the public catalog first so ids never go stale.
        if let url = URL(string: "https://godbolt.org/api/compilers/\(language)") {
            var request = URLRequest(url: url)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if let (data, _) = try? await URLSession.shared.data(for: request),
               let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
               let first = list.first?["id"] as? String {
                return first
            }
        }
        if let fallback = known[language] { return fallback }
        throw WQProbeError.compile("No compiler found for \(language)")
    }

    private static func text(_ value: Any?) -> String {
        guard let array = value as? [[String: Any]] else { return "" }
        return array.compactMap { $0["text"] as? String }.joined(separator: "\n")
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
