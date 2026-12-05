import SwiftUI
import UIKit

// WQMarkdownView — renders AI answers without touching the original text.
// It understands fenced code, JSON, Markdown headings/lists/tables and the
// key=value status lines the tools emit (ready=true, grants=0, patched=false).
// Copying a message still copies the raw model text.

public struct WQMarkdownView: View {
    public let text: String
    private let blocks: [WQMarkdownBlock]

    public init(_ text: String) {
        self.text = text
        self.blocks = WQMarkdownCache.shared.blocks(for: text)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let body):
                    Text(WQMarkdownParser.inline(body))
                        .font(WQTheme.sans(16))
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .heading(let level, let title):
                    Text(WQMarkdownParser.inline(title))
                        .font(WQTheme.sans(level == 1 ? 20 : 17, weight: .semibold))
                        .padding(.top, 4)
                case .code(let language, let code):
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            if !language.isEmpty {
                                Text(language.uppercased())
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                UIPasteboard.general.string = code
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(code)
                                .font(WQTheme.mono(13))
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                    }
                case .json(let pretty):
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("JSON").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                UIPasteboard.general.string = pretty
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(pretty)
                                .font(WQTheme.mono(13))
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                    }
                case .keyValues(let pairs):
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                        ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(pair.0)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text(pair.1)
                                    .font(.callout.monospaced())
                                    .foregroundStyle(WQMarkdownParser.valueColor(pair.1))
                                    .lineLimit(2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                case .table(let headers, let rows):
                    ScrollView(.horizontal, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            if !headers.isEmpty {
                                HStack(spacing: 0) { ForEach(Array(headers.enumerated()), id: \.offset) { _, value in cell(value, header: true) } }
                                Divider()
                            }
                            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                                HStack(spacing: 0) { ForEach(Array(row.enumerated()), id: \.offset) { _, value in cell(value, header: false) } }
                                Divider()
                            }
                        }
                    }
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    private func cell(_ text: String, header: Bool) -> some View {
        Text(WQMarkdownParser.inline(text))
            .font(header ? .caption.weight(.semibold) : .caption)
            .foregroundStyle(header ? .secondary : .primary)
            .frame(minWidth: 90, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(header ? Color.primary.opacity(0.05) : .clear)
    }
}

final class WQMarkdownCache: @unchecked Sendable {
    static let shared = WQMarkdownCache()
    private let lock = NSLock()
    private var storage: [String: [WQMarkdownBlock]] = [:]
    private var order: [String] = []

    func blocks(for text: String) -> [WQMarkdownBlock] {
        lock.lock()
        if let hit = storage[text] { lock.unlock(); return hit }
        lock.unlock()
        let parsed = WQMarkdownParser.parse(text)
        lock.lock()
        storage[text] = parsed
        order.append(text)
        if order.count > 150 {
            for key in order.prefix(50) { storage.removeValue(forKey: key) }
            order.removeFirst(50)
        }
        lock.unlock()
        return parsed
    }
}

enum WQMarkdownBlock {
    case text(String)
    case heading(Int, String)
    case code(String, String)
    case json(String)
    case keyValues([(String, String)])
    case table([String], [[String]])
}

public enum WQMarkdownParser {
    public static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text,
                               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    public static func valueColor(_ value: String) -> Color {
        switch value.lowercased() {
        case "true", "ready", "ok", "connected", "yes", "on": return .green
        case "false", "error", "failed", "no", "off": return .red
        default: return .primary
        }
    }

    static func parse(_ text: String) -> [WQMarkdownBlock] {
        var blocks: [WQMarkdownBlock] = []
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var index = 0

        func flushText(_ collected: inout [String]) {
            guard !collected.isEmpty else { return }
            let raw = collected.joined(separator: "\n")
            if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(.text(raw))
            }
            collected.removeAll()
        }
        var textBuffer: [String] = []

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code block.
            if trimmed.hasPrefix("```") {
                flushText(&textBuffer)
                let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                index += 1
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[index])
                    index += 1
                }
                index += 1
                blocks.append(.code(language, code.joined(separator: "\n")))
                continue
            }

            // A JSON object or array on its own.
            if (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")),
               let data = line.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data),
               let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
               let prettyText = String(data: pretty, encoding: .utf8) {
                flushText(&textBuffer)
                blocks.append(.json(prettyText))
                index += 1
                continue
            }

            // Markdown table.
            if trimmed.hasPrefix("|") {
                flushText(&textBuffer)
                var rows: [[String]] = []
                while index < lines.count {
                    let row = lines[index].trimmingCharacters(in: .whitespaces)
                    guard row.hasPrefix("|") else { break }
                    let cells = row.split(separator: "|", omittingEmptySubsequences: false)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                    if cells.first?.isEmpty == true { _ = cells.first }
                    rows.append(Array(cells.dropFirst().dropLast()))
                    index += 1
                }
                if rows.count >= 2, rows[1].allSatisfy({ $0.contains("-") }) {
                    let header = rows[0]
                    let body = Array(rows.dropFirst(2))
                    blocks.append(.table(header, body))
                } else {
                    blocks.append(.table([], rows))
                }
                continue
            }

            // Technical key=value lines, comma or dot separated.
            if let pairs = parseKeyValues(trimmed), !pairs.isEmpty {
                flushText(&textBuffer)
                var all = pairs
                index += 1
                while index < lines.count, let next = parseKeyValues(lines[index].trimmingCharacters(in: .whitespaces)) {
                    all += next
                    index += 1
                }
                blocks.append(.keyValues(all))
                continue
            }

            // Heading.
            if trimmed.hasPrefix("#") {
                flushText(&textBuffer)
                let hashes = trimmed.prefix(while: { $0 == "#" }).count
                let title = String(trimmed.dropFirst(hashes)).trimmingCharacters(in: .whitespaces)
                blocks.append(.heading(min(hashes, 3), title))
                index += 1
                continue
            }

            textBuffer.append(line)
            index += 1
        }
        flushText(&textBuffer)
        return blocks
    }

    private static func parseKeyValues(_ line: String) -> [(String, String)]? {
        guard line.contains("=") else { return nil }
        let separators = CharacterSet(charactersIn: ", ·")
        let pieces = line.components(separatedBy: separators).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        var pairs: [(String, String)] = []
        for piece in pieces {
            let parts = piece.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts[0].isEmpty,
                  parts[0].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "-" }) else { return nil }
            pairs.append((parts[0], parts[1]))
        }
        return pairs.isEmpty ? nil : pairs
    }
}
