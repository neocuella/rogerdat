import Foundation

/// One usage-limit window (the 5-hour or the weekly limit) of a subscription.
nonisolated struct UsageWindow: Codable, Hashable, Sendable {
    var percent: Double          // 0...100
    var resetsAt: Date?

    /// A window whose reset time has passed is back to zero, even if we haven't heard since.
    var current: Double {
        if let resetsAt, resetsAt < .now { return 0 }
        return percent
    }
}

/// Last known limits of one subscription, as reported by its CLI.
nonisolated struct AccountUsage: Codable, Hashable, Sendable {
    var fiveHour: UsageWindow?
    var week: UsageWindow?
    /// Weekly caps on one model only (Claude: "Current week (Fable)", "(Sonnet only)"), by model name. Not the
    /// subscription's main limit: a plan can have these and no all-models weekly limit at all.
    var modelWeeks: [String: UsageWindow]?
    var plan: String?
    var updated = Date()
}

/// How full one thread's context window is.
nonisolated struct ContextUsage: Hashable, Sendable {
    var used: Int
    var window: Int
    var fraction: Double { window > 0 ? min(1, Double(used) / Double(window)) : 0 }

    /// Claude's saved files don't record the window size. Past 200k tokens the thread must be on the 1M window.
    nonisolated static func claudeWindowGuess(used: Int) -> Int { used > 200_000 ? 1_000_000 : 200_000 }
}

