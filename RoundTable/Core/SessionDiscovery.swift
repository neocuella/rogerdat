import Foundation

/// Finds threads the CLIs already saved, so existing conversations can become agents.
nonisolated enum SessionDiscovery {
    static func threads(for account: Account, projectPath: String) -> [ThreadInfo] {
        switch account.provider {
        case .claude: claudeThreads(configDir: account.configDir, projectPath: projectPath)
        case .codex: codexThreads(codexHome: account.configDir, projectPath: projectPath)
        case .opencode: OpenCode.threads(projectPath: projectPath)
        }
    }

    /// Claude stores sessions at <config>/projects/<path with non-alphanumerics as "-">/<session>.jsonl
    static func claudeThreads(configDir: String, projectPath: String) -> [ThreadInfo] {
        let encoded = String(projectPath.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let dir = URL(fileURLWithPath: configDir).appendingPathComponent("projects/\(encoded)")
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.pathExtension == "jsonl" }.compactMap { url in
            let date = modificationDate(url)
            // Prefer the thread's real name (set by the user or the app), then a summary, then the first message.
            var named = "", summary = "", firstMessage = ""
            for obj in jsonLines(url, limitBytes: 512_000) + FileTail.jsonLines(url, maxBytes: 256_000) {
                switch obj["type"] as? String {
                case "custom-title": if let t = obj["customTitle"] as? String, !t.isEmpty { named = t }
                case "summary": if summary.isEmpty, let s = obj["summary"] as? String { summary = s }
                case "user":
                    if firstMessage.isEmpty, let msg = obj["message"] as? [String: Any],
                       let text = msg["content"] as? String, !text.hasPrefix("<") { firstMessage = text }
                default: break
                }
            }
            let title = named.nonEmpty ?? summary.nonEmpty ?? firstMessage
            if title.isEmpty { return nil }
            return ThreadInfo(id: url.deletingPathExtension().lastPathComponent, title: clip(title), date: date)
        }
        .sorted { $0.date > $1.date }
    }

    /// Codex stores sessions at <CODEX_HOME>/sessions/YYYY/MM/DD/rollout-*.jsonl; first line is session_meta with cwd.
    static func codexThreads(codexHome: String, projectPath: String) -> [ThreadInfo] {
        // Current Codex: the thread list lives in its database (old thread files are compressed).
        if let threads = CodexDatabase.threads(codexHome: codexHome, cwd: projectPath) {
            return threads.map { ThreadInfo(id: $0.id, title: $0.title.isEmpty ? "Untitled thread" : clip($0.title), date: $0.updated) }
        }
        return codexThreadsFromFiles(codexHome: codexHome, projectPath: projectPath)
    }

    private static func codexThreadsFromFiles(codexHome: String, projectPath: String) -> [ThreadInfo] {
        let root = URL(fileURLWithPath: codexHome).appendingPathComponent("sessions")
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        var files: [(URL, Date)] = []
        for case let url as URL in walker where url.pathExtension == "jsonl" {
            files.append((url, modificationDate(url)))
        }
        files.sort { $0.1 > $1.1 }
        let names = codexThreadNames(codexHome: codexHome)
        let firstPrompts = codexFirstPrompts(codexHome: codexHome)
        return files.prefix(400).compactMap { url, date in
            let lines = jsonLines(url, limitBytes: 256_000)
            guard let meta = lines.first, meta["type"] as? String == "session_meta",
                  let payload = meta["payload"] as? [String: Any],
                  payload["cwd"] as? String == projectPath,
                  // Skip helper threads Codex spawns internally (source: {"subagent": …}).
                  (payload["source"] as? [String: Any])?["subagent"] == nil,
                  let id = (payload["id"] ?? payload["session_id"]) as? String else { return nil }
            let title = names[id] ?? firstPrompts[id] ?? firstUserMessage(in: lines) ?? ""
            return ThreadInfo(id: id, title: title.isEmpty ? "Untitled thread" : clip(title), date: date)
        }
    }

    /// Codex keeps thread names in <CODEX_HOME>/session_index.jsonl ({"id", "thread_name"}); the latest line wins.
    private static func codexThreadNames(codexHome: String) -> [String: String] {
        let url = URL(fileURLWithPath: codexHome).appendingPathComponent("session_index.jsonl")
        var names: [String: String] = [:]
        for obj in jsonLines(url, limitBytes: 20_000_000) {
            if let id = obj["id"] as? String, let name = obj["thread_name"] as? String, !name.isEmpty { names[id] = name }
        }
        return names
    }

    /// Fallback: the first prompt of each thread from <CODEX_HOME>/history.jsonl ({"session_id", "text"}).
    private static func codexFirstPrompts(codexHome: String) -> [String: String] {
        let url = URL(fileURLWithPath: codexHome).appendingPathComponent("history.jsonl")
        var prompts: [String: String] = [:]
        for obj in jsonLines(url, limitBytes: 50_000_000) {
            if let id = obj["session_id"] as? String, prompts[id] == nil, let text = obj["text"] as? String { prompts[id] = text }
        }
        return prompts
    }

    /// Last fallback: the first user message inside the thread file (new item format and older event format).
    private static func firstUserMessage(in lines: [[String: Any]]) -> String? {
        for obj in lines where obj["type"] as? String == "event_msg" {
            guard let p = obj["payload"] as? [String: Any] else { continue }
            if p["type"] as? String == "user_message", let m = p["message"] as? String { return m }
            if p["type"] as? String == "item_completed", let item = p["item"] as? [String: Any],
               item["type"] as? String == "UserMessage" {
                let text = (item["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
                if !text.isEmpty { return text }
            }
        }
        return nil
    }

    private static func modificationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    private static func jsonLines(_ url: URL, limitBytes: Int) -> [[String: Any]] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: limitBytes)) ?? Data()
        return data.split(separator: UInt8(ascii: "\n")).compactMap {
            try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any]
        }
    }

    private static func clip(_ s: String) -> String {
        let flat = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return flat.count > 90 ? String(flat.prefix(90)) + "…" : flat
    }
}
