import Foundation
import Security

// WQAIProvider — profile-based provider management.
// Each profile has its own identity, endpoint, model and key, so several
// Custom Endpoints never overwrite each other. Selection and profiles are
// observable on the main actor: every view sees the same state immediately.

public enum WQProviderKind: String, CaseIterable, Codable, Identifiable {
    case openai, openrouter, anthropic, custom
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .openai: return "OpenAI"
        case .openrouter: return "OpenRouter"
        case .anthropic: return "Anthropic"
        case .custom: return "Custom Endpoint"
        }
    }

    public var defaultEndpoint: String {
        switch self {
        case .openai: return "https://api.openai.com/v1"
        case .openrouter: return "https://openrouter.ai/api/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .custom: return ""
        }
    }
}

public struct WQProviderProfile: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var kind: WQProviderKind
    public var name: String
    public var endpoint: String
    public var model: String
    public var enabled: Bool
    /// Models saved for this provider. The active one is `model`.
    public var models: [String]?
    /// Optional context window override; 0/nil means auto-detected.
    public var contextWindow: Int?
    /// Selected reasoning effort ("auto" when nil) and the values the model
    /// accepted when auto-checked.
    public var effort: String?
    public var efforts: [String]?

    public init(id: UUID = UUID(), kind: WQProviderKind, name: String = "",
                endpoint: String = "", model: String = "", enabled: Bool = false) {
        self.id = id
        self.kind = kind
        self.name = name.isEmpty ? kind.label : name
        self.endpoint = endpoint.isEmpty ? kind.defaultEndpoint : endpoint
        self.model = model
        self.models = model.isEmpty ? nil : [model]
        self.enabled = enabled
        self.effort = nil
        self.efforts = nil
    }

    public var displayName: String { name.isEmpty ? kind.label : name }
}

public struct WQToolCall: Sendable, Equatable, Codable {
    public let id: String
    public let name: String
    public let arguments: String

    public init(id: String, name: String, arguments: String) {
        self.id = id; self.name = name; self.arguments = arguments
    }

    public var argumentsObject: [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? [String: Any]) ?? ["_raw": arguments]
    }
}

public struct WQChatMessage: Sendable, Equatable {
    public enum Role: String, Sendable { case system, user, assistant, tool }
    public let role: Role
    public let content: String
    public var attachments: [WQAttachment]
    public var toolCalls: [WQToolCall]
    public var toolCallID: String?
    public var toolName: String?
    public var toolError: Bool

    public init(_ role: Role, _ content: String, attachments: [WQAttachment] = [],
                toolCalls: [WQToolCall] = [], toolCallID: String? = nil,
                toolName: String? = nil, toolError: Bool = false) {
        self.role = role
        self.content = content
        self.attachments = attachments
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
        self.toolName = toolName
        self.toolError = toolError
    }
}

public enum WQProviderError: Error, LocalizedError {
    case unavailable(String)
    case noKey
    case http(Int, String)
    case empty
    case noProfile

    public var errorDescription: String? {
        switch self {
        case .unavailable(let s): return s
        case .noKey: return "No API key saved for this provider."
        case .http(let code, let body): return "Provider returned HTTP \(code): \(String(body.prefix(300)))"
        case .empty: return "The provider returned no text."
        case .noProfile: return "No provider selected. Add one in Providers."
        }
    }
}

// MARK: - Keychain

enum WQKeychain {
    @discardableResult
    static func set(_ value: String, for key: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "wq.coucou.provider",
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess {
            NSLog("WQ Keychain write failed for %@: OSStatus %d", key, Int(status))
            return false
        }
        return true
    }

    static func get(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "wq.coucou.provider",
            kSecAttrAccount as String: key,
            kSecReturnData as String: kCFBooleanTrue as Any,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "wq.coucou.provider",
            kSecAttrAccount as String: key,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            NSLog("WQ Keychain delete failed for %@: OSStatus %d", key, Int(status))
        }
    }
}

