import Foundation
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif

// WQSkillRunner — small JavaScript skills with a restricted bridge.
// Skills are data, not binaries: they can read/list through the sandbox
// extension and query the local CVE index, and they return text. Scripts are
// capped in size and run off the main thread.

public struct WQSkill: Sendable {
    public let name: String
    public let summary: String
    public let script: String
    public let builtIn: Bool

    public init(name: String, summary: String, script: String, builtIn: Bool = false) {
        self.name = name; self.summary = summary; self.script = script; self.builtIn = builtIn
    }
}

@objc protocol WQSkillJSExport: JSExport {
    func read(_ path: String) -> String
    func list(_ path: String) -> String
    func cve(_ query: String) -> String
    func log(_ text: String)
}

private final class WQSkillBridge: NSObject, WQSkillJSExport {
    private let logs = NSLock()
    private var lines: [String] = []

    func read(_ path: String) -> String {
        do { return try WQEscape.shared.text(path, maxBytes: 256 * 1024) }
        catch { return "ERROR: \(error.localizedDescription)" }
    }

    func list(_ path: String) -> String {
        do { return try WQEscape.shared.list(path).joined(separator: "\n") }
        catch { return "ERROR: \(error.localizedDescription)" }
    }

    func cve(_ query: String) -> String {
        let items = WQVault.quickSearch(query, limit: 5)
        return items.map { WQVault.brief($0) }.joined(separator: "\n").nilIfEmpty ?? "No match."
    }

    func log(_ text: String) {
        logs.lock(); lines.append(text); logs.unlock()
    }

    func drainLogs() -> String {
        logs.lock(); defer { logs.unlock() }
        let text = lines.joined(separator: "\n")
        lines.removeAll()
        return text
    }
}

public actor WQSkillRunner {
    public static let shared = WQSkillRunner()

    private let builtIns: [WQSkill] = [
        WQSkill(name: "container-report",
                summary: "Read an app container's metadata plist and list its top level.",
                script: """
                function run(input) {
                  var args = JSON.parse(input);
                  var path = args.path || "";
                  if (!path) return "path is required";
                  var names = wq.list(path);
                  var meta = "";
                  try { meta = wq.read(path + "/.com.apple.mobile_container_manager.metadata.plist"); } catch (e) {}
                  return "Top level:\\n" + names + "\\n\\nMetadata:\\n" + meta.slice(0, 2000);
                }
                """,
                builtIn: true),
        WQSkill(name: "cve-brief",
                summary: "Summarize local CVE matches for a keyword.",
                script: """
                function run(input) {
                  var args = JSON.parse(input);
                  return wq.cve(args.query || "");
                }
                """,
                builtIn: true),
        WQSkill(name: "config-find",
                summary: "Search a plist/text file for lines containing a keyword.",
                script: """
                function run(input) {
                  var args = JSON.parse(input);
                  var text = wq.read(args.path || "");
                  var needle = (args.needle || "").toLowerCase();
                  var hits = text.split("\\n").filter(function(l){ return l.toLowerCase().indexOf(needle) >= 0; });
                  return hits.slice(0, 80).join("\\n") || "no hits";
                }
                """,
                builtIn: true),
    ]

    private var userSkills: [WQSkill]?

    private func skills() -> [WQSkill] {
        var result = builtIns
        let fm = FileManager.default
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first
        if let dir = documents?.appendingPathComponent("Skills", isDirectory: true) {
            let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension.lowercased() == "js" {
                guard let script = try? String(contentsOf: file, encoding: .utf8), script.count <= 128 * 1024 else { continue }
                let name = file.deletingPathExtension().lastPathComponent
                result.append(WQSkill(name: name, summary: "User skill: \(name)", script: script))
            }
        }
        return result
    }

    public func list() -> [WQSkill] { skills() }

    public func run(name: String, input: String) throws -> String {
        guard let skill = skills().first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw WQToolError.unknown(name)
        }
        #if canImport(JavaScriptCore)
        guard let context = JSContext() else { return "JavaScript runtime unavailable." }
        let bridge = WQSkillBridge()
        context.setObject(bridge, forKeyedSubscript: "wq" as NSString)
        context.setObject("WQ Coucou", forKeyedSubscript: "__app" as NSString)
        context.exceptionHandler = { _, exception in
            bridge.log("JS error: \(exception?.toString() ?? "unknown")")
        }
        _ = context.evaluateScript(skill.script)
        context.setObject(input, forKeyedSubscript: "__input" as NSString)
        let call = context.evaluateScript("(function(){ if (typeof run === 'function') return run(__input); return 'Skill has no run(input) function.'; })()")
        let value = call?.toString() ?? "(no result)"
        let logs = bridge.drainLogs()
        return logs.isEmpty ? value : "\(value)\n--- log ---\n\(logs)"
        #else
        return "Skills require JavaScriptCore."
        #endif
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
