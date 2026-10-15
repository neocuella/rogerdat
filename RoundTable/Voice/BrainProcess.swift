import Foundation

/// The brain's CLI kept running between requests, so each answer skips the CLI's startup (seconds).
/// Claude: one `claude -p` stream-json process with no tools. Codex: `codex app-server` with one
/// temporary, read-only thread. Requests run one at a time.
final class BrainProcess {
    struct Answer {
        var text: String
        var contextTokens: Int
    }

    let account: Account
    let model: String
    private let persona: String
    private let folder: URL
    private let store: AppStore

    private var process: Process?
    private var stdin: FileHandle?
    private var generation = 0
    private var pending: CheckedContinuation<Answer?, Never>?
    private var tail: Task<Void, Never>?
    /// A startup in progress; later callers wait for it instead of starting a second process.
    private var starting: Task<Bool, Never>?

    // Codex app-server state.
    private var nextRequestID = 0
    private var requestWaiters: [Int: CheckedContinuation<[String: Any]?, Never>] = [:]
    private var threadID: String?
    private var codexTokens = 0

    init(account: Account, model: String, persona: String, folder: URL, store: AppStore) {
        self.account = account
        self.model = model
        self.persona = persona
        self.folder = folder
        self.store = store
    }

    var isRunning: Bool { process?.isRunning == true }

    enum State: Equatable { case idle, starting, ready(Date), failed(String) }
    /// Reported to the Dispatch screen so "Start Fresh Thread" visibly does something.
    var onStateChange: (State) -> Void = { _ in }

    /// Starts the CLI (and, for Codex, its thread) ahead of the first request.
    func warmUp() {
        Task { _ = await ensureStarted() }
    }

    func stop() {
        generation += 1
        try? stdin?.close()
        if let process, process.isRunning { process.terminate() }
        process = nil
        stdin = nil
        threadID = nil
        pending?.resume(returning: nil)
        pending = nil
        requestWaiters.values.forEach { $0.resume(returning: nil) }
        requestWaiters.removeAll()
    }

    /// One request at a time, each waiting for the previous one.
    func ask(_ prompt: String, timeout: TimeInterval = 30) async -> Answer? {
        let previous = tail
        let task = Task { () -> Answer? in
            await previous?.value
            return await self.run(prompt, timeout: timeout)
        }
        tail = Task { _ = await task.value }
        return await task.value
    }

    private func run(_ prompt: String, timeout: TimeInterval) async -> Answer? {
        guard await ensureStarted() else { return nil }
        let myGeneration = generation
        let timer = Task {
            try? await Task.sleep(for: .seconds(timeout))
            if !Task.isCancelled, self.generation == myGeneration { self.stop() }   // hung: restart next time
        }
        defer { timer.cancel() }
        switch account.provider {
        case .claude:
            return await withCheckedContinuation { continuation in
                pending = continuation
                write(["type": "user", "message": ["role": "user", "content": prompt]])
            }
        case .codex:
            guard let threadID else { return nil }
            return await withCheckedContinuation { continuation in
                pending = continuation
                _ = sendRequest("turn/start", ["threadId": threadID, "input": [["type": "text", "text": prompt]]])
            }
        case .opencode:
            return nil   // Dispatch's brain runs on Claude or Codex only
        }
    }

    // MARK: Starting

    private func ensureStarted() async -> Bool {
        if isRunning && (account.provider == .claude || threadID != nil) { return true }
        if let starting { return await starting.value }
        onStateChange(.starting)
        let task = Task { await self.start() }
        starting = task
        let ok = await task.value
        starting = nil
        onStateChange(ok ? .ready(.now) : .failed("\(account.provider.displayName) didn't start. Check the subscription is signed in."))
        return ok
    }

    private func start() async -> Bool {
        stop()
        guard account.provider != .opencode, let exe = Shell.resolve(account.provider.binaryName) else { return false }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let args: [String] = switch account.provider {
        case .claude:
            ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
             "--tools", "", "--strict-mcp-config", "--no-session-persistence",
             "--system-prompt", persona, "--model", model.isEmpty ? "haiku" : model]
        case .codex, .opencode:
            // The brain needs none of the user's MCP servers or hooks; skipping them saves time.
            ["app-server", "-c", "mcp_servers={}", "-c", "features.hooks=false"]
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: exe)
        process.arguments = args
        process.environment = Shell.environment(for: account)
        process.currentDirectoryURL = folder
        let out = Pipe(), input = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = input
        generation += 1
        let myGeneration = generation
        Task {
            do {
                for try await line in out.fileHandleForReading.bytes.lines where self.generation == myGeneration {
                    self.handle(line)
                }
            } catch {}
            if self.generation == myGeneration { self.stop() }
        }
        do { try process.run() } catch { return false }
        self.process = process
        self.stdin = input.fileHandleForWriting

