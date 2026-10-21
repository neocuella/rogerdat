import Foundation

/// What Dispatch learns from use:
/// - a log of every command (what was heard, which route handled it, what was done, what was said, how long),
///   used to spot wordings worth adding to the instant phrase list, and of every radio call Dispatch makes on
///   its own (who it was about, what was said, or why it stayed quiet);
/// - a growing set of reply lines per situation, taken from the brain's own replies with agent names turned
///   into placeholders, so spoken replies keep varying without a model.
nonisolated enum DispatchMemory {
    enum Route: String, Codable { case phrase, brain, onDevice, none, announce }

    struct Entry: Codable {
        var date = Date()
        var heard: String
        var route: Route
        var actions: [String]
        var reply: String
        var milliseconds: Int
        /// For a radio call: why it wasn't made, or was cut off.
        var note: String?
    }

    /// Situations a reply can be reused for. "{agents}" stands for the agent name(s).
    enum Situation: String, Codable, CaseIterable { case sendOne, sendMany, open, close, stop }

    static var logURL: URL { AppStore.supportDirectory.appendingPathComponent("dispatch-log.jsonl") }
    static var repliesURL: URL { AppStore.supportDirectory.appendingPathComponent("dispatch-replies.json") }

    private nonisolated(unsafe) static var cachedCount: Int?

    static func log(_ entry: Entry) {
        if let count = cachedCount, entry.route != .announce { cachedCount = count + 1 }
        guard var data = try? JSONEncoder().encode(entry) else { return }
        data.append(UInt8(ascii: "\n"))
        if let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: logURL, options: .atomic)
        }
    }

    /// A radio call Dispatch made on its own (`said`), or one it didn't make and why (`note`).
    static func logCall(about agents: [String], said: String = "", note: String? = nil, milliseconds: Int = 0) {
        log(Entry(heard: "", route: .announce, actions: agents, reply: said, milliseconds: milliseconds, note: note))
    }

    static func logCount() -> Int {
        if let cachedCount { return cachedCount }
        // Commands only: radio calls are logged alongside them.
        let call = Data(#""route":"announce""#.utf8)
        let count = (try? Data(contentsOf: logURL))?.split(separator: UInt8(ascii: "\n")).filter { $0.range(of: call) == nil }.count ?? 0
        cachedCount = count
        return count
    }

    // MARK: Reply lines

    static func loadReplies() -> [Situation: [String]] {
        guard let data = try? Data(contentsOf: repliesURL),
              let raw = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in Situation(rawValue: key).map { ($0, value) } })
    }

    static func saveReplies(_ replies: [Situation: [String]]) {
        let raw = Dictionary(uniqueKeysWithValues: replies.map { ($0.key.rawValue, $0.value) })
        try? JSONEncoder().encode(raw).write(to: repliesURL, options: .atomic)
    }

    /// Turns a brain reply into a reusable line, or nil if it's specific to this task.
    /// "10-4, Chief. Leo's rolling on it." with agents ["Leo"] → "10-4, Chief. {agents}'s rolling on it."
    static func template(_ reply: String, agents: [String], message: String?) -> String? {
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8, trimmed.count <= 80, !agents.isEmpty else { return nil }
        let joined = Radio.join(agents)
        guard trimmed.contains(joined) else { return nil }
        let line = trimmed.replacingOccurrences(of: joined, with: "{agents}")
        // Any other agent name or a word from the task makes it specific to this one command.
        let words = Set((message ?? "").lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count >= 5 })
        let lineWords = line.lowercased().split { !$0.isLetter }.map(String.init)
        guard !lineWords.contains(where: words.contains) else { return nil }
        guard !agents.contains(where: { line.contains($0) }), line.components(separatedBy: "{agents}").count == 2 else { return nil }
        return line
    }
}
