import Foundation

// WQActivity — the real work behind an answer: thinking, tool calls, and
// generation. Events come from WQToolRegistry, never invented by the UI.

public enum WQActivityKind: String, Codable, Sendable {
    case thinking, tool, generating
}

public enum WQActivityStatus: String, Codable, Sendable {
    case running, completed, failed
}

public struct WQActivity: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var kind: WQActivityKind
    public var title: String
    public var detail: String
    public var status: WQActivityStatus
    public var startedAt: Date
    public var endedAt: Date?
    public var duration: TimeInterval? {
        guard let endedAt else { return nil }
        return endedAt.timeIntervalSince(startedAt)
    }

    public init(id: UUID = UUID(), kind: WQActivityKind, title: String, detail: String = "",
                status: WQActivityStatus = .running, startedAt: Date = .now, endedAt: Date? = nil) {
        self.id = id; self.kind = kind; self.title = title; self.detail = detail
        self.status = status; self.startedAt = startedAt; self.endedAt = endedAt
    }
}

@MainActor
@Observable
public final class WQActivityCenter {
    public static let shared = WQActivityCenter()

    public private(set) var activities: [WQActivity] = []

    private init() {}

    public func reset() {
        activities = []
    }

    public func thinking(_ title: String = "Thinking") {
        activities.append(WQActivity(kind: .thinking, title: title))
    }

    public func reasoning(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let index = activities.lastIndex(where: { $0.kind == .thinking }) {
            activities[index].detail = String(text.suffix(4000))
        } else {
            activities.append(WQActivity(kind: .thinking, title: "Thinking", detail: String(text.suffix(4000))))
        }
    }

    public func generating() {
        guard activities.last?.kind != .generating else { return }
        activities.append(WQActivity(kind: .generating, title: "Generating response"))
    }

    public func toolStarted(id: UUID, name: String, args: [String: Any]) {
        let detail = args.isEmpty ? "" : args.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ")
        activities.append(WQActivity(id: id, kind: .tool, title: name, detail: String(detail.prefix(300))))
    }

    public func toolFinished(id: UUID, failed: Bool, result: String) {
        guard let index = activities.firstIndex(where: { $0.id == id }) else { return }
        activities[index].status = failed ? .failed : .completed
        activities[index].endedAt = .now
        if activities[index].detail.isEmpty {
            activities[index].detail = String(result.prefix(300))
        }
    }

    public func finishRunning() {
        for index in activities.indices where activities[index].status == .running {
            activities[index].status = .completed
            activities[index].endedAt = .now
        }
    }

    public func failRunning() {
        for index in activities.indices where activities[index].status == .running {
            activities[index].status = .failed
            activities[index].endedAt = .now
        }
    }

    public func snapshot() -> [WQActivity] { activities }
}
