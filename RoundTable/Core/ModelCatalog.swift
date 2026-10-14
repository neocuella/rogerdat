import Foundation

nonisolated struct ModelOption: Identifiable, Hashable, Sendable {
    var id: String          // value passed to --model / -m
    var name: String
    var detail: String = ""
}

/// Models an agent can pick. Codex lists what the signed-in account offers (`codex debug models`);
/// Claude has no list command, so we offer its aliases, which always point at the newest version.
nonisolated enum ModelCatalog {
    static let claude: [ModelOption] = [
        ModelOption(id: "fable", name: "Fable", detail: "Most capable"),
        ModelOption(id: "opus", name: "Opus", detail: "Deep reasoning for complex work"),
        ModelOption(id: "sonnet", name: "Sonnet", detail: "Fast and capable for everyday work"),
        ModelOption(id: "haiku", name: "Haiku", detail: "Fastest, for simple tasks"),
    ]

    static func models(for account: Account) async -> [ModelOption] {
        switch account.provider {
        case .claude: return claude
        case .codex: return await codex(account)
        }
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
                return ModelOption(id: slug, name: m["display_name"] as? String ?? slug,
                                   detail: m["description"] as? String ?? "")
            }
    }
}
