import AppKit
import Foundation

nonisolated struct CommandResult: Sendable {
    var status: Int32
    var stdout: String
    var stderr: String
}

/// Process helpers. GUI apps launched from Finder don't inherit the user's shell PATH,
/// and when run from inside another agent they inherit its env, so every CLI is spawned
/// with a cleaned environment.
nonisolated enum Shell {
    static let loginPATH: String = {
        let marker = "__RT__"
        let out = runSync("/bin/zsh", ["-ilc", "printf '\(marker)%s\(marker)' \"$PATH\""])
        if let start = out.range(of: marker),
           let end = out.range(of: marker, range: start.upperBound..<out.endIndex) {
            let path = String(out[start.upperBound..<end.lowerBound])
            if !path.isEmpty { return path }
        }
        return "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    }()

    /// The login PATH plus the folders the official installers use, which a shell started before
    /// the install (or one whose profile wasn't updated) doesn't list.
    static var searchPATH: String {
        #if DEBUG
        if let home = toolsHome { return "\(home)/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin" }
        #endif
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extras = ["\(home)/.local/bin", "\(home)/.claude/local", "\(home)/.opencode/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        var dirs = loginPATH.split(separator: ":").map(String.init)
        for dir in extras where !dirs.contains(dir) { dirs.append(dir) }
        return dirs.joined(separator: ":")
    }

    /// For running the tools and their installers outside any subscription: the user's own
    /// environment minus anything inherited from an agent session.
    static var toolEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment.filter { key, _ in
            !(key.hasPrefix("CLAUDE") || key.hasPrefix("ANTHROPIC_") || key.hasPrefix("CODEX_")
              || key == "AI_AGENT" || key == "BAGGAGE" || key.hasPrefix("__CF"))
        }
        env["PATH"] = searchPATH
        #if DEBUG
        if let home = toolsHome { env["HOME"] = home }
        #endif
        return env
    }

    #if DEBUG
    /// Debug: ROUNDTABLE_TOOLS_HOME=<folder> looks for and installs the CLIs there instead of the
    /// real home, to test the install flow without touching the installed tools.
    static let toolsHome = ProcessInfo.processInfo.environment["ROUNDTABLE_TOOLS_HOME"]
    #endif

    static func resolve(_ name: String) -> String? {
        for dir in searchPATH.split(separator: ":") {
            let candidate = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    static func environment(for account: Account) -> [String: String] {
        var env = ProcessInfo.processInfo.environment.filter { key, _ in
            !(key.hasPrefix("CLAUDE") || key.hasPrefix("ANTHROPIC_") || key.hasPrefix("CODEX_")
              || key == "AI_AGENT" || key == "BAGGAGE" || key.hasPrefix("__CF"))
        }
        env["PATH"] = searchPATH
        // OpenCode always runs on the Mac's own setup (it holds all its providers in one place).
        if !account.usesDefaultConfig, account.provider != .opencode {
            env[account.provider.configEnvKey] = account.configDir
        }
        return env
    }

    /// Runs a command to completion. Output is drained while the process runs: reading only after exit
    /// deadlocks once a pipe's buffer (~64 KB) fills, e.g. `codex debug models` prints ~600 KB.
    static func run(_ executable: String, _ args: [String], env: [String: String], cwd: String? = nil,
                    timeout: TimeInterval? = nil) async -> CommandResult {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = args
            process.environment = env
            if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch {
                return CommandResult(status: -1, stdout: "", stderr: error.localizedDescription)
            }
            if let timeout {
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if process.isRunning { process.terminate() } }
            }
            let stderrTask = Task.detached { err.fileHandleForReading.readDataToEndOfFile() }
            let o = out.fileHandleForReading.readDataToEndOfFile()
            let e = await stderrTask.value
            process.waitUntilExit()
            return CommandResult(status: process.terminationStatus,
                                 stdout: String(decoding: o, as: UTF8.self),
                                 stderr: String(decoding: e, as: UTF8.self))
        }.value
    }

    /// Starts a command, writes `input` to it, and returns the first output line matching `match`, then stops
    /// it. nil if it ends or times out first. For CLIs that answer a request and would otherwise keep running.
    static func firstLine(_ executable: String, _ args: [String], env: [String: String], input: String,
                          timeout: TimeInterval, match: @escaping @Sendable (String) -> Bool) async -> String? {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = args
            process.environment = env
            let stdin = Pipe(), stdout = Pipe()
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            stdin.fileHandleForWriting.write(Data(input.utf8))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if process.isRunning { process.terminate() } }
            var buffer = Data()
            var found: String?
            while found == nil {
                let chunk = stdout.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 10) {
                    let line = String(decoding: buffer[..<newline], as: UTF8.self)
                    buffer.removeSubrange(...newline)
                    if match(line) { found = line; break }
                }
            }
            if process.isRunning { process.terminate() }
            try? stdin.fileHandleForWriting.close()
            return found
        }.value
    }

    static func runSync(_ executable: String, _ args: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Opens Terminal.app running `command` with the account's config dir set.
    static func openInTerminal(command: String, account: Account, cwd: String?, title: String) throws {
        var lines = ["#!/bin/zsh -il", "clear", "echo \(quote("Round Table: \(title)"))"]
        lines.append("unset CLAUDECODE CLAUDE_CODE_ENTRYPOINT ANTHROPIC_BASE_URL")
        if !account.usesDefaultConfig {
            lines.append("export \(account.provider.configEnvKey)=\(quote(account.configDir))")
        }
        if let cwd { lines.append("cd \(quote(cwd))") }
        lines.append(command)
        let dir = AppStore.supportDirectory.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(UUID().uuidString).command")
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        NSWorkspace.shared.open(url)
    }
}