/// Parses the usage data both CLIs report.
nonisolated enum UsageParser {
    /// Claude stream-json `rate_limit_event`: rate_limit_info { unifiedWindows { five_hour, seven_day }, or
    /// rateLimitType + utilization, resetsAt (epoch seconds) }. Utilization may be a fraction or a percent.
    static func claude(rateLimitInfo info: [String: Any], merging old: AccountUsage?) -> AccountUsage {
        var usage = old ?? AccountUsage()
        func window(_ raw: [String: Any]?) -> UsageWindow? {
            guard let raw, let value = (raw["utilization"] as? NSNumber)?.doubleValue else { return nil }
            return UsageWindow(percent: value <= 1 ? value * 100 : value,
                               resetsAt: (raw["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) })
        }
        // Turns don't always carry the weekly window even on plans that have one (its /usage does), so a
        // weekly value from /usage is kept when a turn leaves it out.
        if let windows = info["unifiedWindows"] as? [String: Any] {
            usage.fiveHour = window(windows["five_hour"] as? [String: Any]) ?? usage.fiveHour
            usage.week = window(windows["seven_day"] as? [String: Any]) ?? usage.week
        }
        if let w = window(info) {
            switch info["rateLimitType"] as? String {
            case "five_hour": usage.fiveHour = w
            case "seven_day": usage.week = w
            default: break
            }
        }
        // "rejected" means the limit is reached even if no utilization number came with it.
        if info["status"] as? String == "rejected" {
            let reset = (info["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            if info["rateLimitType"] as? String == "seven_day" { usage.week = UsageWindow(percent: 100, resetsAt: reset) }
            else { usage.fiveHour = UsageWindow(percent: 100, resetsAt: reset) }
        }
        usage.updated = .now
        return usage
    }

    /// Codex `token_count` event payload: rate_limits { primary (300 min), secondary (10080 min), plan_type }
    /// and info { last_token_usage, model_context_window }.
    static func codex(tokenCount payload: [String: Any]) -> (AccountUsage?, ContextUsage?) {
        var usage: AccountUsage?
        if let limits = payload["rate_limits"] as? [String: Any] {
            var u = AccountUsage(plan: limits["plan_type"] as? String)
            for key in ["primary", "secondary"] {
                guard let w = limits[key] as? [String: Any], let pct = (w["used_percent"] as? NSNumber)?.doubleValue else { continue }
                let window = UsageWindow(percent: pct,
                                         resetsAt: (w["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) })
                let minutes = (w["window_minutes"] as? NSNumber)?.intValue ?? (key == "primary" ? 300 : 10080)
                if minutes <= 600 { u.fiveHour = window } else { u.week = window }
            }
            usage = u
        }
        var context: ContextUsage?
        if let info = payload["info"] as? [String: Any],
           let last = info["last_token_usage"] as? [String: Any],
           let window = (info["model_context_window"] as? NSNumber)?.intValue {
            let used = (last["total_tokens"] as? NSNumber)?.intValue ?? (last["input_tokens"] as? NSNumber)?.intValue ?? 0
            context = ContextUsage(used: used, window: window)
        }
        return (usage, context)
    }

    /// Codex app-server limits (`account/rateLimits/read`, or the `account/rateLimits/updated` notification):
    /// { primary, secondary: { usedPercent, windowDurationMins, resetsAt }, planType }.
    static func codex(appServerLimits limits: [String: Any]) -> AccountUsage? {
        var usage = AccountUsage(plan: limits["planType"] as? String)
        for key in ["primary", "secondary"] {
            guard let w = limits[key] as? [String: Any], let pct = (w["usedPercent"] as? NSNumber)?.doubleValue else { continue }
            let window = UsageWindow(percent: pct, resetsAt: (w["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) })
            if ((w["windowDurationMins"] as? NSNumber)?.intValue ?? 300) <= 600 { usage.fiveHour = window } else { usage.week = window }
        }
        guard usage.fiveHour != nil || usage.week != nil else { return nil }
        usage.updated = .now
        return usage
    }

    /// The newest token_count in a Codex thread file.
    /// The newest token_count, looking only at the end of the file (growing the window if needed).
    static func lastCodexTokenCount(in url: URL) -> [String: Any]? {
        guard url.pathExtension == "jsonl" else { return nil }   // compressed files can't be read from the end
        for window in [512_000, 4_000_000, 16_000_000] {
            guard let data = FileTail.data(url, maxBytes: window) else { return nil }
            for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
                guard line.count < 200_000, line.contains(UInt8(ascii: "t")),
                      let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                      obj["type"] as? String == "event_msg",
                      let payload = obj["payload"] as? [String: Any],
                      payload["type"] as? String == "token_count" else { continue }
                return payload
            }
            if UInt64(window) >= FileTail.size(url) { return nil }
        }
        return nil
    }

    /// Where a Codex thread's file lives. Found once by walking the sessions folder (1,000+ files), then cached.
    static func codexThreadFile(codexHome: String, sessionID: String) -> URL? {
        let key = codexHome + "|" + sessionID
        if let cached = ThreadFileCache.shared.get(key), FileManager.default.fileExists(atPath: cached.path) { return cached }
        if let path = CodexDatabase.rolloutPath(codexHome: codexHome, threadID: sessionID),
           FileManager.default.fileExists(atPath: path) {
            let url = URL(fileURLWithPath: path)
            ThreadFileCache.shared.set(key, url)
            return url
        }
        let root = URL(fileURLWithPath: codexHome).appendingPathComponent("sessions")
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return nil }
        for case let url as URL in walker where url.lastPathComponent.contains(sessionID)
            && (url.pathExtension == "jsonl" || url.lastPathComponent.hasSuffix(".jsonl.zst")) {
            ThreadFileCache.shared.set(key, url)
            return url
        }
        return nil
    }

    /// Last known Codex limits for an account from its most recent thread files (used at launch).
    static func latestCodexUsage(codexHome: String) -> AccountUsage? {
        let root = URL(fileURLWithPath: codexHome).appendingPathComponent("sessions")
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return nil }
        var files: [(URL, Date)] = []
        for case let url as URL in walker where url.pathExtension == "jsonl" {
            files.append((url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast))
        }
        for (url, date) in files.sorted(by: { $0.1 > $1.1 }).prefix(5) {
            if let payload = lastCodexTokenCount(in: url), var usage = codex(tokenCount: payload).0 {
                usage.updated = date
                return usage
            }
        }
        return nil
    }
}

/// Persists last known usage per subscription in usage.json, so bars show something right after launch.
nonisolated enum UsageStore {
    static var url: URL { AppStore.supportDirectory.appendingPathComponent("usage.json") }

    static func load() -> [UUID: AccountUsage] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: AccountUsage].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: decoded.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } })
    }

    static func save(_ usage: [UUID: AccountUsage]) {
        let encoded = Dictionary(uniqueKeysWithValues: usage.map { ($0.key.uuidString, $0.value) })
        try? JSONEncoder().encode(encoded).write(to: url, options: .atomic)
    }
}

nonisolated final class ThreadFileCache: @unchecked Sendable {
    static let shared = ThreadFileCache()
    private let lock = NSLock()
    private var paths: [String: URL] = [:]
    func get(_ key: String) -> URL? { lock.withLock { paths[key] } }
    func set(_ key: String, _ url: URL) { lock.withLock { paths[key] = url } }
}

/// Asks Codex for a subscription's current limits, without running a turn: a short-lived app-server that
/// answers `account/rateLimits/read` and quits. Thread files only have limits as of the last turn, which go
/// stale (a reset passes, a turn fails before reporting).
enum CodexLimits {
    static func read(_ account: Account) async -> (AccountUsage, [ResetCredit])? {
        guard let exe = Shell.resolve("codex") else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: exe)
        process.arguments = ["app-server", "-c", "mcp_servers={}", "-c", "features.hooks=false"]
        process.environment = Shell.environment(for: account)
        let out = Pipe(), input = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = input
        do { try process.run() } catch { return nil }
        defer { if process.isRunning { process.terminate() } }

        func send(_ object: [String: Any]) {
            guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
            data.append(UInt8(ascii: "\n"))
            try? input.fileHandleForWriting.write(contentsOf: data)
        }
        var usage: AccountUsage?
        var credits: [ResetCredit] = []
        // Never waits long: a Codex that doesn't answer leaves the limits as they were.
        _ = await finishes(within: .seconds(15)) {
            send(["id": 1, "method": "initialize",
                  "params": ["clientInfo": ["name": "rogerdat", "version": "0.1"], "capabilities": NSNull()]])
            for await line in out.fileHandleForReading.lines {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let id = obj["id"] as? Int, obj["method"] == nil else { continue }
                if id == 1 {
                    send(["method": "initialized"])
                    send(["id": 2, "method": "account/rateLimits/read", "params": [String: Any]()])
                } else if id == 2 {
                    let result = obj["result"] as? [String: Any]
                    usage = (result?["rateLimits"] as? [String: Any]).flatMap(UsageParser.codex(appServerLimits:))
                    // Free resets granted to the account ("Full reset (Weekly + 5 hr)"), each with an expiry.
                    let list = (result?["rateLimitResetCredits"] as? [String: Any])?["credits"] as? [[String: Any]] ?? []
                    func date(_ value: Any?) -> Date? { (value as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } }
                    credits = list.map { ResetCredit(title: $0["title"] as? String ?? "Reset", grantedAt: date($0["grantedAt"]),
                                                     expiresAt: date($0["expiresAt"]), status: $0["status"] as? String ?? "") }
                    return
                }
            }
        }
        return usage.map { ($0, credits) }
    }
}

/// Asks Claude Code for a subscription's current limits, without a model turn: its `/usage` command runs
/// locally in print mode (no tokens, no saved session) and reads them from claude.ai. Use from anywhere (the
/// Claude app, Terminal) counts, unlike the limits that arrive with Rogerdat's own turns.
enum ClaudeLimits {
    static func read(_ account: Account) async -> AccountUsage? {
        guard let exe = Shell.resolve("claude") else { return nil }
        // Always from one private folder: Claude keeps a (small) folder per working directory.
        let folder = AppStore.supportDirectory.appendingPathComponent("usage-check", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let r = await Shell.run(exe, ["-p", "/usage", "--no-session-persistence", "--output-format", "json"],
                                env: Shell.environment(for: account), cwd: folder.path, timeout: 30)
        guard let json = try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8)) as? [String: Any],
              json["is_error"] as? Bool != true, let text = json["result"] as? String else { return nil }
        return parse(text)
    }

    /// "Current session: 14% used · resets Oct 16 at 5:29pm (America/Asuncion)", and weekly lines:
    /// "Current week (all models)" is the subscription's weekly limit; "Current week (Fable)" or
    /// "(Sonnet only)" is a cap on that model alone, kept apart.
    static func parse(_ text: String, now: Date = .now) -> AccountUsage? {
        var usage = AccountUsage()
        for line in text.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            guard let match = line.firstMatch(of: /^Current (session|week)(?:\s*\(([^)]+)\))?:\s*(\d+(?:\.\d+)?)% used(?:\s*·\s*resets\s+(.+?))?(?:\s*\(([^)]+)\))?$/),
                  let percent = Double(match.3) else { continue }
            let reset = match.4.flatMap { resetDate(String($0), zone: match.5.map(String.init), now: now) }
            let window = UsageWindow(percent: percent, resetsAt: reset)
            let scope = match.2.map { String($0).trimmingCharacters(in: .whitespaces) }
            if match.1 == "session" {
                usage.fiveHour = window
            } else if scope == nil || scope?.lowercased() == "all models" {
                usage.week = window
            } else if let scope {
                let model = scope.replacingOccurrences(of: " only", with: "", options: .caseInsensitive)
                usage.modelWeeks = (usage.modelWeeks ?? [:]).merging([model: window]) { _, new in new }
            }
        }
        guard usage.fiveHour != nil || usage.week != nil else { return nil }
        usage.updated = now
        return usage
    }

    /// "Oct 16 at 5:29pm", "Oct 19 at 8pm" or "5:29pm", in the given time zone; the next such moment.
    static func resetDate(_ raw: String, zone: String?, now: Date) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone.flatMap(TimeZone.init(identifier:)) ?? .current
        formatter.defaultDate = now
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = formatter.timeZone
        let text = raw.replacingOccurrences(of: "am", with: "AM").replacingOccurrences(of: "pm", with: "PM")
        for format in ["MMM d 'at' h:mma", "MMM d 'at' ha", "MMM d, yyyy 'at' h:mma", "h:mma", "ha"] {
            formatter.dateFormat = format
            guard var date = formatter.date(from: text) else { continue }
            if !format.contains("MMM") {
                // A time alone: today, or tomorrow if it has passed.
                if date < now { date = calendar.date(byAdding: .day, value: 1, to: date) ?? date }
            } else if !format.contains("yyyy"), date < now.addingTimeInterval(-86_400) {
                date = calendar.date(byAdding: .year, value: 1, to: date) ?? date
            }
            return date
        }
        return nil
    }
}
