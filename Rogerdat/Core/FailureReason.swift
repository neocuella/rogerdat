import Foundation

/// Why an agent's turn failed, read from the error the CLI gave: what Dispatch and notifications say about it,
/// and whether a failure repeats the last one (so it isn't announced again).
///
/// Retries never get here: Codex reports "Reconnecting… n/5" and Claude its retry attempts while the turn stays
/// open (shown on the card as the live step); OpenCode retries up to 5 times without reporting them. Only the
/// failure left once they give up ends the turn.
nonisolated enum FailureReason: Equatable, Sendable {
    /// The connection to the provider dropped or timed out (servers overloaded, network down).
    case connection
    /// The subscription isn't signed in, or its sign-in expired.
    case signIn
    /// The thread is open in another app (Codex lets one app at a time write to a thread): the app's name,
    /// when known.
    case threadInUse(String?)
    case other

    init(_ message: String) {
        let text = message.lowercased()
        // (OpenCode says "Session is busy" when one OpenCode server is already running a turn in it.)
        if text.contains(ThreadLock.marker) || text.contains("already has an active writer") || text.contains("session is busy") {
            self = .threadInUse(message.firstMatch(of: /open in (.+?)\./).map { String($0.1) })
            return
        }
        let signIn = ["not logged in", "log in", "login", "sign in", "unauthorized", "authentication", "invalid api key",
                      "api key", "401", "403", "token expired", "credentials"]
        let connection = ["stream disconnected", "websocket", "connection", "network", "timed out", "timeout",
                          "econnreset", "econnrefused", "socket", "overloaded", "unavailable", "502", "503", "504",
                          "529", "reconnect", "fetch failed"]
        if signIn.contains(where: text.contains) {
            self = .signIn
        } else if connection.contains(where: text.contains) {
            self = .connection
        } else {
            self = .other
        }
    }
}

/// Codex lets one app at a time write to a thread: whoever has it open holds a lock file in the Codex folder
/// (thread-writer-locks/<thread>.lock). Another app resuming it is refused ("already has an active writer").
nonisolated enum ThreadLock {
    /// In the message, so the reason can be read back from it.
    static let marker = "thread is open in"

    /// The app holding the thread's lock ("the ChatGPT app"), from the process that has the file open.
    static func holder(codexHome: String, threadID: String) -> String? {
        let lock = URL(fileURLWithPath: codexHome).appendingPathComponent("thread-writer-locks/\(threadID).lock").path
        guard let pid = Shell.runSync("/usr/sbin/lsof", ["-t", lock]).split(separator: "\n").first.map(String.init),
              let path = Shell.runSync("/bin/ps", ["-o", "comm=", "-p", pid]).split(separator: "\n").first else { return nil }
        // The outermost app bundle: Codex runs inside other apps (ChatGPT.app/.../CodexCLI.app).
        if let app = path.split(separator: "/").first(where: { $0.hasSuffix(".app") }) {
            return "the \(app.dropLast(4)) app"
        }
        return "a Codex session in Terminal"
    }

    /// What the card says: where the thread is open, and what to do.
    static func message(holder: String?) -> String {
        "This \(marker) \(holder ?? "another app").\nCodex lets only one app at a time write to a thread: close it there " +
            "(or quit that app), then send again."
    }
}

/// Claude Code doesn't refuse a thread open in another Claude process (Claude Desktop, a Terminal session): it
/// carries on in a copy with a new ID, the original unchanged. Its running sessions are listed in the Claude
/// folder (sessions/<pid>.json: the session's ID, and where it runs).
nonisolated enum ClaudeSessions {
    /// Where the thread is open: "Claude Desktop", "Claude Code in Terminal", or nil if it isn't found.
    static func holder(configDir: String, sessionID: String) -> String? {
        let folder = URL(fileURLWithPath: configDir).appendingPathComponent("sessions")
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return nil }
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let entry = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  entry["sessionId"] as? String == sessionID else { continue }
            return switch entry["entrypoint"] as? String {
            case "claude-desktop": "Claude Desktop"
            case "cli": "Claude Code in Terminal"
            default: "another Claude app"
            }
        }
        return nil
    }
}
