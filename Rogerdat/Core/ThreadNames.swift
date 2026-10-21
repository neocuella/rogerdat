import Foundation

/// Renames a thread where its CLI keeps the name, so the provider's own apps (Claude Code, Claude Desktop,
/// the Codex app) show the new name too, and Rogerdat reads it back like any other.
enum ThreadNames {
    /// Claude: the name lines Claude Code's own rename adds to the thread file (the last one wins).
    nonisolated static func setClaude(file: URL, sessionID: String, name: String) -> Bool {
        let lines: [[String: Any]] = [
            ["type": "custom-title", "customTitle": name, "sessionId": sessionID],
            ["type": "agent-name", "agentName": name, "sessionId": sessionID],
        ]
        var data = Data()
        for line in lines {
            guard let json = try? JSONSerialization.data(withJSONObject: line) else { return false }
            data.append(json)
            data.append(UInt8(ascii: "\n"))
        }
        guard let handle = try? FileHandle(forUpdating: file) else { return false }
        defer { try? handle.close() }
        do {
            // A file whose last line isn't finished yet gets its own line break first.
            let end = try handle.seekToEnd()
            if end > 0 {
                try handle.seek(toOffset: end - 1)
                if try handle.read(upToCount: 1) != Data([UInt8(ascii: "\n")]) { data.insert(UInt8(ascii: "\n"), at: 0) }
                try handle.seekToEnd()
            }
            try handle.write(contentsOf: data)
            return true
        } catch {
            return false
        }
    }

    /// Codex: its app-server's `thread/name/set`, which updates Codex's thread list and name index itself.
    /// Returns why it couldn't, or nil.
    static func setCodex(account: Account, threadID: String, name: String) async -> String? {
        guard let exe = Shell.resolve("codex") else { return "Codex isn't installed on this Mac." }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: exe)
        process.arguments = ["app-server", "-c", "mcp_servers={}", "-c", "features.hooks=false"]
        process.environment = Shell.environment(for: account)
        let out = Pipe(), input = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = input
        do { try process.run() } catch { return "Couldn't start Codex: \(error.localizedDescription)" }
        defer { if process.isRunning { process.terminate() } }

        func send(_ object: [String: Any]) {
            guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
            data.append(UInt8(ascii: "\n"))
            try? input.fileHandleForWriting.write(contentsOf: data)
        }
        var failure: String? = "Codex didn't answer."
        _ = await finishes(within: .seconds(15)) {
            send(["id": 1, "method": "initialize",
                  "params": ["clientInfo": ["name": "rogerdat", "version": "0.1"], "capabilities": NSNull()]])
            for await line in out.fileHandleForReading.lines {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let id = obj["id"] as? Int, obj["method"] == nil else { continue }
                if id == 1 {
                    send(["method": "initialized"])
                    send(["id": 2, "method": "thread/name/set", "params": ["threadId": threadID, "name": name]])
                } else if id == 2 {
                    let error = obj["error"] as? [String: Any]
                    failure = error.map { $0["message"] as? String ?? "Codex couldn't rename the thread." }
                    return
                }
            }
        }
        return failure
    }
}