        if account.provider == .codex {
            guard await request("initialize", ["clientInfo": ["name": "roundtable", "version": "0.1"],
                                               "capabilities": NSNull()]) != nil else { stop(); return false }
            write(["method": "initialized"])
            var params: [String: Any] = ["cwd": folder.path, "sandbox": "read-only", "approvalPolicy": "never",
                                         "developerInstructions": persona, "ephemeral": true]
            if !model.isEmpty { params["model"] = model }
            guard let result = await request("thread/start", params),
                  let thread = result["thread"] as? [String: Any], let id = thread["id"] as? String else { stop(); return false }
            threadID = id
            codexTokens = 0
        }
        return true
    }

    // MARK: Messages

    private func write(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(UInt8(ascii: "\n"))
        try? stdin?.write(contentsOf: data)
    }

    private func sendRequest(_ method: String, _ params: [String: Any]) -> Int {
        nextRequestID += 1
        write(["id": nextRequestID, "method": method, "params": params])
        return nextRequestID
    }

    private func request(_ method: String, _ params: [String: Any]) async -> [String: Any]? {
        let id = sendRequest(method, params)
        return await withCheckedContinuation { continuation in requestWaiters[id] = continuation }
    }

    private func finish(_ answer: Answer?) {
        pending?.resume(returning: answer)
        pending = nil
    }

    private func handle(_ line: String) {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return }
        switch account.provider {
        case .claude:
            guard obj["type"] as? String == "result" else { return }
            let usage = obj["usage"] as? [String: Any] ?? [:]
            let tokens = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]
                .compactMap { (usage[$0] as? NSNumber)?.intValue }.reduce(0, +)
            if obj["is_error"] as? Bool == true { finish(nil); stop(); return }
            finish(Answer(text: obj["result"] as? String ?? "", contextTokens: tokens))

        case .opencode:
            break
        case .codex:
            if let id = obj["id"] as? Int, obj["method"] == nil {
                requestWaiters.removeValue(forKey: id)?.resume(returning: obj["result"] as? [String: Any])
                return
            }
            let params = obj["params"] as? [String: Any] ?? [:]
            switch obj["method"] as? String {
            case "item/completed":
                if let item = params["item"] as? [String: Any], item["type"] as? String == "agentMessage",
                   item["phase"] as? String == "final_answer" {
                    finish(Answer(text: item["text"] as? String ?? "", contextTokens: codexTokens))
                }
            case "thread/tokenUsage/updated":
                let usage = (params["tokenUsage"] as? [String: Any])?["last"] as? [String: Any]
                    ?? (params["tokenUsage"] as? [String: Any])?["total"] as? [String: Any]
                codexTokens = (usage?["inputTokens"] as? NSNumber)?.intValue ?? codexTokens
            case "account/rateLimits/updated":
                // Free, up-to-date limits for the brain's subscription.
                if let limits = params["rateLimits"] as? [String: Any] { recordLimits(limits) }
            case "turn/completed":
                if let turn = params["turn"] as? [String: Any], turn["status"] as? String == "failed" { finish(nil) }
            case "error":
                finish(nil)
            default:
                break
            }
        }
    }

    private func recordLimits(_ limits: [String: Any]) {
        var usage = AccountUsage(plan: limits["planType"] as? String)
        for key in ["primary", "secondary"] {
            guard let w = limits[key] as? [String: Any], let pct = (w["usedPercent"] as? NSNumber)?.doubleValue else { continue }
            let window = UsageWindow(percent: pct, resetsAt: (w["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) })
            if ((w["windowDurationMins"] as? NSNumber)?.intValue ?? 300) <= 600 { usage.fiveHour = window } else { usage.week = window }
        }
        if usage.fiveHour != nil || usage.week != nil { store.recordUsage(account.id, usage) }
    }
}
