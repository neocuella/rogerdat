import Foundation

/// OpenCode (opencode.ai): one setup on the Mac holding many providers, each with its own key or sign-in,
/// and models named provider/model. Round Table uses the Mac's own OpenCode setup, runs agents with
/// `opencode run --format json`, and reads sessions, history and models through the CLI.
nonisolated enum OpenCode {
    static let installer = "https://opencode.ai/install"

    // MARK: Setup

    /// How many providers are connected (the "N credentials" line of `opencode providers list`).
    static func connectedProviders() async -> Int? {
        guard let exe = Shell.resolve("opencode") else { return nil }
        let r = await Shell.run(exe, ["providers", "list"], env: Shell.toolEnvironment, timeout: 20)
        let text = (r.stdout + r.stderr).replacingOccurrences(of: #"\u001B\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
        return text.firstMatch(of: /(\d+)\s+credentials?/).flatMap { Int($0.1) } ?? (r.status == 0 ? 0 : nil)
    }

    // MARK: Models

    /// Every model from every connected provider, grouped by provider, with its context size and effort variants.
    static func models() async -> [ModelOption] {
        guard let exe = Shell.resolve("opencode") else { return [] }
        let r = await Shell.run(exe, ["models", "--verbose"], env: Shell.toolEnvironment, timeout: 60)
        var options: [ModelOption] = []
        // The output is "provider/model" on its own line, then that model's JSON.
        let blocks = r.stdout.components(separatedBy: "\n").reduce(into: [(String, String)]()) { acc, line in
            if !line.hasPrefix(" "), !line.hasPrefix("{"), !line.hasPrefix("}"), line.contains("/"), !line.contains("\"") {
                acc.append((line.trimmingCharacters(in: .whitespaces), ""))
            } else if !acc.isEmpty {
                acc[acc.count - 1].1 += line + "\n"
            }
        }
        for (id, body) in blocks {
            guard let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else { continue }
            if json["status"] as? String == "deprecated" { continue }
            let provider = id.components(separatedBy: "/").first ?? ""
            let cost = json["cost"] as? [String: Any]
            let input = (cost?["input"] as? NSNumber)?.doubleValue ?? 0, output = (cost?["output"] as? NSNumber)?.doubleValue ?? 0
            let price = input == 0 && output == 0 ? "Free" : String(format: "$%.2f/$%.2f per Mtok", input, output)
            let context = ((json["limit"] as? [String: Any])?["context"] as? NSNumber)?.intValue
            let variants = (json["variants"] as? [String: Any])?.keys.sorted { effortOrder($0) < effortOrder($1) } ?? []
            var detail = [price]
            if let context { detail.append("\(context / 1000)k context") }
            options.append(ModelOption(id: id, name: json["name"] as? String ?? id, detail: detail.joined(separator: " · "),
                                       efforts: variants, group: provider, contextWindow: context))
        }
        return options
    }

    private static func effortOrder(_ level: String) -> Int {
        ["minimal", "low", "medium", "high", "xhigh", "max"].firstIndex(of: level) ?? 99
    }

    // MARK: Sessions

    /// Saved sessions that ran in this project folder, newest first.
    static func threads(projectPath: String) -> [ThreadInfo] {
        guard let exe = Shell.resolve("opencode"),
              let json = try? JSONSerialization.jsonObject(with: Data(run(exe, ["session", "list", "--format", "json", "-n", "300"]).utf8))
                as? [[String: Any]] else { return [] }
        let target = (projectPath as NSString).resolvingSymlinksInPath
        return json.compactMap { s in
            guard let id = s["id"] as? String, let dir = s["directory"] as? String,
                  (dir as NSString).resolvingSymlinksInPath == target else { return nil }
            let updated = (s["updated"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } ?? .distantPast
            var title = s["title"] as? String ?? ""
            if title.hasPrefix("New session - ") { title = "Untitled session" }
            return ThreadInfo(id: id, title: title.isEmpty ? "Untitled session" : String(title.prefix(80)), date: updated)
        }
        .sorted { $0.date > $1.date }
    }

    /// A session's conversation, from `opencode export`.
    static func history(sessionID: String) -> HistoryLoader.History {
        var history = HistoryLoader.History()
        guard let exe = Shell.resolve("opencode"),
              let json = try? JSONSerialization.jsonObject(with: Data(run(exe, ["export", sessionID]).utf8)) as? [String: Any],
              let messages = json["messages"] as? [[String: Any]] else { return history }
        for message in messages {
            let role = (message["info"] as? [String: Any])?["role"] as? String
            for part in message["parts"] as? [[String: Any]] ?? [] {
                switch part["type"] as? String {
                case "text":
                    guard let text = (part["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                          part["synthetic"] as? Bool != true else { continue }
                    history.items.append(TranscriptItem(kind: role == "user" ? .user : .assistant, text: text))
                case "tool":
                    history.items.append(toolItem(part))
                    if let file = changedFile(part) { history.changedFiles.append(file) }
                case "step-finish":
                    if let total = ((part["tokens"] as? [String: Any])?["total"] as? NSNumber)?.intValue, total > 0 {
                        history.context = ContextUsage(used: total, window: history.context?.window ?? 200_000)
                    }
                default:
                    break
                }
            }
        }
        if history.items.count > HistoryLoader.maxItems { history.items = Array(history.items.suffix(HistoryLoader.maxItems)) }
        return history
    }

    // MARK: Tools

    /// A finished tool call as a transcript line.
    static func toolItem(_ part: [String: Any]) -> TranscriptItem {
        let state = part["state"] as? [String: Any] ?? [:]
        let failed = state["status"] as? String == "error"
        let input = state["input"] as? [String: Any] ?? [:]
        return TranscriptItem(kind: .tool, text: describe(part), detail: AgentRuntime.prettyJSON(input),
                              output: String((state["output"] as? String ?? state["error"] as? String ?? "").prefix(4000)),
                              failed: failed)
    }

    /// "Running: npm test", "Reading routes.ts": the step shown on the card.
    static func describe(_ part: [String: Any]) -> String {
        let state = part["state"] as? [String: Any] ?? [:]
        let input = state["input"] as? [String: Any] ?? [:]
        func file() -> String { ((input["filePath"] ?? input["path"]) as? String).map { ($0 as NSString).lastPathComponent } ?? "" }
        switch part["tool"] as? String {
        case "bash": return "Running: \(input["command"] as? String ?? "")"
        case "read": return "Reading \(file())"
        case "edit", "write", "patch", "multiedit": return "Editing \(file())"
        case "grep", "glob", "list": return "Searching \(input["pattern"] as? String ?? "files")"
        case "webfetch": return "Reading \(input["url"] as? String ?? "a web page")"
        case "websearch": return "Searching the web: \(input["query"] as? String ?? "")"
        case "task": return "Delegating: \(input["description"] as? String ?? "a subtask")"
        case "todowrite", "todoread": return "Planning"
        case let tool?: return (state["title"] as? String)?.nonEmpty ?? "Using \(tool)"
        default: return "Working"
        }
    }

    /// The file an editing tool changed, if any.
    static func changedFile(_ part: [String: Any]) -> String? {
        guard ["edit", "write", "patch", "multiedit"].contains(part["tool"] as? String ?? ""),
              (part["state"] as? [String: Any])?["status"] as? String == "completed" else { return nil }
        let input = (part["state"] as? [String: Any])?["input"] as? [String: Any]
        return (input?["filePath"] ?? input?["path"]) as? String
    }

    // MARK: Process

    /// Runs the CLI to completion, synchronously (for history and session lists, already off the main thread).
    private static func run(_ exe: String, _ args: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: exe)
        process.arguments = args
        process.environment = Shell.toolEnvironment
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
