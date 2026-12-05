import Foundation

// WQAttachment — a photo or document attached to a chat message.
// Files are read into memory on pick and sent through the provider's real
// multimodal payload; nothing is faked as a link.

public struct WQAttachment: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var mime: String
    public var data: Data

    public init(id: UUID = UUID(), name: String, mime: String, data: Data) {
        self.id = id; self.name = name; self.mime = mime; self.data = data
    }

    public var isImage: Bool { mime.lowercased().hasPrefix("image/") }
    public var isText: Bool {
        mime.lowercased().hasPrefix("text/") || ["json", "xml", "yaml", "yml", "md", "js", "ts", "swift", "py", "c", "cpp", "h", "rs", "toml", "ini", "csv"].contains((name as NSString).pathExtension.lowercased())
    }
    public var text: String? {
        isText ? String(data: data, encoding: .utf8) : nil
    }
    public var byteCount: Int { data.count }
}
