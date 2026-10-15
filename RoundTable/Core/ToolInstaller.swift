import Foundation
import Observation

/// Finds, installs and updates the `claude` and `codex` command-line tools, so a new user never
/// needs Terminal. Uses each company's official installer: both put the tool in ~/.local/bin,
/// need no administrator password, and verify what they download.
@Observable
final class ToolInstaller {
    enum State: Equatable {
        case checking
        case missing
        case installed(version: String)
        case installing(step: String)
        case failed(String)
    }

    private(set) var states: [Provider: State] = [.claude: .checking, .codex: .checking]
    /// A newer Codex release than the one installed (Claude Code updates itself).
    private(set) var codexUpdate: String?

    func state(_ provider: Provider) -> State { states[provider] ?? .checking }

    var isBusy: Bool { states.values.contains { if case .installing = $0 { true } else { false } } }

    /// The one command to paste in Terminal, for anyone who'd rather do it by hand.
    static func terminalCommand(_ provider: Provider) -> String {
        switch provider {
        case .claude: "curl -fsSL https://claude.ai/install.sh | bash"
        case .codex: "curl -fsSL https://chatgpt.com/codex/install.sh | sh"
        case .opencode: "curl -fsSL https://opencode.ai/install | bash"
        }
    }

    // MARK: Checking

    func refresh() async {
        for provider in Provider.allCases where !isInstalling(provider) {
            states[provider] = await Self.detect(provider)
        }
        await checkCodexUpdate()
    }

    private func isInstalling(_ provider: Provider) -> Bool {
        if case .installing = state(provider) { true } else { false }
    }

    private static func detect(_ provider: Provider) async -> State {
        guard let exe = Shell.resolve(provider.binaryName) else { return .missing }
        let result = await Shell.run(exe, ["--version"], env: Shell.toolEnvironment, timeout: 15)
        return .installed(version: version(from: result.stdout) ?? "")
    }

    /// "2.1.296 (Claude Code)" and "codex-cli 0.162.1" both become the bare number.
    static func version(from output: String) -> String? {
        output.firstMatch(of: /\d+\.\d+\.\d+/).map { String($0.output) }
    }

    private func checkCodexUpdate() async {
        guard case .installed(let current) = state(.codex), !current.isEmpty,
              let url = URL(string: "https://api.github.com/repos/openai/codex/releases/latest"),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let latest = Self.version(from: tag) else { codexUpdate = nil; return }
        codexUpdate = latest.compare(current, options: .numeric) == .orderedDescending ? latest : nil
    }

    // MARK: Installing

    /// Downloads the official installer script and runs it, reporting its progress lines.
    /// Also used to update: both installers replace an older version in place.
    func install(_ provider: Provider) async {
        guard !isInstalling(provider) else { return }
        states[provider] = .installing(step: "Downloading…")
        let (url, shell) = switch provider {
        case .claude: ("https://claude.ai/install.sh", "/bin/bash")
        case .codex: ("https://chatgpt.com/codex/install.sh", "/bin/sh")
        case .opencode: (OpenCode.installer, "/bin/bash")
        }
        // Fetch first, then run: a failed download stops here instead of running half a script.
        let script = """
            set -e
            f="$(mktemp -t roundtable-install)"
            trap 'rm -f "$f"' EXIT
            curl -fsSL \(url) -o "$f"
            \(shell) "$f"
            """
        var env = Shell.toolEnvironment
        env["CODEX_NON_INTERACTIVE"] = "1"   // Codex: answer "no" to "start now?" and similar prompts
        let result = await Self.stream("/bin/bash", ["-c", script], env: env) { [weak self] line in
            guard let self, let step = Self.step(from: line) else { return }
            states[provider] = .installing(step: step)
        }
        if result.status == 0, case .installed(let version) = await Self.detect(provider) {
            states[provider] = .installed(version: version)
            if provider == .codex { codexUpdate = nil }
        } else {
            states[provider] = .failed(Self.failure(result))
        }
    }

    /// A progress line worth showing: short, without color codes or blank noise.
    private static func step(from line: String) -> String? {
        let clean = line.replacingOccurrences(of: #"\u001B\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "=>#✅ "))
        guard clean.count > 3, clean.count < 90, clean.rangeOfCharacter(from: .letters) != nil else { return nil }
        return clean
    }

    private static func failure(_ result: CommandResult) -> String {
        let text = (result.stderr + "\n" + result.stdout)
            .replacingOccurrences(of: #"\u001B\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
        if text.contains("Could not resolve host") || text.contains("Failed to connect") {
            return "Couldn't reach the download server. Check your internet connection and try again."
        }
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.suffix(3).joined(separator: "\n").nonEmpty ?? "The installer stopped without saying why."
    }

    /// Runs a command, calling `onLine` on the main actor for each line it prints.
    private static func stream(_ executable: String, _ args: [String], env: [String: String],
                               onLine: @escaping @MainActor (String) -> Void) async -> CommandResult {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = args
            process.environment = env
            process.standardInput = FileHandle.nullDevice
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            let collected = OutputCollector()
            for (pipe, isError) in [(out, false), (err, true)] {
                pipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty else { handle.readabilityHandler = nil; return }
                    let text = String(decoding: data, as: UTF8.self)
                    collected.append(text, isError: isError)
                    for line in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
                        let line = String(line)
                        Task { @MainActor in onLine(line) }
                    }
                }
            }
            process.terminationHandler = { process in
                // Let the last output arrive before reporting.
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    let (stdout, stderr) = collected.text
                    continuation.resume(returning: CommandResult(status: process.terminationStatus, stdout: stdout, stderr: stderr))
                }
            }
            do { try process.run() } catch {
                continuation.resume(returning: CommandResult(status: -1, stdout: "", stderr: error.localizedDescription))
                return
            }
            // A stuck download shouldn't spin forever.
            DispatchQueue.global().asyncAfter(deadline: .now() + 600) { if process.isRunning { process.terminate() } }
        }
    }
}

private nonisolated final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var stdout = ""
    private var stderr = ""

    func append(_ text: String, isError: Bool) {
        lock.withLock { if isError { stderr += text } else { stdout += text } }
    }

    var text: (String, String) { lock.withLock { (stdout, stderr) } }
}
