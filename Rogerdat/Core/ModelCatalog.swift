import Foundation

nonisolated struct ModelOption: Identifiable, Hashable, Sendable {
    var id: String          // value passed to --model / -m
    var name: String
    var detail: String = ""
    /// Effort levels the model takes (low, medium, high, xhigh, max; Codex adds ultra). Empty: no effort setting.
    var efforts: [String] = []
    /// The level the CLI uses when none is chosen.
    var defaultEffort: String?
    /// An earlier version, listed after the current ones.
    var earlier = false
    /// OpenCode: the provider it comes from, shown as a submenu.
    var group: String?
    /// Context window in tokens, when the CLI reports it (for the context battery).
    var contextWindow: Int?
}

/// Models an agent can pick, with their effort levels. Claude reports what the signed-in account offers
/// when its CLI starts in SDK mode (`initialize`); Codex lists them with `codex debug models`.
nonisolated enum ModelCatalog {
    static let effortNames: [String: String] = [
        "low": "Low", "medium": "Medium", "high": "High", "xhigh": "Extra high", "max": "Max", "ultra": "Ultra",
    ]

    /// Earlier Claude versions the CLI still accepts by full name; its picker only lists the newest.
    /// (From the CLI's model registry, with the effort support it records for each.)
    static let earlierClaude: [ModelOption] = [
        ModelOption(id: "claude-fable-5", name: "Fable 5", efforts: allClaudeEfforts, defaultEffort: "high", earlier: true),
        ModelOption(id: "claude-opus-5", name: "Opus 5", efforts: allClaudeEfforts, defaultEffort: "high", earlier: true),
        ModelOption(id: "claude-opus-4-8", name: "Opus 4.8", efforts: allClaudeEfforts, defaultEffort: "high", earlier: true),
        ModelOption(id: "claude-opus-4-7", name: "Opus 4.7", efforts: allClaudeEfforts, defaultEffort: "xhigh", earlier: true),
        ModelOption(id: "claude-sonnet-5", name: "Sonnet 5", efforts: allClaudeEfforts, defaultEffort: "high", earlier: true),
    ]
    private static let allClaudeEfforts = ["low", "medium", "high", "xhigh", "max"]

    /// If the CLI can't be asked (not installed, signed out), its aliases, which point at the newest versions.
    static let claudeFallback: [ModelOption] = [
        ModelOption(id: "fable", name: "Fable", detail: "Most capable", efforts: allClaudeEfforts),
        ModelOption(id: "opus", name: "Opus", detail: "Deep reasoning for complex work", efforts: allClaudeEfforts),
        ModelOption(id: "sonnet", name: "Sonnet", detail: "Fast and capable for everyday work", efforts: allClaudeEfforts),
        ModelOption(id: "haiku", name: "Haiku", detail: "Fastest, for simple tasks", efforts: allClaudeEfforts),
    ]

    private static let cache = ModelCache()

    /// A model's context window, if its subscription's list (already loaded) reports one.
    static func contextWindow(for account: Account, model: String) -> Int? {
        cache.get(account.id)?.first { $0.id == model }?.contextWindow
    }

    static func models(for account: Account) async -> [ModelOption] {
        if let cached = cache.get(account.id) { return cached }
        let list: [ModelOption]
        switch account.provider {
        case .claude: list = (await claude(account)) + earlierClaude
        case .codex: list = await codex(account)
        case .opencode: list = await OpenCode.models()
        }
        if !list.isEmpty { cache.set(account.id, list) }
        return list
    }

    /// Starts the CLI in SDK mode, asks for its settings and reads the model list. No message is sent.
    private static func claude(_ account: Account) async -> [ModelOption] {
        guard let exe = Shell.resolve("claude") else { return claudeFallback }
        let request = #"{"type":"control_request","request_id":"rt-models","request":{"subtype":"initialize"}}"#
        let lines = await Shell.firstLine(
            exe, ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"],
            env: Shell.environment(for: account), input: request + "\n", timeout: 20
        ) { $0.contains("\"control_response\"") }
        guard let line = lines,
              let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let response = (json["response"] as? [String: Any])?["response"] as? [String: Any],
              let models = response["models"] as? [[String: Any]] else { return claudeFallback }
        let list = models.compactMap { m -> ModelOption? in
            guard let value = m["value"] as? String, value != "default" else { return nil }
            // "Opus 5.5 · Best for everyday, complex tasks · $4/$20 per Mtok": the version is the first part.
            let parts = (m["description"] as? String ?? "").components(separatedBy: " · ")
            let display = m["displayName"] as? String ?? value
            let named = parts.first.flatMap { $0.hasPrefix(display) ? $0 : nil } ?? display
            return ModelOption(id: value, name: named,
                               detail: parts.dropFirst().joined(separator: " · "),
                               efforts: m["supportedEffortLevels"] as? [String] ?? [],
                               defaultEffort: nil)
        }
        return list.isEmpty ? claudeFallback : list
    }

    private static func codex(_ account: Account) async -> [ModelOption] {
        guard let exe = Shell.resolve("codex") else { return [] }
        let r = await Shell.run(exe, ["debug", "models"], env: Shell.environment(for: account))
        guard let json = try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8)) else { return [] }
        let list = (json as? [[String: Any]]) ?? ((json as? [String: Any])?["models"] as? [[String: Any]]) ?? []
        return list
            .filter { ($0["visibility"] as? String ?? "list") == "list" }
            .sorted { ($0["priority"] as? Int ?? 999) < ($1["priority"] as? Int ?? 999) }
            .compactMap { m in
                guard let slug = m["slug"] as? String else { return nil }
                let levels = (m["supported_reasoning_levels"] as? [[String: Any]] ?? []).compactMap { $0["effort"] as? String }
                return ModelOption(id: slug, name: m["display_name"] as? String ?? slug,
                                   detail: m["description"] as? String ?? "",
                                   efforts: levels, defaultEffort: m["default_reasoning_level"] as? String)
            }
    }
}

/// Model lists per subscription, kept for the session (asking the CLI takes a second or two).
private nonisolated final class ModelCache: @unchecked Sendable {
    private let lock = NSLock()
    private var lists: [UUID: [ModelOption]] = [:]
    func get(_ id: UUID) -> [ModelOption]? { lock.withLock { lists[id] } }
    func set(_ id: UUID, _ list: [ModelOption]) { lock.withLock { lists[id] = list } }
}
