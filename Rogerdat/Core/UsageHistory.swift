import Foundation

/// One reading of a subscription's limit window, kept for the Usage timeline (past use, resets, the pace that
/// forecasts when it runs out).
nonisolated struct UsageSample: Codable, Hashable, Sendable {
    enum Window: String, Codable, Sendable { case fiveHour, week }
    var account: UUID
    var window: Window
    var percent: Double
    var resetsAt: Date?
    var at: Date
}

/// A free reset that can be used on demand (Codex grants these), with when it expires.
nonisolated struct ResetCredit: Codable, Hashable, Sendable {
    var title: String
    var grantedAt: Date?
    var expiresAt: Date?
    var status: String
}

/// What OpenCode used over the last week: it has no limits, only tokens and cost.
nonisolated struct SpendSummary: Hashable, Sendable {
    var sessions: Int
    var tokens: Int
    var cost: String
}

/// The readings log: usage-history.jsonl in the data folder, one sample per line, the last 30 days kept.
/// Claude's limits only arrive with each turn and aren't saved anywhere else, so its history starts the day
/// this log does; Codex's past readings are also recovered from its thread files (`codexReadings`).
nonisolated enum UsageHistory {
    static var url: URL { AppStore.supportDirectory.appendingPathComponent("usage-history.jsonl") }
    static let keepDays: Double = 30

    static func load() -> [UsageSample] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        let cutoff = Date.now.addingTimeInterval(-keepDays * 86_400)
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(UsageSample.self, from: Data($0)) }
            .filter { $0.at > cutoff }
    }

    static func append(_ samples: [UsageSample]) {
        guard !samples.isEmpty else { return }
        let encoder = JSONEncoder()
        var data = Data()
        for sample in samples {
            guard let line = try? encoder.encode(sample) else { continue }
            data.append(line)
            data.append(UInt8(ascii: "\n"))
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    /// Readings that say something new: a change, or 15 minutes since the last kept one (Codex logs its limits
    /// several times per turn).
    static func thinned(_ samples: [UsageSample]) -> [UsageSample] {
        var last: [String: UsageSample] = [:]
        return samples.sorted { $0.at < $1.at }.filter { sample in
            let key = "\(sample.account)|\(sample.window.rawValue)"
            if let previous = last[key], previous.percent == sample.percent, previous.resetsAt == sample.resetsAt,
               sample.at.timeIntervalSince(previous.at) < 900 { return false }
            last[key] = sample
            return true
        }
    }

    /// Rewrites the log with only what's worth keeping (older readings dropped).
    static func compact(_ samples: [UsageSample]) {
        try? FileManager.default.removeItem(at: url)
        append(samples)
    }

    /// Codex records the limits after every turn in its thread files: the readings since `since`, for the
    /// Usage timeline's past (including resets that happened before this log existed).
    static func codexReadings(codexHome: String, account: UUID, since: Date) -> [UsageSample] {
        let root = URL(fileURLWithPath: codexHome).appendingPathComponent("sessions")
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var samples: [UsageSample] = []
        for case let file as URL in walker where file.pathExtension == "jsonl" {
            guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  modified > since,
                  let data = try? Data(contentsOf: file, options: .alwaysMapped) else { continue }
            let marker = Data("\"token_count\"".utf8)
            for line in data.split(separator: UInt8(ascii: "\n")) where line.count < 100_000 && line.range(of: marker) != nil {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                      let stamp = (obj["timestamp"] as? String).flatMap(iso.date(from:)), stamp > since,
                      let payload = obj["payload"] as? [String: Any],
                      let limits = payload["rate_limits"] as? [String: Any] else { continue }
                for key in ["primary", "secondary"] {
                    guard let w = limits[key] as? [String: Any], let pct = (w["used_percent"] as? NSNumber)?.doubleValue else { continue }
                    let minutes = (w["window_minutes"] as? NSNumber)?.intValue ?? (key == "primary" ? 300 : 10080)
                    samples.append(UsageSample(account: account, window: minutes <= 600 ? .fiveHour : .week, percent: pct,
                                               resetsAt: (w["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) },
                                               at: stamp))
                }
            }
        }
        return samples
    }

    /// OpenCode's last week, from `opencode stats` (sessions, tokens and cost; it has no limits).
    static func openCodeWeek() async -> SpendSummary? {
        guard let exe = Shell.resolve("opencode") else { return nil }
        let r = await Shell.run(exe, ["stats", "--days", "7"], env: Shell.toolEnvironment, timeout: 30)
        let text = r.stdout.replacingOccurrences(of: #"\u001B\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
        func value(_ label: String) -> String? {
            text.split(separator: "\n").first { $0.contains(label) }?
                .replacingOccurrences(of: "│", with: "").replacingOccurrences(of: label, with: "")
                .trimmingCharacters(in: .whitespaces)
        }
        func tokens(_ raw: String?) -> Int {
            guard let raw, let number = Double(raw.filter { "0123456789.".contains($0) }) else { return 0 }
            return Int(number * (raw.hasSuffix("M") ? 1_000_000 : raw.hasSuffix("K") ? 1_000 : 1))
        }
        guard let sessions = value("Sessions").flatMap({ Int($0) }) else { return nil }
        let total = ["Input", "Output", "Cache Read", "Cache Write"].map { tokens(value($0)) }.reduce(0, +)
        return SpendSummary(sessions: sessions, tokens: total, cost: value("Total Cost") ?? "$0.00")
    }
}
