import Foundation

/// Reads a thread's saved history from the CLI's own files and turns it into transcript items.
nonisolated enum HistoryLoader {
    struct History: Sendable {
        var items: [TranscriptItem] = []
        var changedFiles: [String] = []
        /// Context use at the end of the saved thread, when the files record it.
        var context: ContextUsage?
        /// Where the earlier part of the thread is, when there's more than this page. nil: this is the start.
        var more: Cursor?
    }

    /// The earlier part of a thread: lines already read but not shown yet, then the file before `fileEnd`.
    struct Cursor: Sendable {
        var fileEnd: UInt64?
        var buffered: [TranscriptItem] = []
        var isEmpty: Bool { buffered.isEmpty && (fileEnd ?? 0) == 0 }
    }

    static let maxItems = 400
    /// How much of a thread file one page reads; threads can be over a gigabyte.
    static let pageBytes = 6_000_000

    /// A page of a thread's history: the latest part (no cursor), or the part before `cursor`.
    static func load(account: Account, sessionID: String, before cursor: Cursor? = nil) -> History {
        // Lines already read and waiting come first.
        if let cursor, !cursor.buffered.isEmpty {
            var history = History(items: Array(cursor.buffered.suffix(maxItems)))
            var rest = cursor
            rest.buffered.removeLast(history.items.count)
            history.more = rest.isEmpty ? nil : rest
            return history
        }
        if let cursor, (cursor.fileEnd ?? 0) == 0 { return History() }
        switch account.provider {
        case .claude: return claude(configDir: account.configDir, sessionID: sessionID, before: cursor?.fileEnd)
        case .codex: return codex(codexHome: account.configDir, sessionID: sessionID, before: cursor?.fileEnd)
        case .opencode: return paged(OpenCode.history(sessionID: sessionID), fileStart: nil, first: cursor == nil)
        }
    }

    /// The file a thread is saved in, for watching it (for OpenCode, the database all its sessions are in).
    static func threadFile(account: Account, sessionID: String) -> URL? {
        switch account.provider {
        case .claude:
            let projects = URL(fileURLWithPath: account.configDir).appendingPathComponent("projects")
            let dirs = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
            return dirs.map { $0.appendingPathComponent("\(sessionID).jsonl") }
                .first { FileManager.default.fileExists(atPath: $0.path) }
        case .codex:
            return UsageParser.codexThreadFile(codexHome: account.configDir, sessionID: sessionID)
        case .opencode:
            // One database for every session: its write-ahead log changes with each message.
            let dir = URL(fileURLWithPath: Provider.opencode.defaultConfigDir)
            let wal = dir.appendingPathComponent("opencode.db-wal"), db = dir.appendingPathComponent("opencode.db")
            return FileManager.default.fileExists(atPath: wal.path) ? wal : (FileManager.default.fileExists(atPath: db.path) ? db : nil)
        }
    }

    // MARK: Claude: <config>/projects/<encoded cwd>/<session>.jsonl, same event shapes as stream-json

    static func claude(configDir: String, sessionID: String, before end: UInt64?) -> History {
        let projects = URL(fileURLWithPath: configDir).appendingPathComponent("projects")
        // Search every project folder: isolated (worktree) threads live under a different cwd.
        let dirs = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        guard let file = dirs.map({ $0.appendingPathComponent("\(sessionID).jsonl") })
            .first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return History() }

        var history = History()
        var toolIndex: [String: Int] = [:]
        let (objects, start) = lines(file, before: end)
        for obj in objects {
            guard let message = obj["message"] as? [String: Any], obj["isMeta"] as? Bool != true else { continue }
            switch obj["type"] as? String {
            case "user":
                if let text = message["content"] as? String {
                    if !text.hasPrefix("<") || text.contains("_reply>") { if let item = userItem(text) { history.items.append(item) } }
                } else if let blocks = message["content"] as? [[String: Any]] {
                    for block in blocks {
                        switch block["type"] as? String {
                        case "tool_result":
                            if let id = block["tool_use_id"] as? String, let i = toolIndex[id] {
                                history.items[i].output = clip(AgentRuntime.flatten(block["content"]), 4000)
                                history.items[i].failed = block["is_error"] as? Bool == true
                            }
                        case "text":
                            if let text = block["text"] as? String, !text.hasPrefix("<") || text.contains("_reply>"),
                               let item = userItem(text) {
                                history.items.append(item)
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
        return paged(history, fileStart: start, first: end == nil)
    }

    // MARK: Codex: <CODEX_HOME>/sessions/YYYY/MM/DD/rollout-…-<session>.jsonl

    static func codex(codexHome: String, sessionID: String, before end: UInt64?) -> History {
        guard let file = UsageParser.codexThreadFile(codexHome: codexHome, sessionID: sessionID),
              file.pathExtension == "jsonl" else {
            // Read whole from the database; earlier pages come from the buffer, so this is only the first.
            return end == nil ? codexFromDatabase(codexHome: codexHome, sessionID: sessionID) : History()
        }

        var history = History()
        let (objects, start) = lines(file, before: end)
        for obj in objects where obj["type"] as? String == "event_msg" {
            guard let payload = obj["payload"] as? [String: Any] else { continue }
            switch payload["type"] as? String {
            case "item_completed":
                if let item = payload["item"] as? [String: Any] { codexItem(item, into: &history) }
            case "token_count":
                if let context = UsageParser.codex(tokenCount: payload).1 { history.context = context }
            // Older Codex versions logged plain message events instead of items.
            case "user_message":
                if let text = payload["message"] as? String, let item = userItem(text) { history.items.append(item) }
            case "agent_message":
                if let text = payload["message"] as? String { appendAssistant(text, to: &history) }
            default: break
            }
        }
        return paged(history, fileStart: start, first: end == nil)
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
                if let item = userItem(text) { history.items.append(item) }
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
        return paged(history, fileStart: nil, first: true)
    }

    private static func codexItem(_ item: [String: Any], into history: inout History) {
        func text(_ key: String) -> String {
            (item[key] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        switch item["type"] as? String {
        case "UserMessage":
            if let item = userItem(text("content")) { history.items.append(item) }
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

    /// A user message as saved by the CLI or the desktop apps, turned into what the Chief actually said:
    /// a picked answer to an agent's question becomes that answer (the question as its caption), and
    /// context blocks the app attached automatically ("ambient" UI state) are dropped.
    static func userItem(_ raw: String) -> TranscriptItem? {
        var text = raw
        var caption = ""
        if let reply = text.firstMatch(of: /<send_user_message_question_reply>([\s\S]*?)<\/send_user_message_question_reply>/) {
            let json = String(reply.1).trimmingCharacters(in: .whitespacesAndNewlines)
            let answers = (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]]) ?? []
            let picked = answers.compactMap { $0["answer"] as? String }
            let questions = answers.compactMap { $0["question"] as? String }
            text = text.replacingCharacters(in: reply.range, with: picked.joined(separator: "\n"))
            if !questions.isEmpty { caption = "Answer to: " + questions.joined(separator: " · ") }
        }
        // <something-context source="…">…</something-context>: supplied by the app, not typed by the Chief.
        text = text.replacing(/<([a-z][a-z0-9_-]*-context)\b[^>]*>[\s\S]*?<\/\1>/, with: "")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("## My request:") { text = String(text.dropFirst("## My request:".count)).trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !text.isEmpty else { return nil }
        return TranscriptItem(kind: .user, text: text, detail: caption)
    }

    private static func appendAssistant(_ raw: String, to history: inout History) {
        let text = raw.replacingOccurrences(of: AgentRuntime.needsInputMarker, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { history.items.append(TranscriptItem(kind: .assistant, text: text)) }
    }

    /// One page: at most `maxItems` lines, the rest (and the file before `fileStart`) left for scrolling up.
    static func paged(_ history: History, fileStart: UInt64?, first: Bool) -> History {
        var h = history
        // A reply that embeds an image already shows it; drop the separate image item for the same file.
        let embedded = Set(h.items.filter { $0.kind == .assistant }.flatMap { ImagePaths.inMarkdown($0.text) }.map(ImagePaths.normalize))
        h.items.removeAll { $0.kind == .image && embedded.contains(ImagePaths.normalize($0.text)) }
        var older: [TranscriptItem] = []
        if h.items.count > maxItems {
            older = Array(h.items.prefix(h.items.count - maxItems))
            h.items.removeFirst(older.count)
        }
        let more = Cursor(fileEnd: fileStart, buffered: older)
        h.more = more.isEmpty ? nil : more
        // Divider between saved history and anything new in this session.
        if first, !h.items.isEmpty { h.items.append(TranscriptItem(kind: .notice, text: "Saved history above")) }
        return h
    }

    /// One page of the thread file, ending at `end` (the file's end for the latest page), and where it began.
    private static func lines(_ url: URL, before end: UInt64?) -> ([[String: Any]], UInt64) {
        guard let (data, start) = FileTail.window(url, maxBytes: pageBytes, endingAt: end) else { return ([], 0) }
        let objects = data.split(separator: UInt8(ascii: "\n")).compactMap {
            try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any]
        }
        return (objects, start)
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
