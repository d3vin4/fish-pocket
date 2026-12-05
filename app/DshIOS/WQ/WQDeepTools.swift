import Foundation
import SQLite3

// WQDeepTools — the higher-level file powers of WQ Files, in Swift:
// container lookup, recursive search, plist edit, SQLite read, cache clean
// and app backup. All file access goes through WQEscape's sandbox grants.

public enum WQDeepTools {
    public struct ContainerHit: Sendable {
        public let path: String
        public let identifier: String
        public let root: String
    }

    private static let cacheLock = NSLock()
    private static var lookupCache: [String: (Date, [ContainerHit])] = [:]

    public static func lookup(_ query: String, roots: [String]? = nil, limit: Int = 200) -> [ContainerHit] {
        let needle = query.lowercased()
        if needle.hasPrefix("/") {
            let path = query
            return [ContainerHit(path: path, identifier: WQEscape.shared.containerIdentifier(path) ?? "", root: (path as NSString).deletingLastPathComponent)]
        }
        let roots = roots ?? WQEscape.containerRoots
        let cacheKey = needle + "|" + roots.joined(separator: ",") + "|\(limit)"
        cacheLock.lock()
        if let entry = lookupCache[cacheKey], Date().timeIntervalSince(entry.0) < 60 {
            cacheLock.unlock()
            return entry.1
        }
        cacheLock.unlock()
        var hits: [ContainerHit] = []
        for root in roots {
            let paths = WQEscape.shared.findContainers(prefix: root, matching: query, limit: max(1, limit - hits.count))
            for path in paths {
                hits.append(ContainerHit(path: path, identifier: WQEscape.shared.containerIdentifier(path) ?? "", root: root))
            }
            if hits.count >= limit { break }
        }
        cacheLock.lock()
        lookupCache[cacheKey] = (Date(), hits)
        cacheLock.unlock()
        return hits
    }