// MARK: - Registry

@MainActor
@Observable
public final class WQProviderRegistry {
    public static let shared = WQProviderRegistry()

    private let defaults = UserDefaults.standard
    private let profilesKey = "wq.provider.profiles"
    private let selectedKey = "wq.provider.selected"
    private let effortKey = "wq.model.efforts"
    private let supportedKey = "wq.model.supported"

    public private(set) var profiles: [WQProviderProfile] = []
    private var effortByModel: [String: String] = [:]
    private var supportedByModel: [String: [String]] = [:]
    private var effortProbed: Set<String> = []
    public var selectedID: UUID? {
        didSet {
            defaults.set(selectedID?.uuidString, forKey: selectedKey)
            syncSelectionFlags()
        }
    }

    public var selected: WQProviderProfile? {
        profiles.first(where: { $0.id == selectedID }) ?? profiles.first
    }

    private init() {
        load()
    }

    private func load() {
        if let data = defaults.data(forKey: profilesKey),
           let saved = try? JSONDecoder().decode([WQProviderProfile].self, from: data) {
            profiles = saved
        }
        if profiles.isEmpty {
            profiles = [
                WQProviderProfile(kind: .openai, model: "gpt-4o-mini", enabled: true),
                WQProviderProfile(kind: .openrouter, model: "openai/gpt-4o-mini"),
                WQProviderProfile(kind: .anthropic, model: "claude-sonnet-4-5"),
            ]
        }
        if let id = defaults.string(forKey: selectedKey), let uuid = UUID(uuidString: id) {
            selectedID = uuid
        } else {
            selectedID = profiles.first?.id
        }
        if let data = defaults.data(forKey: effortKey),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            effortByModel = saved
        }
        if let data = defaults.data(forKey: supportedKey),
           let saved = try? JSONDecoder().decode([String: [String]].self, from: data) {
            supportedByModel = saved
        }
        syncSelectionFlags()
    }

    private func modelKey(_ profileID: UUID, _ model: String) -> String {
        "\(profileID.uuidString)|\(model)"
    }

    public func effort(for profile: WQProviderProfile, model: String) -> String {
        effortByModel[modelKey(profile.id, model)] ?? "auto"
    }

    public func setEffort(_ effort: String, for profile: WQProviderProfile, model: String) {
        effortByModel[modelKey(profile.id, model)] = effort
        if let data = try? JSONEncoder().encode(effortByModel) { defaults.set(data, forKey: effortKey) }
    }

    public func supportedEfforts(for profile: WQProviderProfile, model: String) -> [String] {
        supportedByModel[modelKey(profile.id, model)] ?? []
    }

    /// Auto-detect once per model. The UI shows no effort control until a
    /// probe has found at least one accepted level.
    public func ensureEffortProbed(for profile: WQProviderProfile, model: String) {
        let key = modelKey(profile.id, model)
        guard supportedByModel[key] == nil, !effortProbed.contains(key) else { return }
        effortProbed.insert(key)
        Task { await probeEffort(for: profile, model: model) }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(profiles) { defaults.set(data, forKey: profilesKey) }
    }

    private func syncSelectionFlags() {
        profiles = profiles.map { var p = $0; p.enabled = (p.id == selectedID); return p }
        save()
    }

    public func select(_ id: UUID) { selectedID = id }

    @discardableResult
    public func add(_ profile: WQProviderProfile) -> WQProviderProfile {
        profiles.append(profile)
        if selectedID == nil { selectedID = profile.id }
        save()
        return profile
    }

    public func update(_ profile: WQProviderProfile) {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        profiles[index] = profile
        save()
    }

    public func delete(_ id: UUID) {
        profiles.removeAll { $0.id == id }
        WQKeychain.delete(id.uuidString)
        if selectedID == id { selectedID = profiles.first?.id }
        save()
    }

    public func savedModels(for profile: WQProviderProfile) -> [String] {
        let current = profiles.first(where: { $0.id == profile.id }) ?? profile
        var list = current.models ?? []
        if !current.model.isEmpty && !list.contains(current.model) { list.insert(current.model, at: 0) }
        return list
    }

    public func addModel(_ model: String, to profileID: UUID) {
        let trimmed = model.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        var list = profiles[index].models ?? []
        if !list.contains(trimmed) { list.append(trimmed) }
        profiles[index].models = list
        if profiles[index].model.isEmpty { profiles[index].model = trimmed }
        save()
    }

    public func removeModel(_ model: String, from profileID: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        profiles[index].models?.removeAll { $0 == model }
        if profiles[index].model == model {
            profiles[index].model = profiles[index].models?.first ?? ""
        }
        save()
    }

    public func useModel(_ model: String, for profileID: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        var list = profiles[index].models ?? []
        if !list.contains(model) { list.append(model) }
        profiles[index].models = list
        profiles[index].model = model
        selectedID = profileID
        save()
    }

    public func contextWindow(for profile: WQProviderProfile, model: String) -> Int {
        if let override = profile.contextWindow, override > 0 { return override }
        let id = model.lowercased()
        if id.contains("claude") { return 200_000 }
        if id.contains("gpt-4.1") || id.contains("gpt-5") { return 1_000_000 }
        if id.contains("gpt-4o") || id.contains("gpt-4") || id.contains("o1") || id.contains("o3") { return 128_000 }
        if id.contains("gemini") { return 1_000_000 }
        if id.contains("deepseek") { return 128_000 }
        if id.contains("qwen") { return 131_072 }
        return 128_000
    }

    /// Approximate token count for a piece of text. Real usage is used when the
    /// provider returns it; this keeps the context meter honest offline.
    public func estimateTokens(_ text: String) -> Int {
        max(1, text.count / 4)
    }

    public func setKey(_ key: String, for id: UUID) { WQKeychain.set(key, for: id.uuidString) }
    public func hasKey(_ id: UUID) -> Bool { WQKeychain.get(id.uuidString) != nil }
    public func clearKey(_ id: UUID) { WQKeychain.delete(id.uuidString) }

    public func availability() -> String {
        guard let profile = selected else { return "No provider" }
        return hasKey(profile.id) ? "\(profile.displayName) · key saved" : "\(profile.displayName) · no key"
    }

    // MARK: - Model discovery

    public func availableModels(for profile: WQProviderProfile) async throws -> [String] {
        let key = WQKeychain.get(profile.id.uuidString) ?? ""
        guard let url = URL(string: profile.endpoint + "/models") else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 30)
        if !key.isEmpty {
            if profile.kind == .anthropic {
                request.setValue(key, forHTTPHeaderField: "x-api-key")
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            } else {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let models = (json["data"] as? [[String: Any]]) ?? []
        return models.compactMap { $0["id"] as? String }.sorted()
    }

    /// Ask the provider which reasoning_effort values the selected model
    /// actually accepts. One tiny chat request per candidate; the result is
    /// stored on the profile so the UI can offer only working values.
    @discardableResult
    public func probeEffort(for profile: WQProviderProfile, model: String? = nil) async -> [String] {
        guard profile.kind != .anthropic else { return [] }
        let targetModel = model ?? profile.model
        guard !targetModel.isEmpty else { return [] }
        let key = WQKeychain.get(profile.id.uuidString) ?? ""
        var supported: [String] = []
        for candidate in ["low", "medium", "high"] {
            guard let url = URL(string: profile.endpoint + "/chat/completions") else { break }
            var request = URLRequest(url: url, timeoutInterval: 45)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            let body: [String: Any] = [
                "model": targetModel,
                "messages": [["role": "user", "content": "hi"]],
                "max_tokens": 1,
                "stream": false,
                "reasoning_effort": candidate,
            ]
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
            if let (_, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                supported.append(candidate)
            }
        }
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            let key = modelKey(profile.id, targetModel)
            supportedByModel[key] = supported
            if let data = try? JSONEncoder().encode(supportedByModel) { defaults.set(data, forKey: supportedKey) }
            if !supported.isEmpty && !supported.contains(effort(for: profile, model: targetModel)) {
                setEffort(supported.first ?? "auto", for: profile, model: targetModel)
            }
            profiles[index].efforts = supported
            save()
        }
        return supported
    }

    // MARK: - Response with real tool calling

    public func respond(_ messages: [WQChatMessage], language: String, allowTools: Bool = true) async throws -> String {
        guard let profile = selected else { throw WQProviderError.noProfile }
        var conversation = messages
        while true {
            try Task.checkCancellation()
            let result = try await remoteRound(conversation, profile: profile, language: language, allowTools: allowTools)
            try Task.checkCancellation()
            if let text = result.finalText {
                WQActivityCenter.shared.generating()
                return text
            }
            guard let assistant = result.assistantMessage, !result.toolResults.isEmpty else {
                return result.finalText ?? ""
            }
            conversation.append(assistant)
            conversation += result.toolResults
        }
    }

    private struct RoundResult {
        var finalText: String?
        var assistantMessage: WQChatMessage?
        var toolResults: [WQChatMessage] = []
    }

    private func openAIContent(_ message: WQChatMessage) -> Any {
        guard !message.attachments.isEmpty else { return message.content }
        var parts: [[String: Any]] = [["type": "text", "text": message.content]]
        for attachment in message.attachments {
            if attachment.isImage {
                let url = "data:\(attachment.mime);base64,\(attachment.data.base64EncodedString())"
                parts.append(["type": "image_url", "image_url": ["url": url]])
            } else if let text = attachment.text {
                parts.append(["type": "text", "text": "File \(attachment.name):\n\(text)"])
            } else {
                parts.append(["type": "text", "text": "File \(attachment.name) (\(attachment.mime), \(attachment.byteCount) bytes)"])
            }
        }
        return parts
    }

    private func anthropicContent(_ message: WQChatMessage) -> Any {
        guard !message.attachments.isEmpty else { return message.content }
        var blocks: [[String: Any]] = [["type": "text", "text": message.content]]
        for attachment in message.attachments {
            if attachment.isImage {
                blocks.append(["type": "image", "source": [
                    "type": "base64",
                    "media_type": attachment.mime,
                    "data": attachment.data.base64EncodedString(),
                ]])
            } else if let text = attachment.text {
                blocks.append(["type": "text", "text": "File \(attachment.name):\n\(text)"])
            } else {
                blocks.append(["type": "text", "text": "File \(attachment.name) (\(attachment.mime), \(attachment.byteCount) bytes)"])
            }
        }
        return blocks
    }

    /// Streams text from OpenAI-compatible endpoints over SSE. Anthropic
    /// providers fall back to the non-streaming round and deliver the whole
    /// answer at once. Tool calls are assembled from streamed deltas and
    /// executed through WQToolRegistry, so every tool event stays real.
    public func respondStreaming(_ messages: [WQChatMessage], language: String,
                                 onDelta: @MainActor @escaping (String) -> Void) async throws -> String {
        guard let profile = selected else { throw WQProviderError.noProfile }
        if profile.kind == .anthropic {
            let text = try await respond(messages, language: language)
            onDelta(text)
            return text
        }
        var conversation = messages
        while true {
            try Task.checkCancellation()
            let result = try await streamRound(conversation, profile: profile, language: language, onDelta: onDelta)
            try Task.checkCancellation()
            if let text = result.finalText { return text }
            guard let assistant = result.assistantMessage, !result.toolResults.isEmpty else { return "" }
            conversation.append(assistant)
            conversation += result.toolResults
        }
    }

    private struct StreamedCall {
        var id = ""
        var name = ""
        var arguments = ""
    }

    private func streamRound(_ messages: [WQChatMessage], profile: WQProviderProfile,
                             language: String, onDelta: @MainActor @escaping (String) -> Void) async throws -> RoundResult {
        let key = WQKeychain.get(profile.id.uuidString) ?? ""
        guard !key.isEmpty else { throw WQProviderError.noKey }
        guard let url = URL(string: profile.endpoint + "/chat/completions") else {
            throw WQProviderError.unavailable("Bad endpoint")
        }
        var request = URLRequest(url: url, timeoutInterval: 180)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let tools = WQToolRegistry.shared.list()
        let system = WQLanguage.instructions(for: language)
        let array = openAIMessages(messages, system: system)
        var body: [String: Any] = [
            "model": profile.model.isEmpty ? "gpt-4o-mini" : profile.model,
            "messages": array,
            "temperature": 0.4,
            "stream": true,
            "tools": tools.map { tool in
                [
                    "type": "function",
                    "function": [
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": tool.schema,
                    ],
                ] as [String: Any]
            },
        ]
        let effort = WQProviderRegistry.shared.effort(for: profile, model: profile.model)
        if effort != "auto", !effort.isEmpty { body["reasoning_effort"] = effort }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            var errorData = Data()
            for try await byte in bytes { errorData.append(byte) }
            throw WQProviderError.http(code, String(data: errorData, encoding: .utf8) ?? "")
        }

        var fullText = ""
        var reasoningText = ""
        var streamedCalls: [Int: StreamedCall] = [:]
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload.isEmpty || payload == "[DONE]" { continue }
            guard let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any] else { continue }
            if let text = delta["content"] as? String {
                WQActivityCenter.shared.generating()
                fullText += text
                onDelta(fullText)
            }
            if let reasoning = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String) {
                reasoningText += reasoning
                WQActivityCenter.shared.reasoning(reasoningText)
            }
            if let calls = delta["tool_calls"] as? [[String: Any]] {
                for call in calls {
                    let index = call["index"] as? Int ?? 0
                    var current = streamedCalls[index] ?? StreamedCall()
                    if let id = call["id"] as? String { current.id = id }
                    if let function = call["function"] as? [String: Any] {
                        if let name = function["name"] as? String { current.name = name }
                        if let args = function["arguments"] as? String { current.arguments += args }
                    }
                    streamedCalls[index] = current
                }
            }
        }
        try Task.checkCancellation()

        guard !streamedCalls.isEmpty else { return RoundResult(finalText: fullText) }
        var result = RoundResult()
        var toolCalls: [WQToolCall] = []
        for index in streamedCalls.keys.sorted() {
            let call = streamedCalls[index]!
            guard !call.name.isEmpty else { continue }
            let id = call.id.isEmpty ? UUID().uuidString : call.id
            let toolCall = WQToolCall(id: id, name: call.name, arguments: call.arguments)
            toolCalls.append(toolCall)
            do {
                let output = try await WQToolRegistry.shared.call(call.name, args: toolCall.argumentsObject)
                result.toolResults.append(WQChatMessage(.tool, output, toolCallID: id, toolName: call.name))
            } catch {
                result.toolResults.append(WQChatMessage(.tool, error.localizedDescription,
                                                        toolCallID: id, toolName: call.name, toolError: true))
            }
        }
        result.assistantMessage = WQChatMessage(.assistant, fullText, toolCalls: toolCalls)
        return result
    }

    private func openAIMessages(_ messages: [WQChatMessage], system: String) -> [[String: Any]] {
        var array: [[String: Any]] = [["role": "system", "content": system]]
        for message in messages {
            if !message.toolCalls.isEmpty {
                var dict: [String: Any] = [
                    "role": "assistant",
                    "content": message.content,
                    "tool_calls": message.toolCalls.map { call in
                        [
                            "id": call.id,
                            "type": "function",
                            "function": ["name": call.name, "arguments": call.arguments],
                        ] as [String: Any]
                    },
                ]
                if message.content.isEmpty { dict["content"] = NSNull() }
                array.append(dict)
            } else if let callID = message.toolCallID {
                array.append([
                    "role": "tool",
                    "tool_call_id": callID,
                    "content": message.content,
                ])
            } else {
                array.append(["role": message.role.rawValue, "content": openAIContent(message)])
            }
        }
        return array
    }

    private func anthropicMessages(_ messages: [WQChatMessage]) -> [[String: Any]] {
        var chat: [[String: Any]] = []
        for message in messages {
            if !message.toolCalls.isEmpty {
                var blocks: [[String: Any]] = []
                if !message.content.isEmpty { blocks.append(["type": "text", "text": message.content]) }
                for call in message.toolCalls {
                    blocks.append([
                        "type": "tool_use",
                        "id": call.id,
                        "name": call.name,
                        "input": call.argumentsObject,
                    ])
                }
                chat.append(["role": "assistant", "content": blocks])
            } else if let callID = message.toolCallID {
                chat.append([
                    "role": "user",
                    "content": [[
                        "type": "tool_result",
                        "tool_use_id": callID,
                        "content": message.content,
                        "is_error": message.toolError,
                    ]],
                ])
            } else {
                chat.append([
                    "role": message.role == .assistant ? "assistant" : "user",
                    "content": anthropicContent(message),
                ])
            }
        }
        return chat
    }

    private func remoteRound(_ messages: [WQChatMessage], profile: WQProviderProfile, language: String, allowTools: Bool = true) async throws -> RoundResult {
        let key = WQKeychain.get(profile.id.uuidString) ?? ""
        let isAnthropic = profile.kind == .anthropic
        guard let url = URL(string: profile.endpoint + (isAnthropic ? "/messages" : "/chat/completions")) else {
            throw WQProviderError.unavailable("Bad endpoint")
        }
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if isAnthropic {
            guard !key.isEmpty else { throw WQProviderError.noKey }
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            guard !key.isEmpty else { throw WQProviderError.noKey }
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        let tools = allowTools ? WQToolRegistry.shared.list() : []
        let system = WQLanguage.instructions(for: language)
        var body: [String: Any]
        if isAnthropic {
            let chat = anthropicMessages(messages)
            body = [
                "model": profile.model.isEmpty ? "claude-sonnet-4-5" : profile.model,
                "system": system,
                "messages": chat,
                "max_tokens": 2048,
                "tools": tools.map { tool in
                    [
                        "name": tool.name,
                        "description": tool.description,
                        "input_schema": tool.schema,
                    ] as [String: Any]
                },
            ]
        } else {
            let array = openAIMessages(messages, system: system)
            body = [
                "model": profile.model.isEmpty ? "gpt-4o-mini" : profile.model,
                "messages": array,
                "temperature": 0.4,
                "tools": tools.map { tool in
                    [
                        "type": "function",
                        "function": [
                            "name": tool.name,
                            "description": tool.description,
                            "parameters": tool.schema,
                        ],
                    ] as [String: Any]
                },
            ]
        }
        if !isAnthropic {
            let model = profile.model
            let effort = WQProviderRegistry.shared.effort(for: profile, model: model)
            if effort != "auto", !effort.isEmpty {
                body["reasoning_effort"] = effort
            }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let raw = String(data: data, encoding: .utf8) ?? ""
        guard code == 200 else { throw WQProviderError.http(code, raw) }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]

        if isAnthropic {
            let content = json["content"] as? [[String: Any]] ?? []
            var result = RoundResult()
            var textParts: [String] = []
            var toolCalls: [WQToolCall] = []
            for block in content {
                if let text = block["text"] as? String { textParts.append(text) }
                if block["type"] as? String == "thinking", let thinking = block["thinking"] as? String {
                    WQActivityCenter.shared.reasoning(thinking)
                }
                if block["type"] as? String == "tool_use",
                   let name = block["name"] as? String,
                   let id = block["id"] as? String {
                    let args = block["input"] as? [String: Any] ?? [:]
                    let argsText = (try? String(data: JSONSerialization.data(withJSONObject: args), encoding: .utf8)) ?? "{}"
                    let toolCall = WQToolCall(id: id, name: name, arguments: argsText)
                    toolCalls.append(toolCall)
                    do {
                        let output = try await WQToolRegistry.shared.call(name, args: args)
                        result.toolResults.append(WQChatMessage(.tool, output, toolCallID: id, toolName: name))
                    } catch {
                        result.toolResults.append(WQChatMessage(.tool, error.localizedDescription,
                                                                toolCallID: id, toolName: name, toolError: true))
                    }
                }
            }
            if result.toolResults.isEmpty {
                let text = textParts.joined(separator: "\n")
                return RoundResult(finalText: text, assistantMessage: WQChatMessage(.assistant, text))
            }
            result.assistantMessage = WQChatMessage(.assistant, textParts.joined(separator: "\n"), toolCalls: toolCalls)
            return result
        }

        let choices = json["choices"] as? [[String: Any]] ?? []
        let message = choices.first?["message"] as? [String: Any] ?? [:]
        if let reasoning = (message["reasoning_content"] as? String) ?? (message["reasoning"] as? String) {
            WQActivityCenter.shared.reasoning(reasoning)
        }
        let text = message["content"] as? String ?? ""
        let calls = message["tool_calls"] as? [[String: Any]] ?? []
        if calls.isEmpty {
            return RoundResult(finalText: text, assistantMessage: WQChatMessage(.assistant, text))
        }
        var result = RoundResult()
        var toolCalls: [WQToolCall] = []
        for call in calls {
            guard let function = call["function"] as? [String: Any],
                  let name = function["name"] as? String else { continue }
            let id = call["id"] as? String ?? UUID().uuidString
            let argsText = function["arguments"] as? String ?? "{}"
            let toolCall = WQToolCall(id: id, name: name, arguments: argsText)
            toolCalls.append(toolCall)
            do {
                let output = try await WQToolRegistry.shared.call(name, args: toolCall.argumentsObject)
                result.toolResults.append(WQChatMessage(.tool, output, toolCallID: id, toolName: name))
            } catch {
                result.toolResults.append(WQChatMessage(.tool, error.localizedDescription,
                                                        toolCallID: id, toolName: name, toolError: true))
            }
        }
        result.assistantMessage = WQChatMessage(.assistant, text, toolCalls: toolCalls)
        return result
    }
}

