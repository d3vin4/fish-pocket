import SwiftUI

// WQAIView — the on-phone AI console. Same visual language as Coucou's Chat:
// Mochi, a moving agent-coloured backdrop, glass cards and the Botan orange.

struct WQMessage: Identifiable, Equatable, Codable {
    enum Role: String, Codable { case you, ai, tool }
    let id = UUID()
    let role: Role
    var text: String
    var failed = false
    var interrupted: Bool?
    var attachments: [WQAttachment]?
    var activities: [WQActivity]?
}

@MainActor
@Observable
final class WQAIState {
    static let shared = WQAIState()

    var messages: [WQMessage] = []
    var sessions: [WQChatSession] = []
    var currentID = UUID()
    var text = ""
    var pendingAttachments: [WQAttachment] = []
    var answering = false
    var mood: WQMood = .idle
    var showSettings = false
    var contextUsed = 0
    var contextWindow: Int {
        let registry = WQProviderRegistry.shared
        guard let profile = registry.selected else { return 128_000 }
        return registry.contextWindow(for: profile, model: modelName)
    }
    var contextRemaining: Int { max(0, contextWindow - contextUsed) }
    var contextFraction: Double {
        guard contextWindow > 0 else { return 0 }
        return min(1, Double(contextUsed) / Double(contextWindow))
    }
    private var requestTask: Task<Void, Never>?
    private var requestID: UUID?
    private var lastStreamRender = Date.distantPast
    private var lastCheckpoint = Date.distantPast
    var modelName: String {
        get {
            if let model = WQProviderRegistry.shared.selected?.model, !model.isEmpty { return model }
            return UserDefaults.standard.string(forKey: "wq.ai.model") ?? ""
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "wq.ai.model")
            guard let profile = WQProviderRegistry.shared.selected else { return }
            WQProviderRegistry.shared.useModel(newValue, for: profile.id)
        }
    }
    var allowWrites: Bool = UserDefaults.standard.bool(forKey: "wq.ai.writes") {
        didSet { UserDefaults.standard.set(allowWrites, forKey: "wq.ai.writes"); WQToolRegistry.shared.allowMutations = allowWrites }
    }
    var language: String {
        get { UserDefaults.standard.string(forKey: "wq.ai.language") ?? WQLanguage.currentCode() }
        set { UserDefaults.standard.set(newValue, forKey: "wq.ai.language") }
    }
    var status: String {
        let escape = WQEscape.shared.status()
        let patched = escape["patched"] as? Bool ?? false
        return "iOS \(escape["ios"] as? String ?? "?") · group \(escape["group"] as? String ?? "none") · \(patched ? "escape patched" : "escape ready")"
    }

    init() {
        loadSessions()
        WQEscape.shared.prepare()
        WQToolRegistry.shared.allowMutations = allowWrites
        WQToolRegistry.shared.onMutation = { [weak self] summary in
            guard let self else { return false }
            return await self.confirm(summary)
        }
        WQToolRegistry.shared.onToolStarted = { id, name, args in
            WQActivityCenter.shared.toolStarted(id: id, name: name, args: args)
        }
        WQToolRegistry.shared.onToolFinished = { id, result, failed in
            WQActivityCenter.shared.toolFinished(id: id, failed: failed, result: result)
        }
    }

    var pendingConfirmation: String?
    private var confirmation: CheckedContinuation<Bool, Never>?

    func confirm(_ summary: String) async -> Bool {
        pendingConfirmation = summary
        defer { pendingConfirmation = nil }
        return await withCheckedContinuation { continuation in
            confirmation = continuation
        }
    }

    func answer(_ yes: Bool) {
        confirmation?.resume(returning: yes)
        confirmation = nil
    }

    func reset() {
        interrupt()
        saveCurrent()
        messages = []
        currentID = UUID()
        text = ""
        pendingAttachments = []
        mood = .idle
    }

    // MARK: - Saved chats

    func newChat() { reset() }

    func openSession(_ session: WQChatSession) {
        interrupt()
        saveCurrent()
        currentID = session.id
        messages = session.messages
        text = session.draft ?? ""
        pendingAttachments = []
        mood = .idle
        refreshContext()
        WQActivityCenter.shared.reset()
    }

    func deleteSession(_ id: UUID) {
        sessions.removeAll { $0.id == id }
        WQChatStore.deleteAttachments(for: id)
        if id == currentID {
            currentID = UUID()
            messages = []
            text = ""
            pendingAttachments = []
            WQActivityCenter.shared.reset()
        }
        persist()
    }

    func saveCurrent() {
        if messages.isEmpty && !sessions.contains(where: { $0.id == currentID }) { return }
        let title = messages.first(where: { $0.role == .you })?.text ?? "New chat"
        let created = sessions.first(where: { $0.id == currentID })?.created ?? .now
        let session = WQChatSession(id: currentID, title: String(title.prefix(48)), created: created,
                                    updatedAt: .now, messages: messages, draft: text.isEmpty ? nil : text)
        if let index = sessions.firstIndex(where: { $0.id == currentID }) { sessions[index] = session }
        else { sessions.insert(session, at: 0) }
        persist()
    }

    private func persist() {
        WQChatStore.save(sessions)
    }

    private func loadSessions() {
        let stored = WQChatStore.load()
        if !stored.isEmpty {
            sessions = stored
            return
        }
        // Migration from the old UserDefaults store.
        guard let data = UserDefaults.standard.data(forKey: "wq.sessions"),
              let saved = try? JSONDecoder().decode([WQChatSession].self, from: data) else { return }
        sessions = saved
        WQChatStore.save(saved)
        UserDefaults.standard.removeObject(forKey: "wq.sessions")
    }

    func addAttachments(_ attachments: [WQAttachment]) {
        pendingAttachments.append(contentsOf: attachments)
    }

    func removeAttachment(_ id: UUID) {
        pendingAttachments.removeAll { $0.id == id }
    }

    /// Revert in place: remove the selected message and everything after it,
    /// keep the conversation id, and make the next request use the new tip.
    func revert(to message: WQMessage) {
        guard let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        interrupt()
        messages.removeSubrange(index..<messages.count)
        saveCurrent()
    }

    func interrupt() {
        requestTask?.cancel()
        requestTask = nil
        requestID = nil
        WQChatTaskRunner.shared.end()
        WQBackgroundKeeper.shared.end()
        guard answering else { return }
        answering = false
        mood = .idle
        WQActivityCenter.shared.failRunning()
        if let index = messages.indices.last, messages[index].role == .ai {
            messages[index].interrupted = true
            messages[index].failed = true
            messages[index].activities = WQActivityCenter.shared.snapshot()
        }
        saveCurrent()
    }

    func refreshContext() {
        let text = messages.map { $0.text }.joined(separator: "\n")
        contextUsed = WQProviderRegistry.shared.estimateTokens(text)
    }

    /// Replace older turns with a model-written summary, keeping the last four
    /// messages verbatim. Runs only when the user asks or context is nearly full.
    func compact(force: Bool = false) async {
        guard (force || !answering), messages.count > 6 else { return }
        let keep = Array(messages.suffix(4))
        let older = messages.dropLast(4)
        let transcript = older.map { "\($0.role.rawValue): \($0.text)" }.joined(separator: "\n")
        let prompt = """
        Summarize this conversation for future context. Keep technical facts, file paths,
        identifiers, decisions and unresolved tasks. Do not add new information.

        \(transcript.prefix(24000))
        """
        do {
            let summary = try await WQProviderRegistry.shared.respond(
                [WQChatMessage(.user, prompt)], language: language, allowTools: false)
            messages = [WQMessage(role: .ai, text: "Compacted context:\n" + summary)] + keep
            refreshContext()
            saveCurrent()
        } catch {
            mood = .dizzy
        }
    }

    func edit(_ message: WQMessage) {
        text = message.text
        revert(to: message)
    }

    func regenerate(_ message: WQMessage) {
        guard let index = messages.firstIndex(where: { $0.id == message.id }),
              let userIndex = messages[..<index].lastIndex(where: { $0.role == .you }) else { return }
        let prompt = messages[userIndex].text
        messages.removeSubrange(userIndex..<messages.count)
        saveCurrent()
        send(prompt)
    }

    func send(_ question: String? = nil) {
        let prompt = (question ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
        let attachments = pendingAttachments
        guard (!prompt.isEmpty || !attachments.isEmpty), !answering else { return }
        text = ""
        pendingAttachments = []
        messages.append(WQMessage(role: .you, text: prompt.isEmpty ? "Attached \(attachments.count) file(s)" : prompt, attachments: attachments))
        messages.append(WQMessage(role: .ai, text: ""))
        let index = messages.count - 1
        let id = UUID()
        requestID = id
        answering = true
        mood = .thinking
        refreshContext()
        lastStreamRender = .distantPast
        WQActivityCenter.shared.reset()
        WQChatTaskRunner.shared.begin(model: modelName)
        WQBackgroundKeeper.shared.begin()
        requestTask = Task { [weak self] in
            await self?.runRequest(id: id, index: index)
        }
    }

    private func runRequest(id: UUID, index: Int) async {
        defer {
            if requestID == id {
                answering = false
                requestID = nil
                requestTask = nil
                WQBackgroundKeeper.shared.end()
                WQChatTaskRunner.shared.end()
            }
        }
        let history = messages.dropLast().suffix(12).map { message in
            WQChatMessage(message.role == .you ? .user : .assistant, message.text, attachments: message.attachments ?? [])
        }
        do {
            try Task.checkCancellation()
            let reply = try await WQProviderRegistry.shared.respondStreaming(history, language: language) { partial in
                guard self.requestID == id, self.messages.indices.contains(index) else { return }
                let now = Date()
                guard now.timeIntervalSince(self.lastStreamRender) >= 0.03 else { return }
                self.lastStreamRender = now
                self.messages[index].text = partial
                if now.timeIntervalSince(self.lastCheckpoint) > 3 {
                    self.lastCheckpoint = now
                    self.saveCurrent()
                }
            }
            try Task.checkCancellation()
            guard requestID == id, messages.indices.contains(index) else { return }
            WQActivityCenter.shared.finishRunning()
            messages[index].text = reply
            messages[index].activities = WQActivityCenter.shared.snapshot()
            mood = .finished
        } catch is CancellationError {
            guard requestID == id else { return }
            WQActivityCenter.shared.failRunning()
            if messages.indices.contains(index) {
                messages[index].interrupted = true
                messages[index].failed = true
                messages[index].activities = WQActivityCenter.shared.snapshot()
            }
            mood = .idle
        } catch {
            guard requestID == id, messages.indices.contains(index) else { return }
            WQActivityCenter.shared.failRunning()
            messages[index].text = error.localizedDescription
            messages[index].failed = true
            messages[index].activities = WQActivityCenter.shared.snapshot()
            mood = .dizzy
        }
        Haptics.firm()
        refreshContext()
        saveCurrent()
    }

}

struct WQChatSession: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var created: Date
    var updatedAt: Date?
    var messages: [WQMessage]
    var draft: String?

    init(id: UUID, title: String, created: Date, updatedAt: Date? = nil,
         messages: [WQMessage], draft: String? = nil) {
        self.id = id
        self.title = title
        self.created = created
        self.updatedAt = updatedAt
        self.messages = messages
        self.draft = draft
    }
}

struct WQConfirmView: View {
    let summary: String
    let answer: (Bool) -> Void
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "hand.raised.fill").font(.title).foregroundStyle(WQTheme.accent)
            Text("Let AI do this?").font(.headline)
            Text(summary).font(.footnote.monospaced()).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).textSelection(.enabled)
            HStack(spacing: 10) {
                Button { answer(false) } label: {
                    Text("Deny").font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                        .background(Color.primary.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                Button { answer(true) } label: {
                    Text("Allow").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                        .background(WQTheme.accent, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(22)
        .background(WQTheme.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
        .padding(.horizontal, 24)
        .background(Color.black.opacity(0.45).ignoresSafeArea())
    }
}
