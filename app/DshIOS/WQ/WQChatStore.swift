import Foundation

// WQChatStore — session metadata in Application Support, attachments as files.
// No message or attachment binary is written to UserDefaults.

struct WQChatStore {
    private static let fm = FileManager.default

    private static var root: URL {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("WQCoucou", isDirectory: true)
    }
    private static var sessionsURL: URL { root.appendingPathComponent("sessions.json") }
    private static var attachmentsRoot: URL { root.appendingPathComponent("Attachments", isDirectory: true) }

    private struct DiskSession: Codable {
        var id: UUID
        var title: String
        var created: Date
        var updatedAt: Date?
        var draft: String?
        var messages: [DiskMessage]
    }

    private struct DiskMessage: Codable {
        var id: UUID
        var role: WQMessage.Role
        var text: String
        var failed: Bool
        var interrupted: Bool?
        var activities: [WQActivity]?
        var attachments: [DiskAttachment]?
    }

    private struct DiskAttachment: Codable {
        var id: UUID
        var name: String
        var mime: String
        var file: String
    }

    static func load() -> [WQChatSession] {
        guard let data = try? Data(contentsOf: sessionsURL),
              let disk = try? JSONDecoder().decode([DiskSession].self, from: data) else { return [] }
        return disk.map { session in
            let messages = session.messages.map { message -> WQMessage in
                let attachments: [WQAttachment]? = message.attachments?.compactMap { meta in
                    let url = attachmentsRoot
                        .appendingPathComponent(session.id.uuidString, isDirectory: true)
                        .appendingPathComponent(meta.file)
                    guard let data = try? Data(contentsOf: url) else { return nil }
                    return WQAttachment(id: meta.id, name: meta.name, mime: meta.mime, data: data)
                }
                var result = WQMessage(role: message.role, text: message.text, attachments: attachments)
                result.failed = message.failed
                result.interrupted = message.interrupted
                result.activities = message.activities
                return result
            }
            return WQChatSession(id: session.id, title: session.title, created: session.created,
                                 updatedAt: session.updatedAt, messages: messages, draft: session.draft)
        }
    }

    static func save(_ sessions: [WQChatSession]) {
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            try fm.createDirectory(at: attachmentsRoot, withIntermediateDirectories: true)
            let disk: [DiskSession] = sessions.map { session in
                let directory = attachmentsRoot.appendingPathComponent(session.id.uuidString, isDirectory: true)
                try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
                let messages: [DiskMessage] = session.messages.map { message in
                    let attachments: [DiskAttachment]? = message.attachments?.map { attachment in
                        let fileName = attachment.id.uuidString
                        let url = directory.appendingPathComponent(fileName)
                        if !fm.fileExists(atPath: url.path) {
                            try? attachment.data.write(to: url, options: .atomic)
                        }
                        return DiskAttachment(id: attachment.id, name: attachment.name,
                                              mime: attachment.mime, file: fileName)
                    }
                    return DiskMessage(id: message.id, role: message.role, text: message.text,
                                       failed: message.failed, interrupted: message.interrupted,
                                       activities: message.activities, attachments: attachments)
                }
                return DiskSession(id: session.id, title: session.title, created: session.created,
                                   updatedAt: session.updatedAt, draft: session.draft, messages: messages)
            }
            let data = try JSONEncoder().encode(disk)
            try data.write(to: sessionsURL, options: .atomic)
        } catch {
            NSLog("WQChatStore save failed: %@", error.localizedDescription)
        }
    }

    static func deleteAttachments(for sessionID: UUID) {
        let directory = attachmentsRoot.appendingPathComponent(sessionID.uuidString, isDirectory: true)
        try? fm.removeItem(at: directory)
    }
}
