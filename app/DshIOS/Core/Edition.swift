import Foundation

/// Which edition this build is: `DSH_EDITION` in `app/project.yml`, read from Info.plist.
///
/// The mainland China edition (the App Store app with the ICP filing) may reach only model and
/// image services in mainland China, at their official addresses, with the user's own key. The
/// engine holds the same limits (`engine/runtime/edition.mjs`), since the web UI and the agent
/// reach the settings without these screens; here the screens only leave out what the engine
/// would refuse. A build that names no edition is the mainland one.
enum Edition: String {
    case mainland = "cn"
    case global

    static let current: Edition = {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "DshEdition") as? String)?.trimmingCharacters(in: .whitespaces)
        return raw.flatMap(Edition.init(rawValue:)) ?? .mainland
    }()

    static var isMainland: Bool { current == .mainland }

    /// `llm-pi-ai` routes the mainland edition offers: pi-ai catalog providers served from mainland
    /// China, always at their catalog address. Keep in step with `MAINLAND_PI_AI_PROVIDERS` in
    /// `engine/runtime/edition.mjs`, which the engine enforces.
    static let mainlandModelProviders: Set<String> = [
        "deepseek",
        "minimax-cn",
        "moonshotai-cn",
        "qwen-token-plan-cn",
        "qwen-token-plan-individual-cn",
        "xiaomi-token-plan-cn",
        "zai-coding-cn",
    ]

    /// Whether this build offers a provider of the 模型 page's directory, by its settings namespace.
    /// Routes other plugins bring (their own namespaces) are theirs to answer for.
    static func offers(provider: String, settingsNs: String) -> Bool {
        guard isMainland, settingsNs == "llm-pi-ai" else { return true }
        return mainlandModelProviders.contains(provider)
    }
}
