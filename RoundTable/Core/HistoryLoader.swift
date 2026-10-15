import Foundation

/// Reads a thread's saved history from the CLI's own files and turns it into transcript items.
nonisolated enum HistoryLoader {
    struct History: Sendable {
        var items: [TranscriptItem] = []
        var changedFiles: [String] = []
        /// Context use at the end of the saved thread, when the files record it.
        var context: ContextUsage?
    }

    static let maxItems = 400

    static func load(account: Account, sessionID: String) -> History {
        switch account.provider {
        case .claude: claude(configDir: account.configDir, sessionID: sessionID)
        case .codex: codex(codexHome: account.configDir, sessionID: sessionID)
        case .opencode: OpenCode.history(sessionID: sessionID)
        }
    }

    // MARK: Claude: <config>/projects/<encoded cwd>/<session>.jsonl, same event shapes as stream-json

    static func claude(configDir: String, sessionID: String) -> History {
        let projects = URL(fileURLWithPath: configDir).appendingPathComponent("projects")
        // Search every project folder: isolated (worktree) threads live under a different cwd.
        let dirs = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        guard let file = dirs.map({ $0.appendingPathComponent("\(sessionID).jsonl") })
            .first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return History() }

        var history = History()
        var toolIndex: [String: Int] = [:]
        for obj in lines(file) {
            guard let message = obj["message"] as? [String: Any], obj["isMeta"] as? Bool != true else { continue }
            switch obj["type"] as? String {
            case "user":
                if let text = message["content"] as? String {
                    if !text.hasPrefix("<") { history.items.append(TranscriptItem(kind: .user, text: text)) }
                } else if let blocks = message["content"] as? [[String: Any]] {
                    for block in blocks {
                        switch block["type"] as? String {
                        case "tool_result":
                            if let id = block["tool_use_id"] as? String, let i = toolIndex[id] {
                                history.items[i].output = clip(AgentRuntime.flatten(block["content"]), 4000)
                                history.items[i].failed = block["is_error"] as? Bool == true
                            }
                        case "text":
                            if let text = block["text"] as? String, !text.hasPrefix("<") {
                                history.items.append(TranscriptItem(kind: .user, text: text))
                            }
                        default: break
                        }
                    }
                }
            case "assistant":
                if let usage = message["usage"] as? [String: Any] {
                    let keys = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens"]
                    let used = keys.compactMap { (usage[$0] as? NSNumber)?.intValue }.reduce(0, +)
                    if used > 0 { history.context = ContextUsage(used: used, window: ContextUsage.claudeWindowGuess(used: used)) }
                }
                for block in message["content"] as? [[String: Any]] ?? [] {
                    switch block["type"] as? String {
                    case "text":
                        if let text = block["text"] as? String { appendAssistant(text, to: &history) }
                    case "tool_use":
                        let name = block["name"] as? String ?? "tool"
                        let input = block["input"] as? [String: Any] ?? [:]
                        if ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(name),
                           let path = (input["file_path"] ?? input["notebook_path"]) as? String,
                           !history.changedFiles.contains(path) {
                            history.changedFiles.append(path)
                        }
                        history.items.append(TranscriptItem(kind: .tool,
                                                            text: AgentRuntime.describeClaudeTool(name, input),
                                                            detail: AgentRuntime.prettyJSON(input)))
                        if let id = block["id"] as? String { toolIndex[id] = history.items.count - 1 }
                    default: break
                    }
                }
            default: break
            }
        }
        return trimmed(history)
    }

    // MARK: Codex: <CODEX_HOME>/sessions/YYYY/MM/DD/rollout-…-<session>.jsonl

    static func codex(codexHome: String, sessionID: String) -> History {
        guard let file = UsageParser.codexThreadFile(codexHome: codexHome, sessionID: sessionID),
              file.pathExtension == "jsonl" else {
            return codexFromDatabase(codexHome: codexHome, sessionID: sessionID)
        }

        var history = History()
        for obj in lines(file) where obj["type"] as? String == "event_msg" {
            guard let payload = obj["payload"] as? [String: Any] else { continue }
            switch payload["type"] as? String {
            case "item_completed":
                if let item = payload["item"] as? [String: Any] { codexItem(item, into: &history) }
            case "token_count":
                if let context = UsageParser.codex(tokenCount: payload).1 { history.context = context }
            // Older Codex versions logged plain message events instead of items.
            case "user_message":
                if let text = payload["message"] as? String { history.items.append(TranscriptItem(kind: .user, text: text)) }
            case "agent_message":
                if let text = payload["message"] as? String { appendAssistant(text, to: &history) }
            default: break
            }
        }
        return trimmed(history)
    }

    /// History from Codex's database (threads whose files are compressed or gone). Items use the
    /// app-server shapes: userMessage, agentMessage, imageGeneration, commandExecution, fileChange…
    private static func codexFromDatabase(codexHome: String, sessionID: String) -> History {
        guard let items = CodexDatabase.items(codexHome: codexHome, threadID: sessionID) else { return History() }
        var history = History()
        for item in items {
            switch item["type"] as? String {
            case "userMessage":
                let text = (item["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { history.items.append(TranscriptItem(kind: .user, text: text)) }
            case "agentMessage":
                appendAssistant(item["text"] as? String ?? "", to: &history)
            case "imageGeneration":
                if let path = item["savedPath"] as? String, FileManager.default.fileExists(atPath: path) {
                    history.items.append(TranscriptItem(kind: .image, text: path, detail: item["revisedPrompt"] as? String ?? ""))
                }
            case "fileChange":
                for change in item["changes"] as? [[String: Any]] ?? [] {
                    if let path = change["path"] as? String, !history.changedFiles.contains(path) { history.changedFiles.append(path) }
                }
            case "commandExecution":
                let command = item["command"] as? String ?? ""
                history.items.append(TranscriptItem(kind: .tool, text: "Running: \(command)", detail: command,
                                                    failed: (item["exitCode"] as? Int ?? 0) != 0))
            default:
                break
            }
        }
        return trimmed(history)
    }

    private static func codexItem(_ item: [String: Any], into history: inout History) {
        func text(_ key: String) -> String {
            (item[key] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        switch item["type"] as? String {
        case "UserMessage":
            let t = text("content")
            if !t.isEmpty { history.items.append(TranscriptItem(kind: .user, text: t)) }
        case "AgentMessage":
            appendAssistant(text("content"), to: &history)
        case "Reasoning":
            let summary = (item["summary_text"] as? [String] ?? []).joined(separator: "\n")
            if !summary.isEmpty { history.items.appendMergingThinking(TranscriptItem(kind: .thinking, text: "Thinking", detail: summary)) }
        case "CommandExecution":
            let parts = item["command"] as? [String] ?? []
            let command = parts.last ?? ""
            history.items.append(TranscriptItem(kind: .tool, text: "Running: \(command)", detail: command,
                                                output: clip(item["aggregated_output"] as? String ?? "", 4000),
                                                failed: (item["exit_code"] as? Int ?? 0) != 0))
        case "FileChange":
            let paths = (item["changes"] as? [String: Any])?.keys.sorted() ?? []
            for path in paths where !history.changedFiles.contains(path) { history.changedFiles.append(path) }
            history.items.append(TranscriptItem(kind: .tool, text: "Changed \(paths.count) file(s)",
                                                detail: paths.joined(separator: "\n")))
        case "Extension":
            if (item["kind"] as? String ?? "").hasPrefix("image_gen"), let path = item["savedPath"] as? String,
               FileManager.default.fileExists(atPath: path) {
                history.items.append(TranscriptItem(kind: .image, text: path, detail: item["revisedPrompt"] as? String ?? ""))
            }
        case "McpToolCall":
            history.items.append(TranscriptItem(kind: .tool,
                                                text: "Using \(item["server"] as? String ?? "") \(item["tool"] as? String ?? "")"))
        default: break
        }
    }

    // MARK: Helpers

    private static func appendAssistant(_ raw: String, to history: inout History) {
        let text = raw.replacingOccurrences(of: AgentRuntime.needsInputMarker, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { history.items.append(TranscriptItem(kind: .assistant, text: text)) }
    }

    private static func trimmed(_ history: History) -> History {
        var h = history
        // A reply that embeds an image already shows it; drop the separate image item for the same file.
        let embedded = Set(h.items.filter { $0.kind == .assistant }.flatMap { ImagePaths.inMarkdown($0.text) }.map(ImagePaths.normalize))
        h.items.removeAll { $0.kind == .image && embedded.contains(ImagePaths.normalize($0.text)) }
        if h.items.count > maxItems { h.items.removeFirst(h.items.count - maxItems) }
        // Divider between saved history and anything new in this session.
        if !h.items.isEmpty { h.items.append(TranscriptItem(kind: .notice, text: "Saved history above")) }
        return h
    }

    /// The end of the thread file only: threads can be over a gigabyte, and the view shows the latest part.
    private static func lines(_ url: URL) -> [[String: Any]] {
        FileTail.jsonLines(url, maxBytes: 6_000_000)
    }

    private static func clip(_ s: String, _ max: Int) -> String {
        s.count > max ? String(s.prefix(max)) + "…" : s
    }
}

extension Array where Element == TranscriptItem {
    /// Consecutive thinking steps collapse into one row so they don't drown out the conversation.
    nonisolated mutating func appendMergingThinking(_ item: TranscriptItem) {
        if item.kind == .thinking, let last = indices.last, self[last].kind == .thinking {
            self[last].detail += "\n\n" + item.detail
        } else {
            append(item)
        }
    }
}
