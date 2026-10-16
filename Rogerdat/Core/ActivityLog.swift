import Foundation

/// Append-only JSON Lines file for the Activity timeline: one event per line, written as it happens,
/// so a crash loses at most the line being written. Trimmed to the newest events on launch.
nonisolated enum ActivityLog {
    static let keepOnDisk = 5000
    static var url: URL { AppStore.supportDirectory.appendingPathComponent("activity.jsonl") }

    /// Newest first.
    static func load(limit: Int) -> [ActivityEvent] {
        trimIfNeeded()
        return Array(readAll().suffix(limit).reversed())
    }

    static func append(_ event: ActivityEvent) {
        guard var data = try? JSONEncoder().encode(event) else { return }
        data.append(UInt8(ascii: "\n"))
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? FileManager.default.createDirectory(at: AppStore.supportDirectory, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    static func remove(agentID: UUID) {
        write(readAll().filter { $0.agentID != agentID })
    }

    private static func trimIfNeeded() {
        let all = readAll()
        if all.count > keepOnDisk { write(Array(all.suffix(keepOnDisk * 4 / 5))) }
    }

    /// Oldest first.
    private static func readAll() -> [ActivityEvent] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(ActivityEvent.self, from: Data($0)) }
    }

    private static func write(_ events: [ActivityEvent]) {
        let encoder = JSONEncoder()
        var data = Data()
        for event in events {
            guard let line = try? encoder.encode(event) else { continue }
            data.append(line)
            data.append(UInt8(ascii: "\n"))
        }
        try? data.write(to: url, options: .atomic)
    }
}