// MARK: - Languages

public enum WQLanguage {
    public static let codes: [String] = [
        "en", "vi", "fr", "de", "es", "pt-BR", "ja", "ko", "zh-Hans", "ru", "ar", "th", "id", "tr", "hi", "bn",
    ]

    public static func display(_ code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }

    public static func currentCode() -> String {
        Locale.current.language.languageCode?.identifier ?? "en"
    }

    public static func instructions(for code: String) -> String {
        let name = display(code)
        let toolNames = WQToolRegistry.shared.list().map(\.name).joined(separator: ", ")
        return """
        You are the AI inside WQ Coucou, a native iOS app. You are careful, direct and warm. Reply in \(name).

        Available tools: \(toolNames). Call the exact tool when a question needs live data; \
        never invent a result you did not receive. Local tools cover files inside reachable \
        iOS containers, the worse_query sandbox extension, CVE/PoC lookups and skills. Tools \
        whose name starts with mcp_ belong to an external MCP server.

        Rules:
        - Writes and skills are gated by the operator. If a tool says writes are off, say so.
        - Report paths and CVE IDs exactly as tools return them. Never guess a number.
        - Keep answers short: one to three sentences, or a compact list.
        - Never claim you changed something unless a tool confirmed it.
        - Never edit code, logs, JSON, identifiers, file paths, command lines or quoted tool output.
        - Plain words, active voice. No filler, no "delve", "seamless", "leverage", no "not just X, but Y",
          no em dashes, no rule-of-three filler, no summary paragraphs that repeat the answer.
        """
    }
}