    public static func search(root: String, query: String, limit: Int = 80, maxDirectories: Int = 1500) -> [String] {
        let needle = query.lowercased()
        var results: [String] = []
        var queue = [root]
        var visited = 0
        let fm = FileManager.default
        while !queue.isEmpty, results.count < limit, visited < maxDirectories {
            let dir = queue.removeFirst()
            visited += 1
            guard WQEscape.shared.grant(dir), let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items {
                let path = dir + "/" + item
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }
                if item.lowercased().contains(needle) { results.append(path) }
                if isDir.boolValue { queue.append(path) }
                if results.count >= limit { break }
            }
        }
        return results
    }

    public static func plistRead(path: String, key: String?) throws -> String {
        let data = try WQEscape.shared.read(path, maxBytes: 4 * 1024 * 1024)
        guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
            throw WQDeepError.notPlist
        }
        if let key, !key.isEmpty {
            guard let dict = object as? [String: Any] else { throw WQDeepError.notDictionary }
            let value = dict[key]
            return stringify(value)
        }
        if let dict = object as? [String: Any] {
            return dict.keys.sorted().map { "\($0) = \(stringify(dict[$0]))" }.joined(separator: "\n")
        }
        return stringify(object)
    }

    public static func plistWrite(path: String, key: String, value: String) throws -> String {
        let data = try WQEscape.shared.read(path, maxBytes: 4 * 1024 * 1024)
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard var dict = try PropertyListSerialization.propertyList(from: data, options: [], format: &format) as? [String: Any] else {
            throw WQDeepError.notDictionary
        }
        dict[key] = typedValue(value)
        let out = try PropertyListSerialization.data(fromPropertyList: dict, format: format, options: 0)
        _ = try WQEscape.shared.write(path, data: out)
        return "Set \(key) = \(value)"
    }

    public static func sqliteQuery(path: String, sql: String) throws -> String {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("wq-sql-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let local = temp.appendingPathComponent((path as NSString).lastPathComponent)
        guard WQEscape.shared.grant((path as NSString).deletingLastPathComponent) || WQEscape.shared.grant(path) else {
            throw WQDeepError.denied
        }
        try fm.copyItem(atPath: path, toPath: local.path)
        for suffix in ["-wal", "-shm"] {
            let source = path + suffix
            if fm.fileExists(atPath: source), WQEscape.shared.grant((source as NSString).deletingLastPathComponent) {
                try? fm.copyItem(atPath: source, toPath: local.path + suffix)
            }
        }
        var db: OpaquePointer?
        guard sqlite3_open_v2(local.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw WQDeepError.sqlite }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw WQDeepError.sqlite }
        defer { sqlite3_finalize(statement) }
        let columns = Int(sqlite3_column_count(statement))
        var lines: [String] = []
        var header: [String] = []
        for i in 0..<columns { header.append(String(cString: sqlite3_column_name(statement, Int32(i)))) }
        lines.append(header.joined(separator: "\t"))
        while sqlite3_step(statement) == SQLITE_ROW {
            var row: [String] = []
            for i in 0..<columns {
                if let text = sqlite3_column_text(statement, Int32(i)) {
                    row.append(String(cString: text))
                } else {
                    row.append("NULL")
                }
            }
            lines.append(row.joined(separator: "\t"))
        }
        return lines.joined(separator: "\n")
    }

    public static func cacheClean(bundleID: String) throws -> String {
        let hits = lookup(bundleID)
        guard !hits.isEmpty else { return "No container for \(bundleID)" }
        var removed = 0
        for hit in hits {
            for sub in ["Library/Caches", "tmp"] {
                let dir = hit.path + "/" + sub
                guard WQEscape.shared.grant(dir) else { continue }
                let fm = FileManager.default
                for item in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                    if (try? fm.removeItem(atPath: dir + "/" + item)) != nil { removed += 1 }
                }
            }
        }
        return "Removed \(removed) item(s) from \(hits.count) container(s)"
    }

    public static func backupApp(bundleID: String) throws -> String {
        let hits = lookup(bundleID)
        guard let hit = hits.first else { return "No container for \(bundleID)" }
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { throw WQDeepError.denied }
        let exports = docs.appendingPathComponent("Exports", isDirectory: true)
        try fm.createDirectory(at: exports, withIntermediateDirectories: true)
        var outputs: [String] = []
        for part in ["Documents", "Library"] {
            let dir = hit.path + "/" + part
            guard WQEscape.shared.grant(dir), fm.fileExists(atPath: dir) else { continue }
            let name = "\(bundleID)-\(part).zip"
            let destination = exports.appendingPathComponent(name)
            var coordinatorError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: URL(fileURLWithPath: dir), options: .forUploading, error: &coordinatorError) { url in
                do {
                    if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
                    try fm.copyItem(at: url, to: destination)
                } catch { copyError = error }
            }
            if let coordinatorError { throw coordinatorError }
            if let copyError { throw copyError }
            outputs.append(destination.path)
        }
        return outputs.isEmpty ? "Nothing to back up" : outputs.joined(separator: "\n")
    }

    private static func stringify(_ value: Any?) -> String {
        switch value {
        case let string as String: return string
        case let number as NSNumber: return number.stringValue
        case let date as Date: return ISO8601DateFormatter().string(from: date)
        case let data as Data: return data.map { String(format: "%02x", $0) }.joined()
        case let array as [Any]: return array.map { stringify($0) }.joined(separator: ", ")
        case let dict as [String: Any]:
            return dict.keys.sorted().map { "\($0)=\(stringify(dict[$0]))" }.joined(separator: ", ")
        case nil: return "nil"
        default: return String(describing: value!)
        }
    }

    private static func typedValue(_ text: String) -> Any {
        if text == "true" { return true }
        if text == "false" { return false }
        if let int = Int(text) { return int }
        if let double = Double(text) { return double }
        return text
    }
}

public enum WQDeepError: Error, LocalizedError {
    case notPlist, notDictionary, sqlite, denied
    public var errorDescription: String? {
        switch self {
        case .notPlist: return "File is not a property list."
        case .notDictionary: return "Property list root is not a dictionary."
        case .sqlite: return "SQLite query failed."
        case .denied: return "Access denied."
        }
    }
}
