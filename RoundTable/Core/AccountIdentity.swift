import Foundation

/// The email a subscription is signed in with, read from the CLI's own files. Subscriptions are named by
/// it: it can't be changed and never sounds like an agent's name.
nonisolated enum AccountIdentity {
    static func email(for account: Account) -> String? {
        switch account.provider {
        case .codex: codexEmail(home: account.configDir)
        case .claude: claudeEmail(configDir: account.configDir, isDefault: account.usesDefaultConfig)
        case .opencode: nil   // a setup of many providers, not one account
        }
    }

    /// Codex: <CODEX_HOME>/auth.json → tokens.id_token (a JWT) → "email" claim.
    private static func codexEmail(home: String) -> String? {
        let url = URL(fileURLWithPath: home).appendingPathComponent("auth.json")
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = (json["tokens"] as? [String: Any])?["id_token"] as? String else { return nil }
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let decoded = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: decoded) as? [String: Any] else { return nil }
        return claims["email"] as? String
    }

    /// Claude: .claude.json → oauthAccount.emailAddress. With the default setup it lives in the home folder;
    /// with a separate config folder (CLAUDE_CONFIG_DIR) it lives inside that folder.
    private static func claudeEmail(configDir: String, isDefault: Bool) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let url = isDefault ? home.appendingPathComponent(".claude.json")
                            : URL(fileURLWithPath: configDir).appendingPathComponent(".claude.json")
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["oauthAccount"] as? [String: Any] else { return nil }
        return oauth["emailAddress"] as? String
    }
}
